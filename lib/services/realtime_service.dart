import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../Model/call_event.dart';
import '../Model/call_record_model.dart';
import '../Model/chat_model.dart';
import '../Model/message_model.dart';
import 'api_service.dart';
import 'notification_sound_service.dart';
import 'profile_store.dart';
import 'push_notification_service.dart';
import 'session.dart';

class RealtimeService {
  RealtimeService._();

  static final RealtimeService instance = RealtimeService._();

  final ValueNotifier<Set<String>> onlineUsers =
      ValueNotifier<Set<String>>(<String>{});
  final ValueNotifier<Set<String>> typingUsers =
      ValueNotifier<Set<String>>(<String>{});
  final ValueNotifier<bool> connected = ValueNotifier<bool>(false);
  final StreamController<MessageModel> _messages =
      StreamController<MessageModel>.broadcast();
  final StreamController<CallEvent> _callEvents =
      StreamController<CallEvent>.broadcast();
  final StreamController<CallRecordModel> _callHistory =
      StreamController<CallRecordModel>.broadcast();
  final StreamController<Map<String, dynamic>> _ludoEvents =
      StreamController<Map<String, dynamic>>.broadcast();
  final Map<String, Timer> _typingTimers = <String, Timer>{};

  static const List<String> _ludoEventNames = <String>[
    'ludo_invited',
    'ludo_pending_invites',
    'ludo_invite_updated',
    'ludo_invite_cancelled',
    'ludo_lobby',
    'ludo_lobby_cancelled',
    'ludo_no_accepts',
    'ludo_game_start',
    'ludo_state',
    'ludo_chat',
    'ludo_game_over',
  ];

  io.Socket? _socket;
  String? _token;
  String? currentUserId;
  bool _hasPresence = false;
  Timer? _reconnectTimer;

  Stream<MessageModel> get messages => _messages.stream;

  Stream<CallEvent> get callEvents => _callEvents.stream;

  Stream<CallRecordModel> get callHistory => _callHistory.stream;

  Stream<Map<String, dynamic>> get ludoEvents => _ludoEvents.stream;

  void notifyCallHistory(CallRecordModel record) {
    _callHistory.add(record);
  }

  bool get hasPresence => _hasPresence;

  bool get isConnected => _socket?.connected == true;

  bool isOnline(String? userId) {
    return userId != null && onlineUsers.value.contains(userId);
  }

  bool effectiveOnline(String? userId, {bool fallback = false}) {
    if (_hasPresence) return isOnline(userId);
    return fallback;
  }

  bool isTyping(String? userId) {
    return userId != null && typingUsers.value.contains(userId);
  }

  void sendTyping(String receiverId, bool typing) {
    _emit('typing', {'receiverId': receiverId, 'typing': typing});
  }

  Future<Map<String, dynamic>> inviteCall(String receiverId) {
    return _emitWithAck('call_invite', {
      'receiverId': receiverId,
      'callType': 'audio',
    });
  }

  Future<Map<String, dynamic>> acceptCall(String callId) {
    return _emitWithAck('call_accept', {'callId': callId});
  }

  Future<Map<String, dynamic>> rejectCall(String callId) {
    return _emitWithAck('call_reject', {'callId': callId});
  }

  void endCall(String callId) {
    _emit('call_end', {'callId': callId});
  }

  void sendCallSignal(String callId, Map<String, dynamic> data) {
    _emit('webrtc_signal', {'callId': callId, 'data': data});
  }

  Future<Map<String, dynamic>> inviteLudo({
    required int playerCount,
    required List<String> inviteeIds,
  }) {
    return _emitWithAck('ludo_invite', {
      'playerCount': playerCount,
      'inviteeIds': inviteeIds,
    });
  }

  Future<Map<String, dynamic>> acceptLudoInvite(String inviteId) {
    return _emitWithAck('ludo_accept', {'inviteId': inviteId});
  }

  Future<Map<String, dynamic>> declineLudoInvite(String inviteId) {
    return _emitWithAck('ludo_decline', {'inviteId': inviteId});
  }

  Future<Map<String, dynamic>> waitLudoLobby(String gameId) {
    return _emitWithAck('ludo_wait', {'gameId': gameId});
  }

