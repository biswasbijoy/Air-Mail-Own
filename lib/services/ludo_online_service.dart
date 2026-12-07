import 'dart:async';

import 'package:flutter/foundation.dart';

import '../Games/Ludo/ludo_online_models.dart';
import 'api_service.dart';
import 'realtime_service.dart';
import 'session.dart';

class LudoOnlineService {
  LudoOnlineService._() {
    RealtimeService.instance.ludoEvents.listen(_handleEvent);
  }

  static final LudoOnlineService instance = LudoOnlineService._();

  final ValueNotifier<List<LudoInvitation>> invitations =
      ValueNotifier<List<LudoInvitation>>(<LudoInvitation>[]);
  final ValueNotifier<LudoLobby?> lobby = ValueNotifier<LudoLobby?>(null);
  final ValueNotifier<LudoGameState?> game =
      ValueNotifier<LudoGameState?>(null);
  final ValueNotifier<LudoGameOver?> gameOver =
      ValueNotifier<LudoGameOver?>(null);
  final ValueNotifier<bool> hostDecisionPending = ValueNotifier<bool>(false);

  VoidCallback? onGameStarted;
  VoidCallback? onOpenGame;
  VoidCallback? onOpenInvitations;
  void Function(LudoInvitation invitation)? onInvitationReceived;

  bool gameScreenOpen = false;

  String? get currentUserId => RealtimeService.instance.currentUserId;

  List<LudoInvitation> get activeInvitations {
    final now = DateTime.now();
    return invitations.value
        .where((invite) => invite.status == 'pending' && invite.expiresAt.isAfter(now))
        .toList();
  }

  void _handleEvent(Map<String, dynamic> envelope) {
    final event = envelope['event']?.toString();
    final rawData = envelope['data'];
    if (event == null || rawData is! Map) return;

    final data = Map<String, dynamic>.from(rawData);

    switch (event) {
      case 'ludo_invited':
        final invite = LudoInvitation.fromJson(data);
        _upsertInvitation(invite);
        onInvitationReceived?.call(invite);
        break;
      case 'ludo_pending_invites':
        final raw = data['invitations'];
        final list = raw is List
            ? raw
                .whereType<Map>()
                .map((item) =>
                    LudoInvitation.fromJson(Map<String, dynamic>.from(item)))
                .toList()
            : <LudoInvitation>[];
        invitations.value = list;
        break;
      case 'ludo_invite_cancelled':
        _removeInvitation(data['inviteId']?.toString() ?? '');
        break;
      case 'ludo_invite_updated':
        final invite = LudoInvitation.fromJson(data);
        if (invite.inviteeId == currentUserId && invite.status != 'pending') {
          _removeInvitation(invite.inviteId);
        }
        break;
      case 'ludo_lobby':
        lobby.value = LudoLobby.fromJson(data);
        hostDecisionPending.value = false;
        _removeInvitationsForGame(data['gameId']?.toString() ?? '');
        break;
      case 'ludo_lobby_cancelled':
        lobby.value = null;
        hostDecisionPending.value = false;
        break;
      case 'ludo_no_accepts':
        lobby.value = LudoLobby.fromJson(data);
        hostDecisionPending.value = true;
        break;
      case 'ludo_game_start':
        final state = LudoGameState.fromJson(data);
        _applyState(state, startedEvent: true);
        break;
      case 'ludo_state':
        final state = LudoGameState.fromJson(data);
        _applyState(state);
        break;
      case 'ludo_chat':
        _appendChat(data);
        break;
      case 'ludo_game_over':
        final over = LudoGameOver.fromJson(data);
        if (over.state != null) {
          game.value = over.state;
        }
        gameOver.value = over;
        break;
    }
  }

  void _applyState(LudoGameState state, {bool startedEvent = false}) {
    final previous = game.value;
    game.value = state;

    if (!state.isPlaying) return;

    final isNewGame = previous == null ||
        previous.gameId != state.gameId ||
        !previous.isPlaying;

    lobby.value = null;
    hostDecisionPending.value = false;
    _removeInvitationsForGame(state.gameId);

    if (isNewGame) {
      gameOver.value = null;
    }

    if (startedEvent || isNewGame) {
      onGameStarted?.call();
    }
  }

  void _appendChat(Map<String, dynamic> data) {
    final state = game.value;
    if (state == null) return;
    if (data['gameId']?.toString() != state.gameId) return;

    final message = LudoChatMessage.fromJson(data);
    if (message.id.isEmpty && message.message.isEmpty) return;

    game.value = state.copyWith(chat: [...state.chat, message]);
  }

