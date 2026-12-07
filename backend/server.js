const express = require('express');
const http = require('http');
const mongoose = require('mongoose');
const bcrypt = require('bcryptjs');
const jwt = require('jsonwebtoken');
const cors = require('cors');
const { randomUUID } = require('crypto');
const { Server } = require('socket.io');

let firebaseApp = null;
let firebaseMessagingApi = null;
try {
  firebaseApp = require('firebase-admin/app');
  firebaseMessagingApi = require('firebase-admin/messaging');
} catch (err) {
  console.warn('firebase-admin is not installed; FCM push is disabled');
}

const PORT = Number(process.env.PORT) || 5000;
const MONGODB_URI = process.env.MONGODB_URI;
const JWT_SECRET = process.env.JWT_SECRET;
const CORS_ORIGIN = process.env.CORS_ORIGIN || '*';
const TOKEN_TTL = process.env.JWT_EXPIRES_IN || '7d';

if (!MONGODB_URI) {
  console.error('MONGODB_URI environment variable is required');
  process.exit(1);
}

if (!JWT_SECRET) {
  console.error('JWT_SECRET environment variable is required');
  process.exit(1);
}

const app = express();
app.set('trust proxy', 1);
app.disable('x-powered-by');
app.use(cors({ origin: CORS_ORIGIN }));
app.use(express.json({ limit: '10mb' }));
app.use(express.urlencoded({ limit: '10mb', extended: true }));
app.use((req, res, next) => {
  res.setHeader('X-Content-Type-Options', 'nosniff');
  next();
});

mongoose
  .connect(MONGODB_URI)
  .then(() => {
    console.log('MongoDB connected');
    startServer();
  })
  .catch((err) => {
    console.error('MongoDB connection error:', err.message);
    process.exit(1);
  });

mongoose.connection.on('error', (err) => {
  console.error('MongoDB error:', err.message);
});

const userSchema = new mongoose.Schema(
  {
    name: { type: String, required: true, trim: true, maxlength: 80 },
    email: {
      type: String,
      required: true,
      unique: true,
      trim: true,
      lowercase: true,
      maxlength: 254,
    },
    password: { type: String, required: true },
    avatar: { type: String, default: '' },
    fcmTokens: { type: [String], default: [] },
    createdAt: { type: Date, default: Date.now },
  },
  { versionKey: false }
);

const messageSchema = new mongoose.Schema(
  {
    sender: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true },
    receiver: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true },
    message: { type: String, required: true, trim: true, maxlength: 5000 },
    createdAt: { type: Date, default: Date.now, index: true },
    readAt: { type: Date },
  },
  { versionKey: false }
);

messageSchema.index({ sender: 1, receiver: 1, createdAt: -1 });
messageSchema.index({ receiver: 1, readAt: 1 });

const contactSchema = new mongoose.Schema(
  {
    owner: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true },
    contact: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true },
    createdAt: { type: Date, default: Date.now },
  },
  { versionKey: false }
);

contactSchema.index({ owner: 1, contact: 1 }, { unique: true });
contactSchema.index({ owner: 1, createdAt: -1 });

const User = mongoose.model('User', userSchema);
const Message = mongoose.model('Message', messageSchema);
const Contact = mongoose.model('Contact', contactSchema);

const callSchema = new mongoose.Schema(
  {
    callId: { type: String, required: true, index: true },
    caller: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true },
    receiver: { type: mongoose.Schema.Types.ObjectId, ref: 'User', required: true },
    callType: { type: String, default: 'audio' },
    status: {
      type: String,
      enum: ['completed', 'missed', 'declined', 'cancelled', 'failed'],
      default: 'completed',
    },
    duration: { type: Number, default: 0 },
    hiddenFor: [{ type: mongoose.Schema.Types.ObjectId, ref: 'User' }],
    createdAt: { type: Date, default: Date.now, index: true },
  },
  { versionKey: false }
);

callSchema.index({ caller: 1, createdAt: -1 });
callSchema.index({ receiver: 1, createdAt: -1 });

const CallRecord = mongoose.model('CallRecord', callSchema);

const onlineSockets = new Map();
const pendingDisconnects = new Map();
const DISCONNECT_GRACE_PERIOD_MS = 60000;
const activeCalls = new Map();
const userCalls = new Map();
const CALL_RING_TIMEOUT_MS =
  Number(process.env.CALL_RING_TIMEOUT_MS) || 45000;

const LUDO_INVITE_TIMEOUT_MS =
  Number(process.env.LUDO_INVITE_TIMEOUT_MS) || 30000;
const LUDO_TURN_TIMEOUT_MS =
  Number(process.env.LUDO_TURN_TIMEOUT_MS) || 30000;
const LUDO_FINISHED_RETENTION_MS = 5 * 60 * 1000;
const LUDO_PATH_STEPS = 56;
const LUDO_TOKEN_COUNT = 4;

const ludoGames = new Map();
const ludoUserGames = new Map();
const ludoInvites = new Map();

const LUDO_COLOR_ORDER = {
  2: ['red', 'yellow'],
  3: ['red', 'green', 'yellow'],
  4: ['red', 'green', 'yellow', 'blue'],
};
const LUDO_START_OFFSET = { red: 0, green: 13, yellow: 26, blue: 39 };
const LUDO_SAFE_CIRCUIT = new Set([0, 8, 13, 21, 26, 34, 39, 47]);

const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
const PUBLIC_USER_FIELDS = 'name email avatar createdAt';

function publicUser(user) {
  return {
    id: user._id.toString(),
    name: user.name,
    email: user.email,
    avatar: user.avatar || '',
    online: onlineSockets.has(user._id.toString()),
  };
}

async function ensureContact(ownerId, contactId) {
  if (ownerId.toString() === contactId.toString()) return;

  try {
    await Contact.updateOne(
      { owner: ownerId, contact: contactId },
      {
        $setOnInsert: {
          owner: ownerId,
          contact: contactId,
          createdAt: new Date(),
        },
      },
      { upsert: true }
    );
  } catch (err) {
    if (!err || err.code !== 11000) throw err;
  }
}

async function getRelatedUserIds(userId) {
  const id = userId.toString();
  const [contacts, messages] = await Promise.all([
    Contact.find({ $or: [{ owner: id }, { contact: id }] })
      .select('owner contact')
      .lean(),
    Message.find({ $or: [{ sender: id }, { receiver: id }] })
      .sort({ createdAt: -1 })
      .limit(500)
      .select('sender receiver')
      .lean(),
  ]);

  const related = new Set();
  for (const contact of contacts) {
    related.add(contact.owner.toString());
    related.add(contact.contact.toString());
  }
  for (const message of messages) {
    related.add(message.sender.toString());
    related.add(message.receiver.toString());
  }
  related.delete(id);
  return related;
}

function callOtherUserId(call, userId) {
  if (!call || !userId) return null;
  if (call.callerId === userId) return call.receiverId;
  if (call.receiverId === userId) return call.callerId;
  return null;
}

function clearCall(callId) {
  const call = activeCalls.get(callId);
  if (!call) return null;

  if (call.timeout) clearTimeout(call.timeout);
  activeCalls.delete(callId);
  if (userCalls.get(call.callerId) === callId) {
    userCalls.delete(call.callerId);
  }
  if (userCalls.get(call.receiverId) === callId) {
    userCalls.delete(call.receiverId);
  }
  return call;
}

function endActiveCall(callId, reason, exceptUserId = null) {
  const call = clearCall(callId);
  if (!call) return;

  recordCallHistory(call, reason);

  if (exceptUserId) {
    const otherId = callOtherUserId(call, exceptUserId);
    if (otherId) {
      io.to(`user:${otherId}`).emit('call_ended', {
        callId,
        reason,
      });
    }
  } else {
    io.to(`user:${call.callerId}`)
      .to(`user:${call.receiverId}`)
      .emit('call_ended', { callId, reason });
  }

  const endedPayload = { type: 'call_ended', callId, reason };
  sendPushToUser(call.receiverId, {
    data: endedPayload,
    highPriority: true,
  }).catch(() => {});
  if (call.callerId !== exceptUserId) {
    sendPushToUser(call.callerId, {
      data: endedPayload,
      highPriority: true,
    }).catch(() => {});
  }
}

async function recordCallHistory(call, reason) {
  try {
    let status = 'failed';
    let duration = 0;
    if (call.acceptedAt) {
      status = 'completed';
      duration = Math.max(0, Math.round((new Date() - call.acceptedAt) / 1000));
    } else if (reason === 'Declined' || reason === 'Call declined') {
      status = 'declined';
    } else if (reason === 'No answer') {
      status = 'missed';
    } else if (reason === 'Call cancelled') {
      status = 'cancelled';
    }

    const record = await CallRecord.create({
      callId: call.callId,
      caller: call.callerId,
      receiver: call.receiverId,
      callType: call.callType || 'audio',
      status,
      duration,
      createdAt: call.createdAt || new Date(),
    });

    const [caller, receiver] = await Promise.all([
      User.findById(call.callerId).select(PUBLIC_USER_FIELDS).lean(),
      User.findById(call.receiverId).select(PUBLIC_USER_FIELDS).lean(),
    ]);

    if (caller && receiver) {
      io.to(`user:${call.callerId}`).emit('call_history_item', {
        id: record._id.toString(),
        callId: call.callId,
        peer: publicUser(receiver),
        direction: 'outgoing',
        status,
        duration,
        createdAt: record.createdAt.toISOString(),
      });

      const receiverStatus =
        !call.acceptedAt && status === 'cancelled' ? 'missed' : status;
      io.to(`user:${call.receiverId}`).emit('call_history_item', {
        id: record._id.toString(),
        callId: call.callId,
        peer: publicUser(caller),
        direction: 'incoming',
        status: receiverStatus,
        duration,
        createdAt: record.createdAt.toISOString(),
      });
    }
  } catch (err) {
    console.error('Error saving call record:', err.message);
  }
}

