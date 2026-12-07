import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/ludo_online_service.dart';
import 'ludo_board.dart';
import 'ludo_dice.dart';
import 'ludo_models.dart';
import 'ludo_online_models.dart';

class LudoOnlineGameScreen extends StatefulWidget {
  const LudoOnlineGameScreen({super.key});

  @override
  State<LudoOnlineGameScreen> createState() => _LudoOnlineGameScreenState();
}

class _LudoOnlineGameScreenState extends State<LudoOnlineGameScreen> {
  final TextEditingController _chatController = TextEditingController();

  Timer? _ticker;
  bool _actionPending = false;
  bool _rollingDice = false;
  bool _leaving = false;
  String? _gameOverDialogGameId;

  LudoOnlineService get _service => LudoOnlineService.instance;

  String? get _currentUserId => _service.currentUserId;

  @override
  void initState() {
    super.initState();
    _service.gameOver.addListener(_handleGameOver);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _service.gameOver.removeListener(_handleGameOver);
    _ticker?.cancel();
    _chatController.dispose();
    super.dispose();
  }

  void _handleGameOver() {
    final over = _service.gameOver.value;
    final game = _service.game.value;
    if (over == null || game == null || over.gameId != game.gameId) return;
    if (_gameOverDialogGameId == over.gameId) return;

    _gameOverDialogGameId = over.gameId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showGameOverDialog(over);
    });
  }

  Future<void> _showGameOverDialog(LudoGameOver over) async {
    final winner = over.winner;
    final color = winner?.color?.color ?? Theme.of(context).colorScheme.primary;

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(Icons.emoji_events_rounded, color: color, size: 30),
            const SizedBox(width: 10),
            const Expanded(child: Text('Game over')),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              winner == null
                  ? 'The match has ended.'
                  : '${winner.name} wins the match!',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            if (over.reason.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                over.reason,
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(dialogContext).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('View board'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              _leaveAndPop();
            },
            child: const Text('Back to games'),
          ),
        ],
      ),
    );
  }

  Future<void> _roll(String gameId) async {
    if (_actionPending) return;
    setState(() {
      _actionPending = true;
      _rollingDice = true;
    });

    final result = await _service.roll(gameId);

    if (!mounted) return;
    setState(() {
      _actionPending = false;
      _rollingDice = false;
    });

    if (result['ok'] != true) {
      _showError(result['error']?.toString() ?? 'Could not roll the dice');
    }
  }

  Future<void> _move(String gameId, LudoToken token) async {
    if (_actionPending) return;
    setState(() => _actionPending = true);

    final result = await _service.move(gameId, token.id);

    if (!mounted) return;
    setState(() => _actionPending = false);

    if (result['ok'] != true) {
      _showError(result['error']?.toString() ?? 'Could not move that token');
    }
  }

  Future<void> _leaveAndPop() async {
    if (_leaving) return;
    _leaving = true;

    final game = _service.game.value;
    if (game != null) {
      await _service.leave(game.gameId);
    }

    if (!mounted) return;
    Navigator.of(context).pop();
  }

  Future<void> _confirmLeave() async {
    if (_leaving) return;

    final game = _service.game.value;
    if (game == null || !game.isPlaying) {
      await _leaveAndPop();
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Leave game?'),
        content: const Text(
          'Your tokens will be removed from the board and the match will continue for the other players.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Stay'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Leave'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      await _leaveAndPop();
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  void _openChat(String gameId) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _LudoChatSheet(
        gameId: gameId,
        currentUserId: _currentUserId,
        controller: _chatController,
        onSend: (message) => _service.sendChat(gameId, message),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _confirmLeave();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Ludo Online'),
          actions: [
            ValueListenableBuilder<LudoGameState?>(
              valueListenable: _service.game,
              builder: (context, game, _) {
                if (game == null) return const SizedBox.shrink();
                return IconButton(
                  tooltip: 'Game chat',
                  icon: const Icon(Icons.chat_bubble_outline_rounded),
                  onPressed: () => _openChat(game.gameId),
                );
              },
            ),
          ],
        ),
        body: ValueListenableBuilder<LudoGameState?>(
          valueListenable: _service.game,
          builder: (context, game, _) {
            if (game == null) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.sports_esports_outlined,
                      size: 56,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 12),
                    const Text('This game has ended'),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Back to games'),
                    ),
                  ],
                ),
              );
            }

            return _buildGame(context, game);
          },
        ),
      ),
    );
  }

  Widget _buildGame(BuildContext context, LudoGameState game) {
    final scheme = Theme.of(context).colorScheme;
    final me = game.playerById(_currentUserId);
    final isMyTurn = game.isPlaying &&
        me != null &&
        !me.left &&
        game.isMyTurn(_currentUserId);
    final current = game.currentPlayer;
    final activeColor = game.turnColor ?? LudoPlayerColor.red;
    final tokens = _buildTokens(game);
    final movableTokens = <LudoToken>{};

    if (isMyTurn && me.color != null && game.phase == 'move') {
      for (final token in tokens) {
        if (token.color == me.color &&
            game.movableTokens.contains(token.id)) {
          movableTokens.add(token);
        }
      }
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Column(
          children: [
            _buildTurnCard(
              context,
              game,
              activeColor,
              current,
              isMyTurn,
              me,
            ),
            const SizedBox(height: 16),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: LudoBoard(
                tokens: tokens,
                movableTokens: movableTokens,
                movingToken: null,
                onTokenTap: (token) {
                  if (movableTokens.contains(token)) {
                    _move(game.gameId, token);
                  }
                },
              ),
            ),
            const SizedBox(height: 16),
            _buildScoreSummary(context, game),
            if (game.isFinished) ...[
              const SizedBox(height: 12),
              Card(
                elevation: 0,
                color: scheme.primary.withValues(alpha: 0.1),
                child: ListTile(
                  leading: Icon(
                    Icons.emoji_events_rounded,
                    color: scheme.primary,
                  ),
                  title: const Text(
                    'Match finished',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    game.winners.isEmpty
                        ? 'Thanks for playing'
                        : '${game.playerById(game.winners.first)?.name ?? 'Player'} reached home first',
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _buildTurnCard(
    BuildContext context,
    LudoGameState game,
    LudoPlayerColor activeColor,
    LudoPlayerState? current,
    bool isMyTurn,
    LudoPlayerState? me,
  ) {
    final status = _statusText(game, isMyTurn, me);
    final canRoll = isMyTurn && game.phase == 'roll' && !_actionPending;

    return Card(
      elevation: 0,
      color: activeColor.containerColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: activeColor.color.withValues(alpha: 0.35),
          width: 1.5,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                color: activeColor.color,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: activeColor.color.withValues(alpha: 0.6),
                    blurRadius: 6,
                    spreadRadius: 1,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    isMyTurn ? 'Your Turn' : '${current?.name ?? activeColor.label}\'s Turn',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      color: activeColor.color,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status,
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.black87.withValues(alpha: 0.8),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            LudoDice(
              value: game.diceValue,
              isRolling: _rollingDice,
              canRoll: canRoll,
              activeColor: activeColor,
              onRoll: () => _roll(game.gameId),
            ),
          ],
        ),
      ),
    );
  }

  String _statusText(
    LudoGameState game,
    bool isMyTurn,
    LudoPlayerState? me,
  ) {
    if (!game.isPlaying) {
      return 'The match has ended.';
    }
    if (me != null && me.left) {
      return 'You left this match.';
    }

    final seconds = game.turnDeadline == null ? null : game.turnSecondsLeft;
    final suffix = seconds == null ? '' : ' • ${seconds}s';

    if (isMyTurn) {
      if (game.phase == 'roll') {
        return 'Roll the dice to play$suffix';
      }
      if (game.movableTokens.isEmpty) {
        return 'No moves available$suffix';
      }
      return 'Tap a glowing token to move$suffix';
    }

    if (game.phase == 'roll') {
      return 'Waiting for their roll$suffix';
    }
    return 'Choosing a token$suffix';
  }

  List<LudoToken> _buildTokens(LudoGameState game) {
    final tokens = <LudoToken>[];
    for (final player in game.players) {
      final color = player.color;
      if (color == null || player.left) continue;
      for (var index = 0; index < player.tokens.length; index++) {
        tokens.add(
          LudoToken(
            id: index,
            color: color,
            step: player.tokens[index],
          ),
        );
      }
    }
    return tokens;
  }

  Widget _buildScoreSummary(BuildContext context, LudoGameState game) {
    final scheme = Theme.of(context).colorScheme;

    return Card(
      elevation: 0,
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.2)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Wrap(
          alignment: WrapAlignment.spaceAround,
          spacing: 14,
          runSpacing: 10,
          children: game.players.map((player) {
            final color = player.color;
            final isCurrent = game.isPlaying &&
                game.turnUserId == player.userId &&
                !player.left;

            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: color?.color ?? scheme.outline,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      player.name,
                      style: TextStyle(
                        fontWeight:
                            isCurrent ? FontWeight.bold : FontWeight.normal,
                        fontSize: 13,
                        color: isCurrent ? color?.color : null,
                      ),
                    ),
                    if (!player.connected && !player.left) ...[
                      const SizedBox(width: 4),
                      Icon(
                        Icons.cloud_off_outlined,
                        size: 13,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  player.left ? 'Left game' : '${player.homeCount} / 4 Home',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: player.left ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
              ],
            );
          }).toList(),
        ),
      ),
    );
  }
}