  void _upsertInvitation(LudoInvitation invite) {
    final list = List<LudoInvitation>.from(invitations.value);
    final index = list.indexWhere((item) => item.inviteId == invite.inviteId);
    if (index >= 0) {
      list[index] = invite;
    } else {
      list.add(invite);
    }
    invitations.value = list;
  }

  void _removeInvitation(String inviteId) {
    if (inviteId.isEmpty) return;
    final list = invitations.value
        .where((invite) => invite.inviteId != inviteId)
        .toList();
    if (list.length != invitations.value.length) {
      invitations.value = list;
    }
  }

  void _removeInvitationsForGame(String gameId) {
    if (gameId.isEmpty) return;
    final list =
        invitations.value.where((invite) => invite.gameId != gameId).toList();
    if (list.length != invitations.value.length) {
      invitations.value = list;
    }
  }

  Future<Map<String, dynamic>> _guard(
    Future<Map<String, dynamic>> request,
  ) async {
    try {
      return await request.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      return {
        'ok': false,
        'error': 'Connection timed out. Please try again.',
      };
    }
  }

  Future<Map<String, dynamic>> invite({
    required int playerCount,
    required List<String> inviteeIds,
  }) async {
    final result = await _guard(
      RealtimeService.instance.inviteLudo(
        playerCount: playerCount,
        inviteeIds: inviteeIds,
      ),
    );

    if (result['ok'] == true) {
      final rawLobby = result['lobby'];
      if (rawLobby is Map) {
        lobby.value = LudoLobby.fromJson(Map<String, dynamic>.from(rawLobby));
      }
      hostDecisionPending.value = false;
    }

    return result;
  }

  Future<Map<String, dynamic>> accept(String inviteId) async {
    final result = await _guard(
      RealtimeService.instance.acceptLudoInvite(inviteId),
    );

    if (result['ok'] == true) {
      _removeInvitation(inviteId);
      final rawLobby = result['lobby'];
      if (rawLobby is Map && game.value == null) {
        final parsed = LudoLobby.fromJson(Map<String, dynamic>.from(rawLobby));
        if (parsed.status == 'lobby') {
          lobby.value = parsed;
        }
      }
    }

    return result;
  }

  Future<Map<String, dynamic>> decline(String inviteId) async {
    final result = await _guard(
      RealtimeService.instance.declineLudoInvite(inviteId),
    );

    if (result['ok'] == true) {
      _removeInvitation(inviteId);
    }

    return result;
  }

  Future<Map<String, dynamic>> waitLobby(String gameId) async {
    final result = await _guard(
      RealtimeService.instance.waitLudoLobby(gameId),
    );
    if (result['ok'] == true) {
      hostDecisionPending.value = false;
    }
    return result;
  }

  Future<Map<String, dynamic>> cancelLobby(String gameId) async {
    final result = await _guard(
      RealtimeService.instance.cancelLudoLobby(gameId),
    );
    if (result['ok'] == true) {
      if (lobby.value?.gameId == gameId) lobby.value = null;
      hostDecisionPending.value = false;
    }
    return result;
  }

  Future<Map<String, dynamic>> roll(String gameId) {
    return _guard(RealtimeService.instance.rollLudoDice(gameId));
  }

  Future<Map<String, dynamic>> move(String gameId, int tokenId) {
    return _guard(RealtimeService.instance.moveLudoToken(gameId, tokenId));
  }

  Future<Map<String, dynamic>> sendChat(String gameId, String message) {
    return _guard(RealtimeService.instance.sendLudoChat(gameId, message));
  }

  Future<Map<String, dynamic>> leave(String gameId) async {
    final result = await _guard(
      RealtimeService.instance.leaveLudoGame(gameId),
    );
    final finished = game.value?.gameId == gameId && game.value!.isFinished;
    if (result['ok'] == true || finished) {
      if (lobby.value?.gameId == gameId) lobby.value = null;
      if (game.value?.gameId == gameId) game.value = null;
      gameOver.value = null;
      hostDecisionPending.value = false;
    }
    return result;
  }

  Future<void> refreshInvitations() async {
    final session = await SessionStore.load();
    if (session == null) return;

    try {
      final items = await ApiService(token: session.token).fetchLudoInvitations();
      final byId = <String, LudoInvitation>{};
      for (final item in items) {
        final invite = LudoInvitation.fromJson(item);
        byId[invite.inviteId] = invite;
      }
      for (final existing in invitations.value) {
        byId.putIfAbsent(existing.inviteId, () => existing);
      }
      invitations.value = byId.values.toList();
    } catch (_) {}
  }

  void reset() {
    invitations.value = <LudoInvitation>[];
    lobby.value = null;
    game.value = null;
    gameOver.value = null;
    hostDecisionPending.value = false;
  }
}
