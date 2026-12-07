import 'dart:async';

import 'package:flutter/material.dart';

import '../../Model/chat_model.dart';
import '../../services/api_service.dart';
import '../../services/ludo_online_service.dart';
import '../../services/realtime_service.dart';
import '../../services/session.dart';
import 'ludo_models.dart';
import 'ludo_online_models.dart';

class LudoOnlineLobbyScreen extends StatefulWidget {
  final int targetPlayerCount;
  final bool hostMode;

  const LudoOnlineLobbyScreen({
    super.key,
    this.targetPlayerCount = 4,
    this.hostMode = true,
  });

  @override
  State<LudoOnlineLobbyScreen> createState() => _LudoOnlineLobbyScreenState();
}

class _LudoOnlineLobbyScreenState extends State<LudoOnlineLobbyScreen> {
  final Set<String> _selectedIds = <String>{};
  List<ChatModel> _contacts = <ChatModel>[];
  bool _loadingContacts = true;
  bool _sending = false;
  String? _currentUserId;
  Timer? _ticker;

  int get _requiredInvites => widget.targetPlayerCount - 1;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final session = await SessionStore.load();
    final userId = session?.userId ?? RealtimeService.instance.currentUserId;

    if (mounted) {
      setState(() => _currentUserId = userId);
    }

    if (session == null) {
      if (mounted) setState(() => _loadingContacts = false);
      return;
    }

    if (LudoOnlineService.instance.lobby.value != null ||
        LudoOnlineService.instance.game.value != null ||
        !widget.hostMode) {
      if (mounted) setState(() => _loadingContacts = false);
      return;
    }

    try {
      final contacts = await ApiService(token: session.token).fetchContacts();
      if (!mounted) return;
      setState(() {
        _contacts = contacts
            .where((contact) => (contact.id ?? '').isNotEmpty)
            .toList();
        _loadingContacts = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loadingContacts = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load contacts: $error')),
      );
    }
  }

