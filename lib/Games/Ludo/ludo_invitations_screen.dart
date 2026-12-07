import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/ludo_online_service.dart';
import 'ludo_online_lobby_screen.dart';
import 'ludo_online_models.dart';

class LudoInvitationsScreen extends StatefulWidget {
  const LudoInvitationsScreen({super.key});

  @override
  State<LudoInvitationsScreen> createState() => _LudoInvitationsScreenState();
}

class _LudoInvitationsScreenState extends State<LudoInvitationsScreen> {
  final Set<String> _busy = <String>{};
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    unawaited(LudoOnlineService.instance.refreshInvitations());
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  Future<void> _accept(LudoInvitation invite) async {
    if (_busy.contains(invite.inviteId)) return;
    setState(() => _busy.add(invite.inviteId));

    final service = LudoOnlineService.instance;
    final result = await service.accept(invite.inviteId);

    if (!mounted) return;
    setState(() => _busy.remove(invite.inviteId));

    if (result['ok'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result['error']?.toString() ?? 'Could not join the game'),
        ),
      );
      return;
    }

    final rawLobby = result['lobby'];
    final started =
        rawLobby is Map && rawLobby['status']?.toString() == 'playing';
    if (!started && service.game.value == null) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const LudoOnlineLobbyScreen(hostMode: false),
        ),
      );
    }
  }

  Future<void> _decline(LudoInvitation invite) async {
    if (_busy.contains(invite.inviteId)) return;
    setState(() => _busy.add(invite.inviteId));

    final result = await LudoOnlineService.instance.decline(invite.inviteId);

    if (!mounted) return;
    setState(() => _busy.remove(invite.inviteId));

    if (result['ok'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result['error']?.toString() ?? 'Could not decline'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Ludo Invitations'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () =>
                unawaited(LudoOnlineService.instance.refreshInvitations()),
          ),
        ],
      ),
      body: ValueListenableBuilder<List<LudoInvitation>>(
        valueListenable: LudoOnlineService.instance.invitations,
        builder: (context, invitations, _) {
          final now = DateTime.now();
          final active = invitations
              .where((invite) =>
                  invite.status == 'pending' && invite.expiresAt.isAfter(now))
              .toList()
            ..sort((a, b) => a.expiresAt.compareTo(b.expiresAt));

          if (active.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.mark_email_read_outlined,
                      size: 64,
                      color: scheme.primary.withValues(alpha: 0.6),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'No pending invitations',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'When a friend invites you to a Ludo match, it will appear here.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: () => unawaited(
                        LudoOnlineService.instance.refreshInvitations(),
                      ),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Refresh'),
                    ),
                  ],
                ),
              ),
            );
          }

          return RefreshIndicator(
            onRefresh: LudoOnlineService.instance.refreshInvitations,
            child: ListView.builder(
              padding: const EdgeInsets.all(16),
              itemCount: active.length,
              itemBuilder: (context, index) {
                final invite = active[index];
                return _InvitationCard(
                  invite: invite,
                  busy: _busy.contains(invite.inviteId),
                  onAccept: () => _accept(invite),
                  onDecline: () => _decline(invite),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

class _InvitationCard extends StatelessWidget {
  final LudoInvitation invite;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  const _InvitationCard({
    required this.invite,
    required this.busy,
    required this.onAccept,
    required this.onDecline,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 12),
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: scheme.primary.withValues(alpha: 0.15),
                  child: Icon(Icons.casino_rounded, color: scheme.primary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        invite.hostName.isEmpty ? 'Ludo invite' : invite.hostName,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${invite.playerCount}-player match',
                        style: TextStyle(
                          fontSize: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${invite.secondsLeft}s',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: scheme.primary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: busy ? null : onDecline,
                    child: const Text('Decline'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
                    onPressed: busy ? null : onAccept,
                    child: busy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Accept'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
