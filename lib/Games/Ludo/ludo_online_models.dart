import 'ludo_models.dart';

LudoPlayerColor? ludoColorFromName(dynamic value) {
  switch (value?.toString()) {
    case 'red':
      return LudoPlayerColor.red;
    case 'green':
      return LudoPlayerColor.green;
    case 'yellow':
      return LudoPlayerColor.yellow;
    case 'blue':
      return LudoPlayerColor.blue;
    default:
      return null;
  }
}

DateTime? _parseTime(dynamic value) {
  if (value == null) return null;
  if (value is num) {
    return DateTime.fromMillisecondsSinceEpoch(value.toInt());
  }
  if (value is String) {
    final millis = int.tryParse(value);
    if (millis != null) {
      return DateTime.fromMillisecondsSinceEpoch(millis);
    }
    return DateTime.tryParse(value);
  }
  return null;
}

Map<String, dynamic> _asMap(dynamic value) {
  if (value is Map) return Map<String, dynamic>.from(value);
  return <String, dynamic>{};
}

List<dynamic> _asList(dynamic value) {
  if (value is List) return value;
  return const <dynamic>[];
}

String _asString(dynamic value) => value?.toString() ?? '';

int _asInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

bool _asBool(dynamic value) => value == true;

class LudoInvitation {
  final String inviteId;
  final String gameId;
  final String hostId;
  final String hostName;
  final String inviteeId;
  final int playerCount;
  final String status;
  final DateTime? createdAt;
  final DateTime expiresAt;

  const LudoInvitation({
    required this.inviteId,
    required this.gameId,
    required this.hostId,
    required this.hostName,
    required this.inviteeId,
    required this.playerCount,
    required this.status,
    required this.createdAt,
    required this.expiresAt,
  });

  bool get isExpired => expiresAt.isBefore(DateTime.now());

  int get secondsLeft {
    final seconds = expiresAt.difference(DateTime.now()).inSeconds;
    return seconds < 0 ? 0 : seconds;
  }

  factory LudoInvitation.fromJson(Map<String, dynamic> json) {
    return LudoInvitation(
      inviteId: _asString(json['inviteId']),
      gameId: _asString(json['gameId']),
      hostId: _asString(json['hostId']),
      hostName: _asString(json['hostName']),
      inviteeId: _asString(json['inviteeId']),
      playerCount: _asInt(json['playerCount']),
      status: _asString(json['status']).isEmpty
          ? 'pending'
          : _asString(json['status']),
      createdAt: _parseTime(json['createdAt']),
      expiresAt:
          _parseTime(json['expiresAt']) ?? DateTime.now().add(const Duration(seconds: 30)),
    );
  }
}

class LudoLobbyPlayer {
  final String userId;
  final String name;
  final LudoPlayerColor? color;
  final bool connected;

  const LudoLobbyPlayer({
    required this.userId,
    required this.name,
    required this.color,
    required this.connected,
  });

  factory LudoLobbyPlayer.fromJson(Map<String, dynamic> json) {
    return LudoLobbyPlayer(
      userId: _asString(json['userId']),
      name: _asString(json['name']),
      color: ludoColorFromName(json['color']),
      connected: _asBool(json['connected']),
    );
  }
}

class LudoLobbyInvite {
  final String inviteId;
  final String inviteeId;
  final String inviteeName;
  final String status;
  final DateTime? expiresAt;

  const LudoLobbyInvite({
    required this.inviteId,
    required this.inviteeId,
    required this.inviteeName,
    required this.status,
    required this.expiresAt,
  });

  bool get isPending => status == 'pending';
  bool get isAccepted => status == 'accepted';
  bool get isDeclined => status == 'declined';

  factory LudoLobbyInvite.fromJson(Map<String, dynamic> json) {
    return LudoLobbyInvite(
      inviteId: _asString(json['inviteId']),
      inviteeId: _asString(json['inviteeId']),
      inviteeName: _asString(json['inviteeName']),
      status: _asString(json['status']),
      expiresAt: _parseTime(json['expiresAt']),
    );
  }
}

class LudoLobby {
  final String gameId;
  final String hostId;
  final String status;
  final int targetPlayerCount;
  final DateTime? deadline;
  final List<LudoLobbyPlayer> players;
  final List<LudoLobbyInvite> invites;

  const LudoLobby({
    required this.gameId,
    required this.hostId,
    required this.status,
    required this.targetPlayerCount,
    required this.deadline,
    required this.players,
    required this.invites,
  });

  int get secondsLeft {
    final value = deadline;
    if (value == null) return 0;
    final seconds = value.difference(DateTime.now()).inSeconds;
    return seconds < 0 ? 0 : seconds;
  }

  factory LudoLobby.fromJson(Map<String, dynamic> json) {
    return LudoLobby(
      gameId: _asString(json['gameId']),
      hostId: _asString(json['hostId']),
      status: _asString(json['status']),
      targetPlayerCount: _asInt(json['targetPlayerCount']),
      deadline: _parseTime(json['deadline']),
      players: _asList(json['players'])
          .whereType<Map>()
          .map((item) => LudoLobbyPlayer.fromJson(_asMap(item)))
          .toList(),
      invites: _asList(json['invites'])
          .whereType<Map>()
          .map((item) => LudoLobbyInvite.fromJson(_asMap(item)))
          .toList(),
    );
  }
}

class LudoPlayerState {
  final String userId;
  final String name;
  final LudoPlayerColor? color;
  final bool connected;
  final bool left;
  final List<int> tokens;