  void _toggleContact(ChatModel contact) {
    final id = contact.id;
    if (id == null || id.isEmpty) return;

    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
        return;
      }
      if (_selectedIds.length >= _requiredInvites) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Select ${_requiredInvites == 1 ? '1 player' : '$_requiredInvites players'} for this match',
            ),
          ),
        );
        return;
      }
      _selectedIds.add(id);
    });
  }

  Future<void> _sendInvites() async {
    if (_sending || _selectedIds.length != _requiredInvites) return;
    setState(() => _sending = true);

    final result = await LudoOnlineService.instance.invite(
      playerCount: widget.targetPlayerCount,
      inviteeIds: _selectedIds.toList(),
    );

    if (!mounted) return;
    setState(() => _sending = false);

    if (result['ok'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result['error']?.toString() ?? 'Could not send invites'),
        ),
      );
    }
  }

  Future<void> _waitForPlayers(String gameId) async {
    final result = await LudoOnlineService.instance.waitLobby(gameId);
    if (!mounted || result['ok'] == true) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(result['error']?.toString() ?? 'Could not wait')),
    );
  }

  Future<void> _cancelLobby(String gameId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Cancel lobby?'),
        content: const Text('All invited players will be notified.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Keep lobby'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Cancel lobby'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    final result = await LudoOnlineService.instance.cancelLobby(gameId);
    if (!mounted) return;
    if (result['ok'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result['error']?.toString() ?? 'Could not cancel'),
        ),
      );
      return;
    }
    Navigator.of(context).pop();
  }

  Future<void> _leaveLobby(String gameId) async {
    final result = await LudoOnlineService.instance.leave(gameId);
    if (!mounted) return;
    if (result['ok'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result['error']?.toString() ?? 'Could not leave'),
        ),
      );
      return;
    }
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final service = LudoOnlineService.instance;

    return Scaffold(
      appBar: AppBar(title: const Text('Ludo Lobby')),
      body: ValueListenableBuilder<LudoGameState?>(
        valueListenable: service.game,
        builder: (context, game, _) {
          if (game != null && game.isPlaying) {
            return _buildGameInProgress(context, game);
          }

          return ValueListenableBuilder<LudoLobby?>(
            valueListenable: service.lobby,
            builder: (context, lobby, _) {
              if (lobby != null) {
                return _buildLobby(context, lobby);
              }
              if (!widget.hostMode) {
                return _buildGuestIdle(context);
              }
              return _buildSetup(context);
            },
          );
        },
      ),
    );
  }

  Widget _buildGameInProgress(BuildContext context, LudoGameState game) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.sports_esports_rounded, size: 64, color: scheme.primary),
            const SizedBox(height: 16),
            const Text(
              'Your Ludo game is in progress',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              'Return to the board to keep playing.',
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () => LudoOnlineService.instance.onOpenGame?.call(),
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('Return to game'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGuestIdle(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.meeting_room_outlined, size: 64, color: scheme.outline),
            const SizedBox(height: 16),
            const Text(
              'No active lobby',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(
              'This lobby is no longer available.',
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.arrow_back_rounded),
              label: const Text('Back'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSetup(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Expanded(
          child: _loadingContacts
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  children: [
                    Card(
                      elevation: 0,
                      color: scheme.primary.withValues(alpha: 0.08),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            Icon(Icons.group_add_rounded, color: scheme.primary),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${widget.targetPlayerCount}-player online match',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 16,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    'Select $_requiredInvites ${_requiredInvites == 1 ? 'contact' : 'contacts'} to invite',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_contacts.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          children: [
                            Icon(
                              Icons.people_outline,
                              size: 56,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              'No contacts available',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Add contacts in the Chats tab before hosting a Ludo match.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: scheme.onSurfaceVariant),
                            ),
                          ],
                        ),
                      )
                    else
                      ..._contacts.map((contact) {
                        final id = contact.id ?? '';
                        final selected = _selectedIds.contains(id);
                        final online = RealtimeService.instance.effectiveOnline(
                          id,
                          fallback: contact.status == 'online',
                        );
                        return Card(
                          elevation: 0,
                          margin: const EdgeInsets.only(bottom: 8),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                              color: selected
                                  ? scheme.primary
                                  : scheme.outlineVariant
                                      .withValues(alpha: 0.4),
                              width: selected ? 1.6 : 1,
                            ),
                          ),
                          child: CheckboxListTile(
                            value: selected,
                            onChanged: _sending ? null : (_) => _toggleContact(contact),
                            title: Text(
                              (contact.name ?? '').trim().isEmpty
                                  ? (contact.email ?? 'Player')
                                  : contact.name!.trim(),
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Row(
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: online
                                        ? const Color(0xFF2E7D32)
                                        : scheme.outline,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(online ? 'Online' : 'Offline'),
                              ],
                            ),
                            secondary: CircleAvatar(
                              backgroundColor:
                                  scheme.primary.withValues(alpha: 0.12),
                              child: Text(
                                ((contact.name ?? '?').trim().isEmpty
                                        ? '?'
                                        : contact.name!.trim()[0])
                                    .toUpperCase(),
                                style: TextStyle(
                                  color: scheme.primary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            controlAffinity: ListTileControlAffinity.trailing,
                          ),
                        );
                      }),
                  ],
                ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: _sending ||
                        _selectedIds.length != _requiredInvites ||
                        _contacts.isEmpty
                    ? null
                    : _sendInvites,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 15),
                ),
                child: _sending
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(
                        'Send Invites (${_selectedIds.length}/$_requiredInvites)',
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLobby(BuildContext context, LudoLobby lobby) {
    final scheme = Theme.of(context).colorScheme;
    final isHost = lobby.hostId == _currentUserId;
    final pendingInvites =
        lobby.invites.where((invite) => invite.isPending).toList();
    final declinedInvites =
        lobby.invites.where((invite) => invite.isDeclined).toList();
    final hostDecision =
        LudoOnlineService.instance.hostDecisionPending.value ||
            (lobby.deadline == null && pendingInvites.isNotEmpty);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          elevation: 0,
          color: scheme.primary.withValues(alpha: 0.08),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.casino_rounded, color: scheme.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '${lobby.targetPlayerCount}-player lobby',
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Text(
                      '${lobby.players.length}/${lobby.targetPlayerCount}',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: scheme.primary,
                      ),
                    ),
                  ],
                ),
                if (lobby.deadline != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Accepting responses for ${lobby.secondsLeft}s',
                    style: TextStyle(
                      fontSize: 13,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: LinearProgressIndicator(
                      value: (lobby.secondsLeft / 30).clamp(0.0, 1.0),
                      minHeight: 6,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Players',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: scheme.onSurfaceVariant,
            letterSpacing: 0.3,
          ),
        ),
        const SizedBox(height: 6),
        ...lobby.players.map(
          (player) => Card(
            elevation: 0,
            margin: const EdgeInsets.only(bottom: 6),
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: (player.color?.color ?? scheme.primary)
                    .withValues(alpha: 0.18),
                child: Icon(
                  Icons.person_rounded,
                  color: player.color?.color ?? scheme.primary,
                ),
              ),
              title: Row(
                children: [
                  Flexible(child: Text(player.name)),
                  if (player.userId == lobby.hostId) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        'Host',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: scheme.primary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              subtitle: Text(player.connected ? 'Connected' : 'Connecting...'),
              trailing: player.connected
                  ? const Icon(Icons.check_circle, color: Color(0xFF2E7D32))
                  : const Icon(Icons.cloud_off_outlined),
            ),
          ),
        ),
        if (pendingInvites.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Waiting for',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 6),
          ...pendingInvites.map(
            (invite) => ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: Icon(Icons.hourglass_top_rounded, color: scheme.primary),
              title: Text(invite.inviteeName),
              subtitle: Text(
                invite.expiresAt == null
                    ? 'Invited'
                    : 'Invite expires in ${_inviteSeconds(invite)}s',
              ),
            ),
          ),
        ],
        if (declinedInvites.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            'Declined',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: scheme.onSurfaceVariant,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 6),
          ...declinedInvites.map(
            (invite) => ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: Icon(Icons.cancel_outlined, color: scheme.error),
              title: Text(invite.inviteeName),
              subtitle: const Text('Declined the invite'),
            ),
          ),
        ],
        if (hostDecision) ...[
          const SizedBox(height: 16),
          Card(
            elevation: 0,
            color: scheme.errorContainer.withValues(alpha: 0.5),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'No one has accepted yet',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    pendingInvites.isEmpty
                        ? 'No invites are pending anymore. You can cancel the lobby.'
                        : 'Wait a little longer or cancel the lobby.',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                  if (isHost) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => _cancelLobby(lobby.gameId),
                            child: const Text('Cancel'),
                          ),
                        ),
                        if (pendingInvites.isNotEmpty) ...[
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton(
                              onPressed: () => _waitForPlayers(lobby.gameId),
                              child: const Text('Wait 30s'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 18),
        if (isHost)
          OutlinedButton.icon(
            onPressed: () => _cancelLobby(lobby.gameId),
            icon: const Icon(Icons.close_rounded),
            label: const Text('Cancel lobby'),
          )
        else
          Column(
            children: [
              Text(
                'Waiting for the host to start the game...',
                textAlign: TextAlign.center,
                style: TextStyle(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => _leaveLobby(lobby.gameId),
                icon: const Icon(Icons.logout_rounded),
                label: const Text('Leave lobby'),
              ),
            ],
          ),
      ],
    );
  }

  int _inviteSeconds(LudoLobbyInvite invite) {
    final expiresAt = invite.expiresAt;
    if (expiresAt == null) return 0;
    final seconds = expiresAt.difference(DateTime.now()).inSeconds;
    return seconds < 0 ? 0 : seconds;
  }
}