function armCallTimeout(call) {
  call.timeout = setTimeout(() => {
    const current = activeCalls.get(call.callId);
    if (!current || current.acceptedAt) return;
    endActiveCall(current.callId, 'No answer');
  }, CALL_RING_TIMEOUT_MS);
}

async function broadcastPresence(userId, online) {
  const related = await getRelatedUserIds(userId);
  if (related.size === 0) return;

  const id = userId.toString();
  if (online !== onlineSockets.has(id)) return;

  let target = io;
  for (const relatedId of related) {
    target = target.to(`user:${relatedId}`);
  }
  target.emit('presence', { userId: id, online });
}

function serializeMessage(doc, senderUser = null) {
  const senderId = doc.sender && doc.sender._id ? doc.sender._id.toString() : doc.sender.toString();
  const senderName = senderUser
    ? senderUser.name
    : (doc.sender && doc.sender.name ? doc.sender.name : '');
  const senderEmail = senderUser
    ? senderUser.email
    : (doc.sender && doc.sender.email ? doc.sender.email : '');
  const receiverId = doc.receiver && doc.receiver._id ? doc.receiver._id.toString() : doc.receiver.toString();

  return {
    _id: doc._id.toString(),
    sender: senderId,
    senderName,
    senderEmail,
    receiver: receiverId,
    message: doc.message,
    createdAt: doc.createdAt.toISOString(),
  };
}

function ludoIsConnected(userId) {
  return onlineSockets.has(userId);
}

function ludoPendingInvitesFor(userId) {
  const result = [];
  for (const invite of ludoInvites.values()) {
    if (invite.inviteeId !== userId) continue;
    if (invite.status !== 'pending') continue;
    const game = ludoGames.get(invite.gameId);
    if (!game || game.status !== 'lobby') continue;
    result.push(invite);
  }
  return result;
}

function serializeLudoInvite(invite) {
  const game = ludoGames.get(invite.gameId);
  return {
    inviteId: invite.inviteId,
    gameId: invite.gameId,
    hostId: invite.hostId,
    hostName: invite.hostName,
    inviteeId: invite.inviteeId,
    playerCount: game ? game.targetPlayerCount : invite.playerCount,
    status: invite.status,
    createdAt: new Date(invite.createdAt).toISOString(),
    expiresAt: invite.expiresAt,
  };
}

function serializeLudoLobby(game) {
  return {
    gameId: game.gameId,
    hostId: game.hostId,
    status: game.status,
    targetPlayerCount: game.targetPlayerCount,
    deadline: game.lobbyDeadline,
    players: game.players.map((player) => ({
      userId: player.userId,
      name: player.name,
      color: player.color || null,
      connected: ludoIsConnected(player.userId),
    })),
    invites: game.invites
      .map((inviteId) => ludoInvites.get(inviteId))
      .filter(Boolean)
      .map((invite) => ({
        inviteId: invite.inviteId,
        inviteeId: invite.inviteeId,
        inviteeName: invite.inviteeName,
        status: invite.status,
        expiresAt: invite.expiresAt,
      })),
  };
}

function ludoMovableTokenIndexes(game) {
  if (game.status !== 'playing') return [];
  const player = game.players[game.state.turnIndex];
  if (!player || player.left) return [];
  const dice = game.state.diceValue;
  if (!dice) return [];

  const indexes = [];
  player.tokens.forEach((step, index) => {
    if (step === -1) {
      if (dice === 6) indexes.push(index);
    } else if (step + dice <= LUDO_PATH_STEPS) {
      indexes.push(index);
    }
  });
  return indexes;
}

function serializeLudoState(game) {
  const current = game.players[game.state.turnIndex] || null;
  return {
    gameId: game.gameId,
    status: game.status,
    playerCount: game.players.length,
    players: game.players.map((player) => ({
      userId: player.userId,
      name: player.name,
      color: player.color,
      connected: ludoIsConnected(player.userId),
      left: Boolean(player.left),
      tokens: player.tokens ? player.tokens.slice() : [],
    })),
    turnIndex: game.state.turnIndex,
    turnUserId: current ? current.userId : null,
    turnColor: current ? current.color : null,
    diceValue: game.state.diceValue,
    phase: game.state.phase,
    movableTokens: ludoMovableTokenIndexes(game),
    winners: game.winners.slice(),
    chat: game.chat.slice(-100),
    turnDeadline: game.state.turnDeadline,
    seq: game.state.seq,
    startedAt: game.startedAt ? new Date(game.startedAt).toISOString() : null,
  };
}

function ludoEmitState(game) {
  game.state.seq += 1;
  io.to(`ludo:${game.gameId}`).emit('ludo_state', serializeLudoState(game));
}

function ludoEmitLobby(game) {
  io.to(`ludo:${game.gameId}`).emit('ludo_lobby', serializeLudoLobby(game));
}

function clearLudoTimers(game) {
  if (game.turnTimeout) clearTimeout(game.turnTimeout);
  if (game.autoMoveTimeout) clearTimeout(game.autoMoveTimeout);
  if (game.lobbyTimeout) clearTimeout(game.lobbyTimeout);
  if (game.decisionTimeout) clearTimeout(game.decisionTimeout);
  game.turnTimeout = null;
  game.autoMoveTimeout = null;
  game.lobbyTimeout = null;
  game.decisionTimeout = null;
}

function ludoArmTurnTimer(game, delayMs = LUDO_TURN_TIMEOUT_MS) {
  if (game.turnTimeout) clearTimeout(game.turnTimeout);
  game.state.turnDeadline = Date.now() + delayMs;
  game.turnTimeout = setTimeout(() => {
    game.turnTimeout = null;
    if (game.status !== 'playing') return;
    if (game.state.phase === 'roll') {
      ludoRollForTurn(game, { auto: true });
    } else if (game.state.phase === 'move') {
      ludoAutoMove(game, { auto: true });
    }
  }, delayMs);
}

function ludoRefreshPendingInvites(game) {
  const expiresAt = Date.now() + LUDO_INVITE_TIMEOUT_MS;
  const pending = [];

  for (const inviteId of game.invites) {
    const invite = ludoInvites.get(inviteId);
    if (!invite || invite.status !== 'pending') continue;
    invite.expiresAt = expiresAt;
    pending.push(invite);
  }

  for (const invite of pending) {
    io.to(`user:${invite.inviteeId}`).emit('ludo_invited', serializeLudoInvite(invite));
    sendPushToUser(invite.inviteeId, {
      data: {
        type: 'ludo_invite',
        inviteId: invite.inviteId,
        gameId: game.gameId,
        hostId: game.hostId,
        hostName: invite.hostName,
        playerCount: game.targetPlayerCount,
        expiresAt,
      },
      highPriority: true,
      ttl: LUDO_INVITE_TIMEOUT_MS,
      collapseKey: `airmail-ludo-${invite.inviteId}`,
    }).catch(() => {});
  }

  return pending.length > 0;
}

function ludoArmLobbyTimer(game, delayMs = LUDO_INVITE_TIMEOUT_MS) {
  if (game.lobbyTimeout) clearTimeout(game.lobbyTimeout);
  if (game.decisionTimeout) {
    clearTimeout(game.decisionTimeout);
    game.decisionTimeout = null;
  }
  game.lobbyDeadline = Date.now() + delayMs;
  game.lobbyTimeout = setTimeout(() => {
    game.lobbyTimeout = null;
    ludoHandleLobbyDeadline(game);
  }, delayMs);
}

function ludoHandleLobbyDeadline(game) {
  if (game.status !== 'lobby') return;
  game.lobbyDeadline = null;

  if (game.players.length >= 2) {
    ludoStartGame(game);
    return;
  }

  ludoEnterHostDecision(game);
}

function ludoEnterHostDecision(game) {
  if (game.lobbyTimeout) clearTimeout(game.lobbyTimeout);
  game.lobbyTimeout = null;
  game.lobbyDeadline = null;

  if (game.decisionTimeout) clearTimeout(game.decisionTimeout);
  game.decisionTimeout = setTimeout(() => {
    game.decisionTimeout = null;
    if (game.status === 'lobby' && !game.lobbyDeadline) {
      ludoCancelLobby(game, 'No players joined');
    }
  }, LUDO_INVITE_TIMEOUT_MS);

  io.to(`user:${game.hostId}`).emit('ludo_no_accepts', serializeLudoLobby(game));
}

function ludoCheckLobby(game) {
  if (game.status !== 'lobby') return;

  const pending = game.invites
    .map((inviteId) => ludoInvites.get(inviteId))
    .filter((invite) => invite && invite.status === 'pending');
  const accepted = game.players.length - 1;

  if (game.players.length >= game.targetPlayerCount) {
    ludoStartGame(game);
    return;
  }

  if (pending.length === 0) {
    if (accepted >= 1) {
      ludoStartGame(game);
    } else {
      ludoEnterHostDecision(game);
    }
    return;
  }

  if (!game.lobbyDeadline) {
    ludoRefreshPendingInvites(game);
    ludoArmLobbyTimer(game);
  }

  ludoEmitLobby(game);
}