  const LudoPlayerState({
    required this.userId,
    required this.name,
    required this.color,
    required this.connected,
    required this.left,
    required this.tokens,
  });

  int get homeCount => tokens.where((step) => step >= 56).length;

  factory LudoPlayerState.fromJson(Map<String, dynamic> json) {
    return LudoPlayerState(
      userId: _asString(json['userId']),
      name: _asString(json['name']),
      color: ludoColorFromName(json['color']),
      connected: _asBool(json['connected']),
      left: _asBool(json['left']),
      tokens: _asList(json['tokens']).map(_asInt).toList(),
    );
  }
}

class LudoChatMessage {
  final String id;
  final String? userId;
  final String name;
  final String message;
  final DateTime? createdAt;
  final bool system;

  const LudoChatMessage({
    required this.id,
    required this.userId,
    required this.name,
    required this.message,
    required this.createdAt,
    required this.system,
  });

  factory LudoChatMessage.fromJson(Map<String, dynamic> json) {
    final rawUserId = json['userId']?.toString();
    return LudoChatMessage(
      id: _asString(json['id']),
      userId: rawUserId == null || rawUserId.isEmpty ? null : rawUserId,
      name: _asString(json['name']),
      message: _asString(json['message']),
      createdAt: _parseTime(json['createdAt']),
      system: _asBool(json['system']),
    );
  }
}

class LudoGameState {
  final String gameId;
  final String status;
  final int playerCount;
  final List<LudoPlayerState> players;
  final int turnIndex;
  final String turnUserId;
  final LudoPlayerColor? turnColor;
  final int? diceValue;
  final String phase;
  final List<int> movableTokens;
  final List<String> winners;
  final List<LudoChatMessage> chat;
  final DateTime? turnDeadline;
  final int seq;

  const LudoGameState({
    required this.gameId,
    required this.status,
    required this.playerCount,
    required this.players,
    required this.turnIndex,
    required this.turnUserId,
    required this.turnColor,
    required this.diceValue,
    required this.phase,
    required this.movableTokens,
    required this.winners,
    required this.chat,
    required this.turnDeadline,
    required this.seq,
  });

  bool get isPlaying => status == 'playing';
  bool get isFinished => status == 'finished';

  LudoGameState copyWith({List<LudoChatMessage>? chat}) {
    return LudoGameState(
      gameId: gameId,
      status: status,
      playerCount: playerCount,
      players: players,
      turnIndex: turnIndex,
      turnUserId: turnUserId,
      turnColor: turnColor,
      diceValue: diceValue,
      phase: phase,
      movableTokens: movableTokens,
      winners: winners,
      chat: chat ?? this.chat,
      turnDeadline: turnDeadline,
      seq: seq,
    );
  }

  LudoPlayerState? get currentPlayer {
    if (turnIndex < 0 || turnIndex >= players.length) return null;
    return players[turnIndex];
  }

  bool isMyTurn(String? userId) =>
      userId != null && userId.isNotEmpty && turnUserId == userId;

  int get turnSecondsLeft {
    final value = turnDeadline;
    if (value == null) return 0;
    final seconds = value.difference(DateTime.now()).inSeconds;
    return seconds < 0 ? 0 : seconds;
  }

  LudoPlayerState? playerById(String? userId) {
    if (userId == null) return null;
    for (final player in players) {
      if (player.userId == userId) return player;
    }
    return null;
  }

  factory LudoGameState.fromJson(Map<String, dynamic> json) {
    return LudoGameState(
      gameId: _asString(json['gameId']),
      status: _asString(json['status']),
      playerCount: _asInt(json['playerCount']),
      players: _asList(json['players'])
          .whereType<Map>()
          .map((item) => LudoPlayerState.fromJson(_asMap(item)))
          .toList(),
      turnIndex: _asInt(json['turnIndex']),
      turnUserId: _asString(json['turnUserId']),
      turnColor: ludoColorFromName(json['turnColor']),
      diceValue: json['diceValue'] == null ? null : _asInt(json['diceValue']),
      phase: _asString(json['phase']),
      movableTokens: _asList(json['movableTokens']).map(_asInt).toList(),
      winners: _asList(json['winners']).map((id) => id.toString()).toList(),
      chat: _asList(json['chat'])
          .whereType<Map>()
          .map((item) => LudoChatMessage.fromJson(_asMap(item)))
          .toList(),
      turnDeadline: _parseTime(json['turnDeadline']),
      seq: _asInt(json['seq']),
    );
  }
}

class LudoWinner {
  final String userId;
  final String name;
  final LudoPlayerColor? color;

  const LudoWinner({
    required this.userId,
    required this.name,
    required this.color,
  });

  factory LudoWinner.fromJson(Map<String, dynamic> json) {
    return LudoWinner(
      userId: _asString(json['userId']),
      name: _asString(json['name']),
      color: ludoColorFromName(json['color']),
    );
  }
}

class LudoGameOver {
  final String gameId;
  final String reason;
  final LudoWinner? winner;
  final LudoGameState? state;

  const LudoGameOver({
    required this.gameId,
    required this.reason,
    required this.winner,
    required this.state,
  });

  factory LudoGameOver.fromJson(Map<String, dynamic> json) {
    final winnerJson = json['winner'];
    final stateJson = json['state'];
    return LudoGameOver(
      gameId: _asString(json['gameId']),
      reason: _asString(json['reason']),
      winner: winnerJson is Map
          ? LudoWinner.fromJson(Map<String, dynamic>.from(winnerJson))
          : null,
      state: stateJson is Map
          ? LudoGameState.fromJson(Map<String, dynamic>.from(stateJson))
          : null,
    );
  }
}