  Future<Map<String, dynamic>> cancelLudoLobby(String gameId) {
    return _emitWithAck('ludo_cancel', {'gameId': gameId});
  }

  Future<Map<String, dynamic>> rollLudoDice(String gameId) {
    return _emitWithAck('ludo_roll', {'gameId': gameId});
  }

  Future<Map<String, dynamic>> moveLudoToken(String gameId, int tokenId) {
    return _emitWithAck('ludo_move', {'gameId': gameId, 'tokenId': tokenId});
  }

  Future<Map<String, dynamic>> sendLudoChat(String gameId, String message) {
    return _emitWithAck('ludo_chat', {'gameId': gameId, 'message': message});
  }

  Future<Map<String, dynamic>> leaveLudoGame(String gameId) {
    return _emitWithAck('ludo_leave', {'gameId': gameId});
  }

  void broadcastProfileUpdate(String userId, String? avatar) {
    _emit('profile_update', {'userId': userId, 'avatar': avatar});
  }

  void syncProfileWithPeer(String receiverId, String avatar) {
    _emit('peer_profile_sync', {'receiverId': receiverId, 'avatar': avatar});
  }

  void _emit(String event, Map<String, dynamic> data) {
    final socket = _socket;
    if (socket == null || !socket.connected) return;
    socket.emit(event, data);
  }