function ludoStartGame(game) {
  if (game.status !== 'lobby') return;
  if (game.players.length < 2) {
    ludoCancelLobby(game, 'Not enough players');
    return;
  }

  clearLudoTimers(game);
  game.lobbyDeadline = null;

  for (const inviteId of game.invites) {
    const invite = ludoInvites.get(inviteId);
    if (!invite) continue;
    if (invite.status === 'pending') {
      io.to(`user:${invite.inviteeId}`).emit('ludo_invite_cancelled', {
        inviteId,
        gameId: game.gameId,
        reason: 'Game started',
      });
    }
    ludoInvites.delete(inviteId);
  }
  game.invites = [];

  const colors = LUDO_COLOR_ORDER[game.players.length] || LUDO_COLOR_ORDER[4];
  game.players.forEach((player, index) => {
    player.color = colors[index];
    player.tokens = new Array(LUDO_TOKEN_COUNT).fill(-1);
    player.left = false;
    ludoUserGames.set(player.userId, game.gameId);
    io.in(`user:${player.userId}`).socketsJoin(`ludo:${game.gameId}`);
  });

  game.status = 'playing';
  game.startedAt = Date.now();
  game.chat = [];
  game.winners = [];
  game.state = {
    turnIndex: 0,
    diceValue: null,
    phase: 'roll',
    turnDeadline: null,
    seq: 0,
  };

  game.state.seq += 1;
  ludoArmTurnTimer(game);
  const state = serializeLudoState(game);
  io.to(`ludo:${game.gameId}`).emit('ludo_game_start', state);
  io.to(`ludo:${game.gameId}`).emit('ludo_state', state);
}

function ludoCancelLobby(game, reason = 'Host cancelled the game') {
  if (game.status !== 'lobby') return;

  clearLudoTimers(game);
  game.lobbyDeadline = null;
  game.status = 'cancelled';

  for (const inviteId of game.invites) {
    const invite = ludoInvites.get(inviteId);
    if (!invite) continue;
    if (invite.status === 'pending') {
      io.to(`user:${invite.inviteeId}`).emit('ludo_invite_cancelled', {
        inviteId,
        gameId: game.gameId,
        reason,
      });
    }
    ludoInvites.delete(inviteId);
  }
  game.invites = [];

  for (const player of game.players) {
    if (ludoUserGames.get(player.userId) === game.gameId) {
      ludoUserGames.delete(player.userId);
    }
  }
  ludoGames.delete(game.gameId);

  io.to(`ludo:${game.gameId}`).emit('ludo_lobby_cancelled', {
    gameId: game.gameId,
    reason,
  });
}

function ludoFinishGame(game, winnerPlayer = null, reason = '') {
  if (game.status !== 'playing') return;

  clearLudoTimers(game);
  game.status = 'finished';
  game.finishedAt = Date.now();

  if (winnerPlayer && !game.winners.includes(winnerPlayer.userId)) {
    game.winners.push(winnerPlayer.userId);
  }

  game.state.seq += 1;
  const state = serializeLudoState(game);
  io.to(`ludo:${game.gameId}`).emit('ludo_state', state);
  io.to(`ludo:${game.gameId}`).emit('ludo_game_over', {
    gameId: game.gameId,
    reason,
    winner: winnerPlayer
      ? {
          userId: winnerPlayer.userId,
          name: winnerPlayer.name,
          color: winnerPlayer.color,
        }
      : null,
    state,
  });

  for (const player of game.players) {
    if (ludoUserGames.get(player.userId) === game.gameId) {
      ludoUserGames.delete(player.userId);
    }
  }

  const cleanup = setTimeout(() => {
    ludoGames.delete(game.gameId);
  }, LUDO_FINISHED_RETENTION_MS);
  if (typeof cleanup.unref === 'function') cleanup.unref();
}

function ludoRollDiceValue() {
  return Math.floor(Math.random() * 6) + 1;
}

function ludoRollForTurn(game, { auto = false } = {}) {
  if (game.status !== 'playing') return null;
  if (game.state.phase !== 'roll') return null;

  if (game.turnTimeout) {
    clearTimeout(game.turnTimeout);
    game.turnTimeout = null;
  }
  game.state.turnDeadline = null;

  const dice = ludoRollDiceValue();
  game.state.diceValue = dice;
  game.state.phase = 'move';
  const movable = ludoMovableTokenIndexes(game);

  if (movable.length === 0) {
    ludoEmitState(game);
    game.autoMoveTimeout = setTimeout(() => {
      game.autoMoveTimeout = null;
      ludoAdvanceTurn(game);
    }, auto ? 500 : 1000);
    return dice;
  }

  if (auto) {
    ludoEmitState(game);
    game.autoMoveTimeout = setTimeout(() => {
      game.autoMoveTimeout = null;
      ludoAutoMove(game, { auto: true });
    }, 900);
    return dice;
  }

  const player = game.players[game.state.turnIndex];
  const allInYard = player.tokens.every((step) => step === -1);

  if (movable.length === 1 || allInYard) {
    ludoEmitState(game);
    game.autoMoveTimeout = setTimeout(() => {
      game.autoMoveTimeout = null;
      if (game.status !== 'playing' || game.state.phase !== 'move') return;
      ludoApplyMove(game, movable[0], { auto: false });
    }, 500);
    return dice;
  }

  ludoArmTurnTimer(game);
  ludoEmitState(game);
  return dice;
}

function ludoChooseAutoToken(game, movable) {
  const player = game.players[game.state.turnIndex];
  const dice = game.state.diceValue;
  const offset = LUDO_START_OFFSET[player.color];
  const opponentPositions = new Set();

  for (const other of game.players) {
    if (other === player || other.left) continue;
    const otherOffset = LUDO_START_OFFSET[other.color];
    other.tokens.forEach((step) => {
      if (step >= 0 && step < 51) {
        opponentPositions.add((otherOffset + step) % 52);
      }
    });
  }

  let bestIndex = movable[0];
  let bestScore = -Infinity;

  for (const index of movable) {
    const step = player.tokens[index];
    let score = 0;

    if (step === -1) {
      score = 30;
    } else {
      const target = step + dice;
      score = target;
      if (target === LUDO_PATH_STEPS) {
        score += 1000;
      } else if (target >= 51) {
        score += 200;
      } else {
        const abs = (offset + target) % 52;
        if (!LUDO_SAFE_CIRCUIT.has(abs) && opponentPositions.has(abs)) {
          score += 500;
        }
      }
    }

    if (score > bestScore) {
      bestScore = score;
      bestIndex = index;
    }
  }

  return bestIndex;
}

function ludoAutoMove(game, { auto = false } = {}) {
  if (game.status !== 'playing' || game.state.phase !== 'move') return;

  if (game.turnTimeout) {
    clearTimeout(game.turnTimeout);
    game.turnTimeout = null;
  }
  if (game.autoMoveTimeout) {
    clearTimeout(game.autoMoveTimeout);
    game.autoMoveTimeout = null;
  }

  const movable = ludoMovableTokenIndexes(game);
  if (movable.length === 0) {
    ludoAdvanceTurn(game);
    return;
  }

  ludoApplyMove(game, ludoChooseAutoToken(game, movable), { auto });
}

function ludoApplyMove(game, tokenIndex, { auto = false } = {}) {
  if (game.status !== 'playing' || game.state.phase !== 'move') return false;

  const movable = ludoMovableTokenIndexes(game);
  if (!movable.includes(tokenIndex)) return false;

  if (game.turnTimeout) {
    clearTimeout(game.turnTimeout);
    game.turnTimeout = null;
  }
  if (game.autoMoveTimeout) {
    clearTimeout(game.autoMoveTimeout);
    game.autoMoveTimeout = null;
  }

  const player = game.players[game.state.turnIndex];
  const dice = game.state.diceValue;
  let extraRoll = dice === 6;
  let captured = 0;

  if (player.tokens[tokenIndex] === -1) {
    player.tokens[tokenIndex] = 0;
    extraRoll = true;
  } else {
    player.tokens[tokenIndex] += dice;
    if (player.tokens[tokenIndex] === LUDO_PATH_STEPS) {
      extraRoll = true;
    }
  }

  const step = player.tokens[tokenIndex];
  if (step >= 0 && step < 51) {
    const abs = (LUDO_START_OFFSET[player.color] + step) % 52;
    if (!LUDO_SAFE_CIRCUIT.has(abs)) {
      for (const other of game.players) {
        if (other === player || other.left) continue;
        const otherOffset = LUDO_START_OFFSET[other.color];
        other.tokens.forEach((otherStep, otherIndex) => {
          if (otherStep >= 0 && otherStep < 51) {
            const otherAbs = (otherOffset + otherStep) % 52;
            if (otherAbs === abs) {
              other.tokens[otherIndex] = -1;
              captured += 1;
            }
          }
        });
      }
      if (captured > 0) extraRoll = true;
    }
  }

  const won = player.tokens.every((value) => value === LUDO_PATH_STEPS);
  if (won) {
    game.state.diceValue = null;
    game.state.phase = 'roll';
    ludoFinishGame(game, player, 'All tokens reached home');
    return true;
  }

  game.state.diceValue = null;
  game.state.phase = 'roll';

  if (extraRoll) {
    ludoArmTurnTimer(game, auto ? 3000 : LUDO_TURN_TIMEOUT_MS);
    ludoEmitState(game);
  } else {
    ludoAdvanceTurn(game);
  }

  return true;
}

function ludoAdvanceTurn(game) {
  if (game.status !== 'playing') return;

  if (game.autoMoveTimeout) {
    clearTimeout(game.autoMoveTimeout);
    game.autoMoveTimeout = null;
  }

  const activePlayers = game.players.filter((player) => !player.left);
  if (activePlayers.length <= 1) {
    ludoFinishGame(game, activePlayers[0] || null, 'Opponents left the game');
    return;
  }

  const total = game.players.length;
  let nextIndex = game.state.turnIndex;
  for (let i = 1; i <= total; i += 1) {
    const candidate = (game.state.turnIndex + i) % total;
    if (!game.players[candidate].left) {
      nextIndex = candidate;
      break;
    }
  }

  game.state.turnIndex = nextIndex;
  game.state.diceValue = null;
  game.state.phase = 'roll';
  ludoArmTurnTimer(game);
  ludoEmitState(game);
}