class _LudoChatSheet extends StatefulWidget {
  final String gameId;
  final String? currentUserId;
  final TextEditingController controller;
  final Future<Map<String, dynamic>> Function(String message) onSend;

  const _LudoChatSheet({
    required this.gameId,
    required this.currentUserId,
    required this.controller,
    required this.onSend,
  });

  @override
  State<_LudoChatSheet> createState() => _LudoChatSheetState();
}

class _LudoChatSheetState extends State<_LudoChatSheet> {
  bool _sending = false;

  Future<void> _send() async {
    final text = widget.controller.text.trim();
    if (text.isEmpty || _sending) return;

    setState(() => _sending = true);
    widget.controller.clear();

    final result = await widget.onSend(text);

    if (!mounted) return;
    setState(() => _sending = false);

    if (result['ok'] != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result['error']?.toString() ?? 'Could not send message'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * 0.6,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Row(
                children: [
                  Icon(Icons.chat_bubble_outline_rounded, color: scheme.primary),
                  const SizedBox(width: 8),
                  const Text(
                    'Game chat',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ValueListenableBuilder<LudoGameState?>(
                valueListenable: LudoOnlineService.instance.game,
                builder: (context, game, _) {
                  final messages = game?.chat ?? const <LudoChatMessage>[];
                  if (messages.isEmpty) {
                    return Center(
                      child: Text(
                        'Say hello to the table!',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    );
                  }

                  final reversed = messages.reversed.toList();
                  return ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.all(12),
                    itemCount: reversed.length,
                    itemBuilder: (context, index) {
                      final message = reversed[index];
                      return _buildMessage(context, message);
                    },
                  );
                },
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: widget.controller,
                      textInputAction: TextInputAction.send,
                      maxLength: 500,
                      maxLines: 3,
                      minLines: 1,
                      decoration: const InputDecoration(
                        hintText: 'Message the table...',
                        counterText: '',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.all(Radius.circular(14)),
                        ),
                      ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.send_rounded),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessage(BuildContext context, LudoChatMessage message) {
    final scheme = Theme.of(context).colorScheme;

    if (message.system) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Center(
          child: Text(
            message.message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              fontStyle: FontStyle.italic,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }

    final mine = widget.currentUserId != null &&
        message.userId == widget.currentUserId;

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        constraints: const BoxConstraints(maxWidth: 280),
        decoration: BoxDecoration(
          color: mine
              ? scheme.primary.withValues(alpha: 0.14)
              : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.only(
            topLeft: const Radius.circular(14),
            topRight: const Radius.circular(14),
            bottomLeft: Radius.circular(mine ? 14 : 4),
            bottomRight: Radius.circular(mine ? 4 : 14),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!mine)
              Text(
                message.name,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: scheme.primary,
                ),
              ),
            if (!mine) const SizedBox(height: 2),
            Text(message.message, style: const TextStyle(fontSize: 14)),
          ],
        ),
      ),
    );
  }
}