  Future<Map<String, dynamic>> _emitWithAck(
    String event,
    Map<String, dynamic> data,
  ) {
    final socket = _socket;
    if (socket == null || !socket.connected) {
      return Future<Map<String, dynamic>>.value({
        'ok': false,
        'error': 'You are not connected.',
      });
    }

    final completer = Completer<Map<String, dynamic>>();

    try {
      socket.emitWithAck(
        event,
        data,
        ack: (dynamic response) {
          if (completer.isCompleted) return;
          if (response is Map) {
            completer.complete(Map<String, dynamic>.from(response));
          } else {
            completer.complete({
              'ok': false,
              'error': 'Unexpected server response.',
            });
          }
        },
      );
    } catch (_) {
      return Future<Map<String, dynamic>>.value({
        'ok': false,
        'error': 'Could not reach the server.',
      });
    }

    return completer.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () => {
        'ok': false,
        'error': 'The server did not respond in time.',
      },
    );
  }

  void _clearTyping() {
    for (final timer in _typingTimers.values) {
      timer.cancel();
    }
    _typingTimers.clear();
    typingUsers.value = <String>{};
  }

  void _stopTypingFor(String userId) {
    _typingTimers.remove(userId)?.cancel();
    if (!typingUsers.value.contains(userId)) return;
    typingUsers.value = Set<String>.from(typingUsers.value)..remove(userId);
  }

  void _handleCallSocketEvent(String event, dynamic data) {
    if (data is! Map) return;
    final callEvent = CallEvent.fromSocketEvent(
      event,
      Map<String, dynamic>.from(data),
    );
    if (callEvent != null) {
      _callEvents.add(callEvent);
    }
  }

  void updateOnlineStatuses(Iterable<ChatModel> users) {
    final next = Set<String>.from(onlineUsers.value);
    var changed = false;

    for (final user in users) {
      final id = user.id;
      if (id == null || id.isEmpty) continue;

      if (user.status == 'online') {
        changed = next.add(id) || changed;
      } else {
        changed = next.remove(id) || changed;
      }
    }

    _hasPresence = true;
    if (changed) {
      onlineUsers.value = next;
    }
  }

  void connect(Session session) {
    if (_token == session.token && _socket != null) {
      if (!_socket!.connected) {
        _socket!.connect();
      }
      return;
    }

    disconnect();
    _token = session.token;
    currentUserId = session.userId;

    final socket = io.io(
      ApiService.baseUrl,
      io.OptionBuilder()
          .setTransports(['websocket', 'polling'])
          .enableAutoConnect()
          .enableReconnection()
          .setReconnectionAttempts(999999)
          .setReconnectionDelay(1000)
          .setReconnectionDelayMax(4000)
          .setAuth({'token': session.token})
          .build(),
    );

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_token != null && _socket != null && !_socket!.connected) {
        _socket!.connect();
      }
    });

    socket.on('presence_state', (data) {
      if (data is! Map) return;
      final online = data['online'];
      if (online is! List) return;

      _hasPresence = true;
      onlineUsers.value = online.map((id) => id.toString()).toSet();
    });

    socket.on('presence', (data) {
      if (data is! Map) return;
      final userId = data['userId']?.toString();
      if (userId == null || userId.isEmpty) return;

      final next = Set<String>.from(onlineUsers.value);
      if (data['online'] == true) {
        next.add(userId);
      } else {
        next.remove(userId);
        _stopTypingFor(userId);
      }

      _hasPresence = true;
      onlineUsers.value = next;
    });

    socket.onConnect((_) {
      connected.value = true;
    });

    socket.on('typing', (data) {
      if (data is! Map) return;
      final userId = data['userId']?.toString();
      if (userId == null || userId.isEmpty) return;

      final typing = data['typing'] == true;
      _typingTimers.remove(userId)?.cancel();

      final next = Set<String>.from(typingUsers.value);
      if (typing) {
        next.add(userId);
        _typingTimers[userId] = Timer(const Duration(seconds: 4), () {
          _typingTimers.remove(userId);
          if (!typingUsers.value.contains(userId)) return;
          typingUsers.value = Set<String>.from(typingUsers.value)
            ..remove(userId);
        });
      } else {
        next.remove(userId);
      }
      typingUsers.value = next;
    });

    socket.on('call_incoming', (data) {
      _handleCallSocketEvent('call_incoming', data);
    });

    socket.on('call_accepted', (data) {
      _handleCallSocketEvent('call_accepted', data);
    });

    socket.on('call_ended', (data) {
      _handleCallSocketEvent('call_ended', data);
    });

    socket.on('webrtc_signal', (data) {
      _handleCallSocketEvent('webrtc_signal', data);
    });

    socket.on('profile_updated', (data) {
      if (data is! Map) return;
      final userId = data['userId']?.toString();
      final avatar = data['avatar']?.toString();
      if (userId != null && userId.isNotEmpty) {
        ProfileStore.instance.setAvatar(userId, avatar);
      }
    });

    socket.on('call_history_item', (data) {
      if (data is! Map) return;
      try {
        final record =
            CallRecordModel.fromJson(Map<String, dynamic>.from(data));
        _callHistory.add(record);
      } catch (_) {}
    });

    for (final eventName in _ludoEventNames) {
      socket.on(eventName, (data) {
        if (data is! Map) return;
        _ludoEvents.add({
          'event': eventName,
          'data': Map<String, dynamic>.from(data),
        });
      });
    }

    socket.on('new_message', (data) {
      if (data is! Map) return;
      final message = MessageModel.fromJson(Map<String, dynamic>.from(data));
      _stopTypingFor(message.senderId);
      _messages.add(message);

      if (currentUserId != null && message.senderId != currentUserId) {
        final isForeground =
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
        if (!PushNotificationService.instance.isReady || isForeground) {
          final chimeKey =
              message.id.isEmpty ? null : 'chime:${message.id}';
          if (chimeKey == null ||
              NotificationSoundService.instance.claimNotification(chimeKey)) {
            unawaited(NotificationSoundService.instance.playMessageChime());
          }
          final senderTitle = (message.senderName != null &&
                  message.senderName!.trim().isNotEmpty)
              ? message.senderName!.trim()
              : 'New message';
          unawaited(NotificationSoundService.instance.showMessageNotification(
            senderName: senderTitle,
            message: message.message,
            senderId: message.senderId,
            messageId: message.id.isEmpty ? null : message.id,
          ));
        }
      }
    });

    socket.onDisconnect((_) {
      connected.value = false;
      _clearTyping();
    });

    socket.onConnectError((_) {
      connected.value = false;
    });
    socket.onError((_) {});

    _socket = socket;
    socket.connect();
  }

  void reconnectIfNeeded() {
    final socket = _socket;
    if (socket != null && !socket.connected) {
      socket.connect();
    }
  }

  void disconnect() {
    connected.value = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _socket?.dispose();
    _socket = null;
    _token = null;
    currentUserId = null;
    _hasPresence = false;
    onlineUsers.value = <String>{};
    _clearTyping();
  }
}