function signToken(user) {
  return jwt.sign({ id: user._id.toString() }, JWT_SECRET, { expiresIn: TOKEN_TTL });
}

let firebaseMessaging = null;

function initFirebaseMessaging() {
  if (!firebaseApp || !firebaseMessagingApi) return;

  const rawServiceAccount = process.env.FIREBASE_SERVICE_ACCOUNT;
  try {
    let credential = null;

    if (rawServiceAccount && rawServiceAccount.trim()) {
      const value = rawServiceAccount.trim();
      const json = value.startsWith('{')
        ? JSON.parse(value)
        : JSON.parse(Buffer.from(value, 'base64').toString('utf8'));
      credential = firebaseApp.cert(json);
    } else if (process.env.GOOGLE_APPLICATION_CREDENTIALS) {
      credential = firebaseApp.applicationDefault();
    } else {
      console.log(
        'FCM disabled: set FIREBASE_SERVICE_ACCOUNT or GOOGLE_APPLICATION_CREDENTIALS'
      );
      return;
    }

    const app = firebaseApp.getApps().length
      ? firebaseApp.getApp()
      : firebaseApp.initializeApp({ credential });
    firebaseMessaging = firebaseMessagingApi.getMessaging(app);
    console.log('FCM enabled');
  } catch (err) {
    firebaseMessaging = null;
    console.error('FCM initialization failed:', err.message);
  }
}

const INVALID_FCM_TOKEN_CODES = new Set([
  'messaging/registration-token-not-registered',
  'messaging/invalid-registration-token',
  'messaging/invalid-argument',
]);

async function sendPushToUser(
  userId,
  {
    data = {},
    notification = null,
    channelId = null,
    highPriority = false,
    ttl = null,
    collapseKey = null,
  } = {}
) {
  if (!firebaseMessaging) return;

  try {
    const user = await User.findById(userId).select('fcmTokens').lean();
    const tokens = [
      ...new Set(
        (user && Array.isArray(user.fcmTokens) ? user.fcmTokens : []).filter(
          (token) => typeof token === 'string' && token.length > 0
        )
      ),
    ];
    if (tokens.length === 0) return;

    const stringData = {};
    for (const [key, value] of Object.entries(data)) {
      if (value === undefined || value === null) continue;
      stringData[key] = String(value);
    }

    const message = {
      tokens,
      data: stringData,
      android: {
        priority: highPriority ? 'high' : 'normal',
      },
    };

    if (notification) {
      message.notification = {
        title: notification.title || 'AirMail',
        body: notification.body || '',
      };
    }
    if (ttl !== null) message.android.ttl = ttl;
    if (collapseKey) message.android.collapseKey = collapseKey;
    if (channelId) {
      message.android.notification = { channelId };
    }

    const response = await firebaseMessaging.sendEachForMulticast(message);
    const invalidTokens = [];
    response.responses.forEach((result, index) => {
      if (result.success) return;
      const code = result.error && result.error.code;
      if (INVALID_FCM_TOKEN_CODES.has(code)) {
        invalidTokens.push(tokens[index]);
      }
    });

    if (invalidTokens.length > 0) {
      await User.updateOne(
        { _id: userId },
        { $pull: { fcmTokens: { $in: invalidTokens } } }
      );
    }
  } catch (err) {
    console.error('FCM send error:', err.message);
  }
}

function auth(req, res, next) {
  const header = req.headers.authorization || '';
  const token = header.startsWith('Bearer ') ? header.slice(7).trim() : null;

  if (!token) {
    return res.status(401).json({ message: 'Authentication required' });
  }

  try {
    const payload = jwt.verify(token, JWT_SECRET);
    if (!payload || !mongoose.isValidObjectId(payload.id)) {
      return res.status(401).json({ message: 'Invalid session' });
    }
    req.userId = payload.id;
    return next();
  } catch (err) {
    return res.status(401).json({ message: 'Session expired. Please sign in again.' });
  }
}

function rateLimit({ windowMs, max }) {
  const hits = new Map();

  const cleanup = setInterval(() => {
    const now = Date.now();
    for (const [key, entry] of hits) {
      if (entry.reset <= now) hits.delete(key);
    }
  }, windowMs);
  if (typeof cleanup.unref === 'function') cleanup.unref();

  return (req, res, next) => {
    const now = Date.now();
    const key = req.ip || 'unknown';
    const entry = hits.get(key);

    if (!entry || entry.reset <= now) {
      hits.set(key, { count: 1, reset: now + windowMs });
      return next();
    }

    entry.count += 1;
    if (entry.count > max) {
      return res.status(429).json({ message: 'Too many requests. Please try again later.' });
    }
    return next();
  };
}

const authLimiter = rateLimit({ windowMs: 15 * 60 * 1000, max: 30 });
const apiLimiter = rateLimit({ windowMs: 60 * 1000, max: 180 });

app.get('/api/health', (req, res) => {
  res.json({ status: 'ok' });
});

app.get('/api/ice-servers', async (req, res) => {
  const turnUrl = process.env.TURN_URL;
  const turnUsername = process.env.TURN_USERNAME;
  const turnCredential = process.env.TURN_CREDENTIAL;
  const meteredApiKey = process.env.METERED_API_KEY;
  const meteredDomain = process.env.METERED_DOMAIN;

  const defaultStun = [
    {
      urls: [
        'stun:stun.l.google.com:19302',
        'stun:stun1.l.google.com:19302',
        'stun:stun2.l.google.com:19302',
        'stun:stun3.l.google.com:19302',
        'stun:stun4.l.google.com:19302',
      ],
    },
  ];

  if (meteredApiKey && meteredDomain) {
    try {
      const cleanDomain = meteredDomain
        .replace(/^https?:\/\//, '')
        .replace(/\.metered\.live\/?$/, '')
        .trim();
      const key = meteredApiKey.trim();

      const endpoints = [
        `https://${cleanDomain}.metered.live/api/v2/turn/credentials?secretKey=${key}`,
        `https://${cleanDomain}.metered.live/api/v1/turn/credentials?apiKey=${key}`,
        `https://${cleanDomain}.metered.live/api/v1/turn/credentials?secretKey=${key}`,
      ];

      for (const url of endpoints) {
        try {
          const response = await fetch(url);
          if (response.ok) {
            const meteredServers = await response.json();
            if (Array.isArray(meteredServers) && meteredServers.length > 0) {
              return res.json({ iceServers: meteredServers });
            }
          }
        } catch (_) {}
      }
    } catch (e) {
      console.error('Error fetching Metered ICE servers:', e.message);
    }
  }

  const iceServers = [...defaultStun];
  if (turnUrl && turnUsername && turnCredential) {
    iceServers.push({
      urls: turnUrl.split(',').map((u) => u.trim()).filter(Boolean),
      username: turnUsername,
      credential: turnCredential,
    });
  } else {
    iceServers.push({
      urls: [
        'turn:standard.relay.metered.ca:80',
        'turn:standard.relay.metered.ca:80?transport=tcp',
        'turn:standard.relay.metered.ca:443',
        'turns:standard.relay.metered.ca:443?transport=tcp',
      ],
      username: '1c3660af9080843e40305865',
      credential: 'CkTLHwErmL12fwMn',
    });
  }

  return res.json({ iceServers });
});

app.post('/api/auth/register', authLimiter, async (req, res) => {
  const name = typeof req.body.name === 'string' ? req.body.name.trim() : '';
  const email = typeof req.body.email === 'string' ? req.body.email.trim().toLowerCase() : '';
  const password = typeof req.body.password === 'string' ? req.body.password : '';

  if (name.length < 1 || name.length > 80) {
    return res.status(400).json({ message: 'Name must be between 1 and 80 characters' });
  }
  if (!EMAIL_RE.test(email)) {
    return res.status(400).json({ message: 'Please provide a valid email address' });
  }
  if (password.length < 6 || password.length > 128) {
    return res.status(400).json({ message: 'Password must be between 6 and 128 characters' });
  }

  try {
    const existingUser = await User.findOne({ email });
    if (existingUser) {
      return res.status(409).json({ message: 'An account with this email already exists' });
    }

    const hashedPassword = await bcrypt.hash(password, 12);
    const user = await User.create({ name, email, password: hashedPassword });

    return res.status(201).json({
      token: signToken(user),
      user: publicUser(user),
    });
  } catch (err) {
    if (err && err.code === 11000) {
      return res.status(409).json({ message: 'An account with this email already exists' });
    }
    console.error('Register error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.post('/api/auth/login', authLimiter, async (req, res) => {
  const email = typeof req.body.email === 'string' ? req.body.email.trim().toLowerCase() : '';
  const password = typeof req.body.password === 'string' ? req.body.password : '';

  if (!EMAIL_RE.test(email) || password.length === 0) {
    return res.status(400).json({ message: 'Invalid credentials' });
  }

  try {
    const user = await User.findOne({ email });
    if (!user) {
      return res.status(400).json({ message: 'Invalid credentials' });
    }

    const isMatch = await bcrypt.compare(password, user.password);
    if (!isMatch) {
      return res.status(400).json({ message: 'Invalid credentials' });
    }

    return res.json({
      token: signToken(user),
      user: publicUser(user),
    });
  } catch (err) {
    console.error('Login error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.get('/api/auth/me', auth, async (req, res) => {
  try {
    const user = await User.findById(req.userId).select(PUBLIC_USER_FIELDS);
    if (!user) {
      return res.status(401).json({ message: 'Account no longer exists' });
    }
    return res.json({ user: publicUser(user) });
  } catch (err) {
    console.error('Me error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.post('/api/push/register', apiLimiter, auth, async (req, res) => {
  const token = typeof req.body.token === 'string' ? req.body.token.trim() : '';

  if (token.length < 20 || token.length > 4096) {
    return res.status(400).json({ message: 'Invalid push token' });
  }

  try {
    await User.updateOne({ _id: req.userId }, { $addToSet: { fcmTokens: token } });
    return res.json({ ok: true });
  } catch (err) {
    console.error('Push token register error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.post('/api/push/unregister', apiLimiter, auth, async (req, res) => {
  const token = typeof req.body.token === 'string' ? req.body.token.trim() : '';

  if (token.length === 0) {
    return res.status(400).json({ message: 'Invalid push token' });
  }

  try {
    await User.updateOne({ _id: req.userId }, { $pull: { fcmTokens: token } });
    return res.json({ ok: true });
  } catch (err) {
    console.error('Push token unregister error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.post('/api/users/profile', apiLimiter, auth, async (req, res) => {
  const avatar = typeof req.body.avatar === 'string' ? req.body.avatar : '';
  try {
    const user = await User.findByIdAndUpdate(
      req.userId,
      { avatar },
      { new: true }
    ).select(PUBLIC_USER_FIELDS);

    if (!user) {
      return res.status(404).json({ message: 'User not found' });
    }

    const payload = {
      userId: req.userId.toString(),
      avatar: user.avatar || '',
    };

    const related = await getRelatedUserIds(req.userId);
    for (const rId of related) {
      io.to(`user:${rId}`).emit('profile_updated', payload);
    }
    io.to(`user:${req.userId.toString()}`).emit('profile_updated', payload);

    return res.json({ ok: true, user: publicUser(user) });
  } catch (err) {
    console.error('Update profile error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.put('/api/users/profile', apiLimiter, auth, async (req, res) => {
  const avatar = typeof req.body.avatar === 'string' ? req.body.avatar : '';
  try {
    const user = await User.findByIdAndUpdate(
      req.userId,
      { avatar },
      { new: true }
    ).select(PUBLIC_USER_FIELDS);

    if (!user) {
      return res.status(404).json({ message: 'User not found' });
    }

    const payload = {
      userId: req.userId.toString(),
      avatar: user.avatar || '',
    };

    const related = await getRelatedUserIds(req.userId);
    for (const rId of related) {
      io.to(`user:${rId}`).emit('profile_updated', payload);
    }
    io.to(`user:${req.userId.toString()}`).emit('profile_updated', payload);

    return res.json({ ok: true, user: publicUser(user) });
  } catch (err) {
    console.error('Update profile error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

async function listContacts(req, res) {
  try {
    const docs = await Contact.find({ owner: req.userId })
      .populate('contact', PUBLIC_USER_FIELDS)
      .sort({ createdAt: -1 });

    const contacts = docs
      .map((doc) => doc.contact)
      .filter(Boolean)
      .map(publicUser)
      .sort((a, b) => a.name.localeCompare(b.name));

    return res.json(contacts);
  } catch (err) {
    console.error('Contacts error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
}

app.get('/api/users', apiLimiter, auth, listContacts);
app.get('/api/contacts', apiLimiter, auth, listContacts);

app.get('/api/contacts/search', apiLimiter, auth, async (req, res) => {
  const email =
    typeof req.query.email === 'string' ? req.query.email.trim().toLowerCase() : '';

  if (!EMAIL_RE.test(email)) {
    return res.status(400).json({ message: 'Please provide a valid email address' });
  }

  try {
    const user = await User.findOne({ email }).select(PUBLIC_USER_FIELDS);
    if (!user) {
      return res.status(404).json({ message: 'No user found with that email' });
    }
    if (user._id.toString() === req.userId) {
      return res.status(400).json({ message: 'You cannot add yourself' });
    }

    const isContact = await Contact.exists({
      owner: req.userId,
      contact: user._id,
    });

    return res.json({ user: publicUser(user), isContact: Boolean(isContact) });
  } catch (err) {
    console.error('Contact search error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.post('/api/contacts', apiLimiter, auth, async (req, res) => {
  const email =
    typeof req.body.email === 'string' ? req.body.email.trim().toLowerCase() : '';

  if (!EMAIL_RE.test(email)) {
    return res.status(400).json({ message: 'Please provide a valid email address' });
  }

  try {
    const contact = await User.findOne({ email }).select(PUBLIC_USER_FIELDS);
    if (!contact) {
      return res.status(404).json({ message: 'No user found with that email' });
    }
    if (contact._id.toString() === req.userId) {
      return res.status(400).json({ message: 'You cannot add yourself' });
    }

    const existing = await Contact.exists({
      owner: req.userId,
      contact: contact._id,
    });
    if (existing) {
      return res.status(409).json({ message: 'This user is already in your contacts' });
    }

    await Contact.create({ owner: req.userId, contact: contact._id });
    return res.status(201).json(publicUser(contact));
  } catch (err) {
    if (err && err.code === 11000) {
      return res.status(409).json({ message: 'This user is already in your contacts' });
    }
    console.error('Add contact error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.delete('/api/contacts/:userId', apiLimiter, auth, async (req, res) => {
  const { userId } = req.params;

  if (!mongoose.isValidObjectId(userId)) {
    return res.status(400).json({ message: 'Invalid contact' });
  }

  try {
    const result = await Contact.deleteOne({
      owner: req.userId,
      contact: userId,
    });

    return res.json({ removed: result.deletedCount > 0 });
  } catch (err) {
    console.error('Remove contact error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.get('/api/chats', apiLimiter, auth, async (req, res) => {
  try {
    const [messages, unread] = await Promise.all([
      Message.find({
        $or: [{ sender: req.userId }, { receiver: req.userId }],
      })
        .sort({ createdAt: -1 })
        .limit(500)
        .populate('sender', PUBLIC_USER_FIELDS)
        .populate('receiver', PUBLIC_USER_FIELDS),
      Message.aggregate([
        {
          $match: {
            receiver: new mongoose.Types.ObjectId(req.userId),
            readAt: { $exists: true, $eq: null },
          },
        },
        { $group: { _id: '$sender', count: { $sum: 1 } } },
      ]),
    ]);

    const unreadBySender = new Map(
      unread.map((entry) => [entry._id.toString(), entry.count])
    );
    const chats = new Map();

    for (const message of messages) {
      if (!message.sender || !message.receiver) continue;

      const senderId = message.sender._id.toString();
      const receiverId = message.receiver._id.toString();
      const other = senderId === req.userId.toString() ? message.receiver : message.sender;
      const otherId = other._id.toString();

      if (chats.has(otherId)) continue;

      chats.set(otherId, {
        user: publicUser(other),
        lastMessage: message.message,
        lastMessageAt: message.createdAt.toISOString(),
        unreadCount: unreadBySender.get(otherId) || 0,
      });
    }

    return res.json([...chats.values()]);
  } catch (err) {
    console.error('Chats error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.post('/api/messages', apiLimiter, auth, async (req, res) => {
  const { receiverId } = req.body;
  const text = typeof req.body.message === 'string' ? req.body.message.trim() : '';

  if (!mongoose.isValidObjectId(receiverId)) {
    return res.status(400).json({ message: 'Invalid recipient' });
  }
  if (receiverId === req.userId.toString()) {
    return res.status(400).json({ message: 'You cannot message yourself' });
  }
  if (text.length < 1 || text.length > 5000) {
    return res.status(400).json({ message: 'Message must be between 1 and 5000 characters' });
  }

  try {
    const receiver = await User.exists({ _id: receiverId });
    if (!receiver) {
      return res.status(404).json({ message: 'Recipient not found' });
    }

    const newMessage = await Message.create({
      sender: req.userId,
      receiver: receiverId,
      message: text,
      readAt: null,
    });

    await ensureContact(req.userId, receiverId).catch((err) =>
      console.error('Auto contact error:', err.message)
    );

    const senderUser = await User.findById(req.userId).select(PUBLIC_USER_FIELDS).lean();
    const payload = serializeMessage(newMessage, senderUser);
    broadcastMessage(payload);
    sendPushToUser(receiverId, {
      notification: {
        title: senderUser && senderUser.name ? senderUser.name : 'New message',
        body: text,
      },
      data: {
        type: 'message',
        messageId: newMessage._id.toString(),
        senderId: req.userId.toString(),
        senderName: senderUser ? senderUser.name : '',
        senderEmail: senderUser ? senderUser.email : '',
        receiverId: receiverId.toString(),
        message: text,
        createdAt: newMessage.createdAt.toISOString(),
      },
      channelId: 'airmail_messages_v2',
      highPriority: true,
    }).catch(() => {});
    return res.status(201).json(payload);
  } catch (err) {
    console.error('Send message error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.post('/api/messages/:userId/read', apiLimiter, auth, async (req, res) => {
  const { userId } = req.params;

  if (!mongoose.isValidObjectId(userId)) {
    return res.status(400).json({ message: 'Invalid contact' });
  }

  try {
    const result = await Message.updateMany(
      {
        sender: userId,
        receiver: req.userId,
        readAt: { $exists: true, $eq: null },
      },
      { $set: { readAt: new Date() } }
    );

    return res.json({ marked: result.modifiedCount });
  } catch (err) {
    console.error('Mark read error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.get('/api/messages/:userId', apiLimiter, auth, async (req, res) => {
  const { userId } = req.params;

  if (!mongoose.isValidObjectId(userId)) {
    return res.status(400).json({ message: 'Invalid contact' });
  }

  try {
    const messages = await Message.find({
      $or: [
        { sender: req.userId, receiver: userId },
        { sender: userId, receiver: req.userId },
      ],
    }).sort({ createdAt: 1 });

    return res.json(messages.map(serializeMessage));
  } catch (err) {
    console.error('Messages error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.get('/api/calls', apiLimiter, auth, async (req, res) => {
  try {
    const records = await CallRecord.find({
      $or: [{ caller: req.userId }, { receiver: req.userId }],
      hiddenFor: { $ne: req.userId },
    })
      .sort({ createdAt: -1 })
      .limit(50)
      .populate('caller', PUBLIC_USER_FIELDS)
      .populate('receiver', PUBLIC_USER_FIELDS)
      .lean();

    const formatted = records.map((record) => {
      const isCaller =
        record.caller &&
        record.caller._id.toString() === req.userId.toString();
      const peer = isCaller ? record.receiver : record.caller;
      let status = record.status;
      if (!isCaller && status === 'cancelled') {
        status = 'missed';
      }

      return {
        id: record._id.toString(),
        callId: record.callId,
        peer: peer
          ? publicUser(peer)
          : { id: '', name: 'Unknown User', email: '', online: false },
        direction: isCaller ? 'outgoing' : 'incoming',
        status,
        duration: record.duration || 0,
        createdAt: record.createdAt
          ? record.createdAt.toISOString()
          : new Date().toISOString(),
      };
    });

    return res.json(formatted);
  } catch (err) {
    console.error('Call history error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.delete('/api/calls', apiLimiter, auth, async (req, res) => {
  try {
    await CallRecord.updateMany(
      {
        $or: [{ caller: req.userId }, { receiver: req.userId }],
      },
      { $addToSet: { hiddenFor: req.userId } }
    );
    return res.json({ cleared: true });
  } catch (err) {
    console.error('Clear call history error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.post('/api/calls/:callId/reject', apiLimiter, auth, async (req, res) => {
  const callId = req.params.callId;
  const call = typeof callId === 'string' ? activeCalls.get(callId) : null;

  if (!call || call.receiverId !== req.userId) {
    return res.status(404).json({ message: 'Call is no longer available' });
  }
  if (call.acceptedAt) {
    return res.status(409).json({ message: 'Call already answered' });
  }

  endActiveCall(callId, 'Declined');
  return res.json({ ok: true });
});

app.get('/api/ludo/invitations', apiLimiter, auth, async (req, res) => {
  try {
    const invitations = ludoPendingInvitesFor(req.userId.toString()).map(
      serializeLudoInvite
    );
    return res.json({ invitations });
  } catch (err) {
    console.error('Ludo invitations error:', err.message);
    return res.status(500).json({ message: 'Server error' });
  }
});

app.use((req, res) => {
  res.status(404).json({ message: 'Not found' });
});

app.use((err, req, res, next) => {
  if (res.headersSent) return next(err);

  if (err && err.type === 'entity.too.large') {
    return res.status(413).json({ message: 'Request payload is too large' });
  }
  if (err instanceof SyntaxError) {
    return res.status(400).json({ message: 'Invalid JSON payload' });
  }

  console.error('Unhandled error:', err.message);
  return res.status(500).json({ message: 'Server error' });
});

const server = http.createServer(app);
const io = new Server(server, {
  cors: { origin: CORS_ORIGIN },
  pingInterval: 10000,
  pingTimeout: 30000,
});

io.use((socket, next) => {
  const token = socket.handshake.auth && socket.handshake.auth.token;

  if (!token) {
    return next(new Error('Authentication required'));
  }

  try {
    const payload = jwt.verify(token, JWT_SECRET);
    if (!payload || !mongoose.isValidObjectId(payload.id)) {
      return next(new Error('Invalid session'));
    }
    socket.userId = payload.id;
    return next();
  } catch (err) {
    return next(new Error('Invalid session'));
  }
});

io.on('connection', (socket) => {
  const userId = socket.userId.toString();
  socket.join(`user:${userId}`);

  const pending = pendingDisconnects.get(userId);
  if (pending) {
    clearTimeout(pending);
    pendingDisconnects.delete(userId);
  }

  const firstConnection = !onlineSockets.has(userId);
  if (firstConnection) onlineSockets.set(userId, new Set());
  onlineSockets.get(userId).add(socket.id);

  socket.on('disconnect', async () => {
    const sockets = onlineSockets.get(userId);
    if (!sockets) return;

    sockets.delete(socket.id);
    if (sockets.size > 0) return;

    if (pendingDisconnects.has(userId)) {
      clearTimeout(pendingDisconnects.get(userId));
    }

    const timer = setTimeout(async () => {
      pendingDisconnects.delete(userId);
      const activeUserSockets = onlineSockets.get(userId);
      if (activeUserSockets && activeUserSockets.size > 0) {
        return;
      }

      onlineSockets.delete(userId);

      const callId = userCalls.get(userId);
      if (callId) {
        endActiveCall(callId, 'Connection lost', userId);
      }

      const ludoGameId = ludoUserGames.get(userId);
      const ludoGame = ludoGameId ? ludoGames.get(ludoGameId) : null;
      if (ludoGame) {
        if (ludoGame.status === 'lobby' && ludoGame.hostId === userId) {
          ludoCancelLobby(ludoGame, 'Host disconnected');
        } else if (ludoGame.status === 'playing') {
          ludoEmitState(ludoGame);
        } else if (ludoGame.status === 'lobby') {
          ludoEmitLobby(ludoGame);
        }
      }

      try {
        await broadcastPresence(userId, false);
      } catch (err) {
        console.error('Presence broadcast error:', err.message);
      }
    }, DISCONNECT_GRACE_PERIOD_MS);

    pendingDisconnects.set(userId, timer);
  });

  socket.on('typing', (payload) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const receiverId = body.receiverId;

    if (!mongoose.isValidObjectId(receiverId)) return;
    if (receiverId === userId) return;

    io.to(`user:${receiverId}`).emit('typing', {
      userId,
      typing: body.typing === true,
    });
  });

  socket.on('profile_update', async (payload) => {
    try {
      const avatar = payload && typeof payload.avatar === 'string' ? payload.avatar : '';
      await User.findByIdAndUpdate(socket.userId, { avatar });
      const updateData = {
        userId: socket.userId.toString(),
        avatar,
      };
      const related = await getRelatedUserIds(socket.userId);
      for (const rId of related) {
        io.to(`user:${rId}`).emit('profile_updated', updateData);
      }
      io.to(`user:${socket.userId.toString()}`).emit('profile_updated', updateData);
    } catch (e) {
      console.error('profile_update error:', e.message);
    }
  });

  socket.on('peer_profile_sync', (payload) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const receiverId = body.receiverId;
    if (!receiverId || receiverId === userId) return;
    io.to(`user:${receiverId}`).emit('profile_updated', {
      userId,
      avatar: typeof body.avatar === 'string' ? body.avatar : '',
    });
  });

  socket.on('call_invite', async (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const receiverId = body.receiverId;

    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    try {
      if (!mongoose.isValidObjectId(receiverId) || receiverId === userId) {
        throw new Error('Invalid recipient');
      }
      if (body.callType && body.callType !== 'audio') {
        throw new Error('Unsupported call type');
      }
      if (userCalls.has(userId)) {
        throw new Error('You are already in a call');
      }
      if (userCalls.has(receiverId)) {
        throw new Error('User is already in a call');
      }

      const [caller, receiver, related, receiverDoc] = await Promise.all([
        User.findById(userId).select(PUBLIC_USER_FIELDS).lean(),
        User.findById(receiverId).select(PUBLIC_USER_FIELDS).lean(),
        getRelatedUserIds(userId),
        User.findById(receiverId).select('fcmTokens').lean(),
      ]);

      if (!caller || !receiver) throw new Error('User not found');
      if (!related.has(receiverId)) {
        throw new Error('You cannot call this user');
      }
      if (userCalls.has(userId) || userCalls.has(receiverId)) {
        throw new Error('User is already in a call');
      }

      const receiverHasPush = Boolean(
        receiverDoc &&
          Array.isArray(receiverDoc.fcmTokens) &&
          receiverDoc.fcmTokens.length > 0
      );
      if (!onlineSockets.has(receiverId) && !receiverHasPush) {
        try {
          await CallRecord.create({
            callId: randomUUID(),
            caller: userId,
            receiver: receiverId,
            callType: 'audio',
            status: 'missed',
            duration: 0,
            createdAt: new Date(),
          });
        } catch (_) {}
        throw new Error('User is offline');
      }

      const call = {
        callId: randomUUID(),
        callerId: userId,
        receiverId,
        callType: 'audio',
        createdAt: new Date(),
        acceptedAt: null,
        timeout: null,
      };

      activeCalls.set(call.callId, call);
      userCalls.set(userId, call.callId);
      userCalls.set(receiverId, call.callId);

      if (onlineSockets.has(receiverId)) {
        io.to(`user:${receiverId}`).emit('call_incoming', {
          callId: call.callId,
          callType: call.callType,
          caller: {
            id: userId,
            name: caller.name,
            email: caller.email,
          },
        });
      }
      armCallTimeout(call);

      if (receiverHasPush) {
        sendPushToUser(receiverId, {
          data: {
            type: 'call',
            callId: call.callId,
            callType: call.callType,
            callerId: userId,
            callerName: caller.name,
            callerEmail: caller.email,
            createdAt: call.createdAt.toISOString(),
          },
          highPriority: true,
          ttl: CALL_RING_TIMEOUT_MS,
          collapseKey: `airmail-call-${call.callId}`,
        }).catch(() => {});
      }

      reply({ ok: true, callId: call.callId, callType: call.callType });
    } catch (err) {
      reply({ ok: false, error: err.message });
    }
  });

  socket.on('call_accept', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const callId = body.callId;
    const call = typeof callId === 'string' ? activeCalls.get(callId) : null;

    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    if (!call) {
      reply({ ok: false, error: 'Call is no longer available' });
      return;
    }
    if (call.receiverId !== userId) {
      reply({ ok: false, error: 'You cannot answer this call' });
      return;
    }
    if (call.acceptedAt) {
      reply({ ok: false, error: 'Call already answered' });
      return;
    }

    if (call.timeout) {
      clearTimeout(call.timeout);
      call.timeout = null;
    }
    call.acceptedAt = new Date();

    io.to(`user:${call.callerId}`).emit('call_accepted', {
      callId: call.callId,
      callType: call.callType,
    });

    reply({ ok: true });
  });

  socket.on('call_reject', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const callId = body.callId;
    const call = typeof callId === 'string' ? activeCalls.get(callId) : null;

    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    if (!call || call.receiverId !== userId) {
      reply({ ok: false, error: 'Call is no longer available' });
      return;
    }

    endActiveCall(callId, call.acceptedAt ? 'Call ended' : 'Declined', userId);
    reply({ ok: true });
  });

  socket.on('call_end', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const callId = body.callId;
    const call = typeof callId === 'string' ? activeCalls.get(callId) : null;

    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    if (!call || !callOtherUserId(call, userId)) {
      reply({ ok: false, error: 'Call is no longer available' });
      return;
    }

    endActiveCall(
      callId,
      call.acceptedAt ? 'Call ended' : 'Call cancelled',
      userId
    );
    reply({ ok: true });
  });

  socket.on('webrtc_signal', (payload) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const callId = body.callId;
    const call = typeof callId === 'string' ? activeCalls.get(callId) : null;
    const data = body.data;

    if (!call || !call.acceptedAt) return;
    if (!data || typeof data !== 'object') return;
    if (!['offer', 'answer', 'candidate'].includes(data.type)) return;

    const otherId = callOtherUserId(call, userId);
    if (!otherId) return;

    io.to(`user:${otherId}`).emit('webrtc_signal', {
      callId,
      from: userId,
      data,
    });
  });

  socket.on('ludo_invite', async (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    try {
      if (ludoUserGames.has(userId)) {
        throw new Error('You are already in a Ludo game');
      }

      const playerCount = Number(body.playerCount);
      if (![2, 3, 4].includes(playerCount)) {
        throw new Error('Choose 2 to 4 players');
      }

      const rawInvitees = Array.isArray(body.inviteeIds) ? body.inviteeIds : [];
      const inviteeIds = [...new Set(rawInvitees.map((id) => String(id)))];
      if (inviteeIds.length !== playerCount - 1) {
        throw new Error(
          `Select ${playerCount - 1} player${playerCount - 1 === 1 ? '' : 's'}`
        );
      }
      if (
        inviteeIds.some(
          (id) => !mongoose.isValidObjectId(id) || id === userId
        )
      ) {
        throw new Error('Invalid recipient');
      }

      const related = await getRelatedUserIds(userId);
      if (inviteeIds.some((id) => !related.has(id))) {
        throw new Error('You can only invite contacts');
      }

      const [host, inviteeDocs] = await Promise.all([
        User.findById(userId).select(PUBLIC_USER_FIELDS).lean(),
        User.find({ _id: { $in: inviteeIds } })
          .select('name fcmTokens')
          .lean(),
      ]);
      if (!host) throw new Error('User not found');

      const inviteeById = new Map(
        inviteeDocs.map((doc) => [doc._id.toString(), doc])
      );
      if (inviteeIds.some((id) => !inviteeById.has(id))) {
        throw new Error('One or more players were not found');
      }

      const unavailable = inviteeIds.filter((id) => {
        const doc = inviteeById.get(id);
        const hasPush =
          Array.isArray(doc.fcmTokens) && doc.fcmTokens.length > 0;
        return !onlineSockets.has(id) && !hasPush;
      });
      if (unavailable.length > 0) {
        throw new Error('One or more players are offline');
      }

      if (ludoUserGames.has(userId)) {
        throw new Error('You are already in a Ludo game');
      }
      if (inviteeIds.some((id) => ludoUserGames.has(id))) {
        throw new Error('One or more players are already in a game');
      }

      const gameId = randomUUID();
      const now = Date.now();
      const expiresAt = now + LUDO_INVITE_TIMEOUT_MS;
      const game = {
        gameId,
        hostId: userId,
        targetPlayerCount: playerCount,
        players: [
          {
            userId,
            name: host.name || 'Player',
            color: null,
            tokens: null,
            left: false,
          },
        ],
        invites: [],
        status: 'lobby',
        chat: [],
        winners: [],
        lobbyDeadline: null,
        lobbyTimeout: null,
        decisionTimeout: null,
        turnTimeout: null,
        autoMoveTimeout: null,
        createdAt: now,
      };

      ludoGames.set(gameId, game);
      ludoUserGames.set(userId, gameId);
      socket.join(`ludo:${gameId}`);

      for (const inviteeId of inviteeIds) {
        const invitee = inviteeById.get(inviteeId);
        const invite = {
          inviteId: randomUUID(),
          gameId,
          hostId: userId,
          hostName: host.name || 'Player',
          inviteeId,
          inviteeName: invitee.name || 'Player',
          playerCount,
          status: 'pending',
          createdAt: now,
          expiresAt,
        };

        ludoInvites.set(invite.inviteId, invite);
        game.invites.push(invite.inviteId);

        io.to(`user:${inviteeId}`).emit(
          'ludo_invited',
          serializeLudoInvite(invite)
        );
        sendPushToUser(inviteeId, {
          data: {
            type: 'ludo_invite',
            inviteId: invite.inviteId,
            gameId,
            hostId: userId,
            hostName: host.name || 'Player',
            playerCount,
            expiresAt,
          },
          highPriority: true,
          ttl: LUDO_INVITE_TIMEOUT_MS,
          collapseKey: `airmail-ludo-${invite.inviteId}`,
        }).catch(() => {});
      }

      ludoArmLobbyTimer(game);
      ludoEmitLobby(game);
      reply({
        ok: true,
        gameId,
        lobby: serializeLudoLobby(game),
        expiresAt: game.lobbyDeadline,
      });
    } catch (err) {
      reply({ ok: false, error: err.message });
    }
  });

  socket.on('ludo_accept', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    try {
      const invite = ludoInvites.get(body.inviteId);
      if (!invite || invite.inviteeId !== userId) {
        throw new Error('Invitation not found');
      }
      if (invite.status !== 'pending') {
        throw new Error('Invitation is no longer valid');
      }

      const game = ludoGames.get(invite.gameId);
      if (!game || game.status !== 'lobby') {
        throw new Error('Lobby is no longer available');
      }
      if (ludoUserGames.has(userId)) {
        throw new Error('You are already in a Ludo game');
      }
      if (game.players.some((player) => player.userId === userId)) {
        throw new Error('You already joined this game');
      }
      if (game.players.length >= game.targetPlayerCount) {
        throw new Error('Lobby is full');
      }

      invite.status = 'accepted';
      game.players.push({
        userId,
        name: invite.inviteeName || 'Player',
        color: null,
        tokens: null,
        left: false,
      });
      ludoUserGames.set(userId, game.gameId);
      io.in(`user:${userId}`).socketsJoin(`ludo:${game.gameId}`);
      io.to(`user:${game.hostId}`).emit(
        'ludo_invite_updated',
        serializeLudoInvite(invite)
      );

      ludoCheckLobby(game);
      reply({ ok: true, gameId: game.gameId, lobby: serializeLudoLobby(game) });
    } catch (err) {
      reply({ ok: false, error: err.message });
    }
  });

  socket.on('ludo_decline', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    try {
      const invite = ludoInvites.get(body.inviteId);
      if (!invite || invite.inviteeId !== userId) {
        throw new Error('Invitation not found');
      }
      if (invite.status !== 'pending') {
        throw new Error('Invitation is no longer valid');
      }

      const game = ludoGames.get(invite.gameId);
      if (!game || game.status !== 'lobby') {
        throw new Error('Lobby is no longer available');
      }

      invite.status = 'declined';
      io.to(`user:${game.hostId}`).emit(
        'ludo_invite_updated',
        serializeLudoInvite(invite)
      );
      ludoCheckLobby(game);
      reply({ ok: true });
    } catch (err) {
      reply({ ok: false, error: err.message });
    }
  });

  socket.on('ludo_wait', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    try {
      const game = ludoGames.get(body.gameId);
      if (!game || game.hostId !== userId) {
        throw new Error('Lobby not found');
      }
      if (game.status !== 'lobby') {
        throw new Error('Game already started');
      }

      const refreshed = ludoRefreshPendingInvites(game);
      if (!refreshed) {
        throw new Error('No pending invitations');
      }

      ludoArmLobbyTimer(game);
      ludoEmitLobby(game);
      reply({ ok: true, deadline: game.lobbyDeadline });
    } catch (err) {
      reply({ ok: false, error: err.message });
    }
  });

  socket.on('ludo_cancel', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    try {
      const game = ludoGames.get(body.gameId);
      if (!game || game.hostId !== userId) {
        throw new Error('Lobby not found');
      }
      if (game.status !== 'lobby') {
        throw new Error('Game already started');
      }

      ludoCancelLobby(game, 'Host cancelled the game');
      reply({ ok: true });
    } catch (err) {
      reply({ ok: false, error: err.message });
    }
  });

  socket.on('ludo_roll', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    try {
      const game = ludoGames.get(body.gameId);
      if (!game || game.status !== 'playing') {
        throw new Error('Game is not running');
      }
      const player = game.players[game.state.turnIndex];
      if (!player || player.userId !== userId) {
        throw new Error('It is not your turn');
      }
      if (game.state.phase !== 'roll') {
        throw new Error('You have already rolled');
      }

      const dice = ludoRollForTurn(game);
      reply({ ok: true, dice });
    } catch (err) {
      reply({ ok: false, error: err.message });
    }
  });

  socket.on('ludo_move', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    try {
      const game = ludoGames.get(body.gameId);
      if (!game || game.status !== 'playing') {
        throw new Error('Game is not running');
      }
      const player = game.players[game.state.turnIndex];
      if (!player || player.userId !== userId) {
        throw new Error('It is not your turn');
      }
      if (game.state.phase !== 'move') {
        throw new Error('Roll the dice first');
      }

      const tokenIndex = Number(
        body.tokenId !== undefined ? body.tokenId : body.tokenIndex
      );
      if (!Number.isInteger(tokenIndex) || tokenIndex < 0 || tokenIndex >= LUDO_TOKEN_COUNT) {
        throw new Error('Invalid token');
      }
      if (!ludoMovableTokenIndexes(game).includes(tokenIndex)) {
        throw new Error('That token cannot move');
      }

      ludoApplyMove(game, tokenIndex);
      reply({ ok: true });
    } catch (err) {
      reply({ ok: false, error: err.message });
    }
  });

  socket.on('ludo_chat', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    try {
      const game = ludoGames.get(body.gameId);
      if (!game || !['lobby', 'playing'].includes(game.status)) {
        throw new Error('Game is not available');
      }

      const player = game.players.find(
        (entry) => entry.userId === userId && !entry.left
      );
      if (!player) throw new Error('You are not in this game');

      const text = typeof body.message === 'string' ? body.message.trim() : '';
      if (text.length < 1 || text.length > 500) {
        throw new Error('Message must be between 1 and 500 characters');
      }

      const entry = {
        id: randomUUID(),
        userId,
        name: player.name,
        message: text,
        createdAt: new Date().toISOString(),
      };
      game.chat.push(entry);
      if (game.chat.length > 100) {
        game.chat.splice(0, game.chat.length - 100);
      }

      io.to(`ludo:${game.gameId}`).emit('ludo_chat', {
        gameId: game.gameId,
        ...entry,
      });
      reply({ ok: true });
    } catch (err) {
      reply({ ok: false, error: err.message });
    }
  });

  socket.on('ludo_leave', (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const reply = (data) => {
      if (typeof ack === 'function') ack(data);
    };

    try {
      const gameId = body.gameId || ludoUserGames.get(userId);
      const game = gameId ? ludoGames.get(gameId) : null;
      if (!game) throw new Error('Game not found');

      const player = game.players.find((entry) => entry.userId === userId);
      if (!player) throw new Error('You are not in this game');

      if (game.status === 'lobby') {
        if (game.hostId === userId) {
          ludoCancelLobby(game, 'Host left the game');
          reply({ ok: true });
          return;
        }

        game.players = game.players.filter(
          (entry) => entry.userId !== userId
        );
        const invite = game.invites
          .map((inviteId) => ludoInvites.get(inviteId))
          .find((entry) => entry && entry.inviteeId === userId);
        if (invite && invite.status === 'accepted') {
          invite.status = 'declined';
          io.to(`user:${game.hostId}`).emit(
            'ludo_invite_updated',
            serializeLudoInvite(invite)
          );
        }

        if (ludoUserGames.get(userId) === game.gameId) {
          ludoUserGames.delete(userId);
        }
        io.in(`user:${userId}`).socketsLeave(`ludo:${game.gameId}`);
        ludoCheckLobby(game);
        reply({ ok: true });
        return;
      }

      if (game.status === 'playing') {
        if (player.left) {
          reply({ ok: true });
          return;
        }

        player.left = true;
        if (ludoUserGames.get(userId) === game.gameId) {
          ludoUserGames.delete(userId);
        }
        io.in(`user:${userId}`).socketsLeave(`ludo:${game.gameId}`);

        const systemEntry = {
          id: randomUUID(),
          userId: null,
          name: 'Game',
          message: `${player.name} left the game`,
          system: true,
          createdAt: new Date().toISOString(),
        };
        game.chat.push(systemEntry);
        if (game.chat.length > 100) {
          game.chat.splice(0, game.chat.length - 100);
        }

        io.to(`ludo:${game.gameId}`).emit('ludo_chat', {
          gameId: game.gameId,
          ...systemEntry,
        });

        const activePlayers = game.players.filter((entry) => !entry.left);
        if (activePlayers.length <= 1) {
          ludoFinishGame(
            game,
            activePlayers[0] || null,
            'Opponents left the game'
          );
        } else if (game.players[game.state.turnIndex] === player) {
          ludoAdvanceTurn(game);
        } else {
          ludoEmitState(game);
        }

        reply({ ok: true });
        return;
      }

      if (game.status === 'finished') {
        io.in(`user:${userId}`).socketsLeave(`ludo:${game.gameId}`);
      }

      reply({ ok: true });
    } catch (err) {
      reply({ ok: false, error: err.message });
    }
  });

  socket.on('send_message', async (payload, ack) => {
    const body = payload && typeof payload === 'object' ? payload : {};
    const receiverId = body.receiverId;
    const text = typeof body.message === 'string' ? body.message.trim() : '';

    try {
      if (!mongoose.isValidObjectId(receiverId) || receiverId === socket.userId.toString()) {
        throw new Error('Invalid recipient');
      }
      if (text.length < 1 || text.length > 5000) {
        throw new Error('Message must be between 1 and 5000 characters');
      }

      const receiver = await User.exists({ _id: receiverId });
      if (!receiver) throw new Error('Recipient not found');

      const newMessage = await Message.create({
        sender: socket.userId,
        receiver: receiverId,
        message: text,
        readAt: null,
      });

      await ensureContact(socket.userId, receiverId).catch((err) =>
        console.error('Auto contact error:', err.message)
      );

      const senderUser = await User.findById(socket.userId).select(PUBLIC_USER_FIELDS).lean();
      const data = serializeMessage(newMessage, senderUser);
      broadcastMessage(data);
      sendPushToUser(receiverId, {
        notification: {
          title: senderUser && senderUser.name ? senderUser.name : 'New message',
          body: text,
        },
        data: {
          type: 'message',
          messageId: newMessage._id.toString(),
          senderId: socket.userId.toString(),
          senderName: senderUser ? senderUser.name : '',
          senderEmail: senderUser ? senderUser.email : '',
          receiverId: receiverId.toString(),
          message: text,
          createdAt: newMessage.createdAt.toISOString(),
        },
        channelId: 'airmail_messages_v2',
        highPriority: true,
      }).catch(() => {});

      if (typeof ack === 'function') ack({ ok: true, message: data });
    } catch (err) {
      if (typeof ack === 'function') ack({ ok: false, error: err.message });
    }
  });

  (async () => {
    try {
      const pendingMessages = await Message.find({
        receiver: userId,
        readAt: null,
      })
        .sort({ createdAt: 1 })
        .limit(100)
        .populate('sender', PUBLIC_USER_FIELDS)
        .lean();

      for (const msg of pendingMessages) {
        socket.emit('new_message', serializeMessage(msg));
      }
    } catch (err) {
      console.error('Pending messages delivery error:', err.message);
    }

    try {
      const callId = userCalls.get(userId);
      const call = callId ? activeCalls.get(callId) : null;
      if (call && call.receiverId === userId && !call.acceptedAt) {
        const caller = await User.findById(call.callerId)
          .select(PUBLIC_USER_FIELDS)
          .lean();
        if (caller) {
          socket.emit('call_incoming', {
            callId: call.callId,
            callType: call.callType,
            caller: {
              id: call.callerId,
              name: caller.name,
              email: caller.email,
            },
          });
        }
      }
    } catch (err) {
      console.error('Pending call delivery error:', err.message);
    }

    try {
      const invitations = ludoPendingInvitesFor(userId).map(serializeLudoInvite);
      if (invitations.length > 0) {
        socket.emit('ludo_pending_invites', { invitations });
      }
    } catch (err) {
      console.error('Pending ludo invites delivery error:', err.message);
    }

    try {
      const gameId = ludoUserGames.get(userId);
      const game = gameId ? ludoGames.get(gameId) : null;
      if (game && game.status === 'lobby') {
        socket.join(`ludo:${game.gameId}`);
        ludoEmitLobby(game);
      } else if (game && game.status === 'playing') {
        socket.join(`ludo:${game.gameId}`);
        ludoEmitState(game);
      }
    } catch (err) {
      console.error('Pending ludo game delivery error:', err.message);
    }

    try {
      const related = await getRelatedUserIds(userId);
      const online = [...related].filter((id) => onlineSockets.has(id));
      socket.emit('presence_state', { online });
    } catch (err) {
      console.error('Presence state error:', err.message);
      socket.emit('presence_state', { online: [] });
    }

    if (firstConnection && onlineSockets.has(userId)) {
      try {
        await broadcastPresence(userId, true);
      } catch (err) {
        console.error('Presence broadcast error:', err.message);
      }
    }
  })();
});

function broadcastMessage(payload) {
  io.to(`user:${payload.receiver}`).to(`user:${payload.sender}`).emit('new_message', payload);
}

function startServer() {
  initFirebaseMessaging();
  server.listen(PORT, () => {
    console.log(`Server running on port ${PORT}`);
  });
}
