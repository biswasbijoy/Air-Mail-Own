import 'dart:async';

import 'package:airmail/DesignUI/drawer_components.dart';
import 'package:airmail/Page/chat_page.dart';
import 'package:airmail/Screens/call_page.dart';
import 'package:airmail/Screens/calls_screen.dart';
import 'package:airmail/Screens/game_screen.dart';
import 'package:airmail/Screens/login_screen.dart';
import 'package:airmail/Screens/select_contact_page.dart';
import 'package:airmail/services/background_service.dart';
import 'package:airmail/services/call_service.dart';
import 'package:airmail/services/ludo_online_service.dart';
import 'package:airmail/services/push_notification_service.dart';
import 'package:airmail/services/realtime_service.dart';
import 'package:airmail/services/session.dart';
import 'package:airmail/theme/app_colors.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.session});

  final Session session;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final GlobalKey<ChatPageState> _chatPageKey = GlobalKey<ChatPageState>();
  final GlobalKey<CallScreenState> _callScreenKey = GlobalKey<CallScreenState>();
  late final List<Widget> _pages;
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    RealtimeService.instance.connect(widget.session);
    CallService.instance.currentUserId = widget.session.userId;
    CallService.instance.attach();
    unawaited(BackgroundService.start());
    unawaited(PushNotificationService.instance.registerForSession(widget.session));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_maybeShowBatteryPrompt());
    });
    _pages = [
      ChatPage(key: _chatPageKey, session: widget.session),
      SelectContact(session: widget.session),
      CallScreen(key: _callScreenKey, session: widget.session),
      const GameScreen(),
    ];
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      RealtimeService.instance.reconnectIfNeeded();
      _chatPageKey.currentState?.refresh();
      _callScreenKey.currentState?.refresh();
    }
  }

  Future<void> _maybeShowBatteryPrompt() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;

    const promptKey = 'airmail.battery_prompt_shown';
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(promptKey) == true) return;

    final ignoring =
        await BackgroundService.isIgnoringBatteryOptimizations();
    if (ignoring) {
      await prefs.setBool(promptKey, true);
      return;
    }
    if (!mounted) return;

    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Keep AirMail connected'),
        content: const Text(
          'Infinix, Tecno, and itel devices can freeze background apps. '
          'Allow AirMail to run without battery restrictions and enable '
          'auto-start/Hiber exceptions so calls and messages arrive.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop('later'),
            child: const Text('Later'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop('oem'),
            child: const Text('Hiber settings'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop('battery'),
            child: const Text('Allow background'),
          ),
        ],
      ),
    );

    await prefs.setBool(promptKey, true);
    if (!mounted) return;

    if (action == 'battery') {
      await BackgroundService.requestIgnoreBatteryOptimizations();
    } else if (action == 'oem') {
      await BackgroundService.openOemBatterySettings();
    }
  }

  Future<void> _logout() async {
    unawaited(BackgroundService.stop());
    CallService.instance.detach();
    RealtimeService.instance.disconnect();
    LudoOnlineService.instance.reset();
    await PushNotificationService.instance.unregisterForSession(widget.session);
    await SessionStore.clear();
    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (route) => false,
    );
  }

  Future<void> _openContactPicker() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SelectContact(session: widget.session, embedded: false),
      ),
    );
    _chatPageKey.currentState?.refresh();
    _callScreenKey.currentState?.refresh();
  }

  Future<void> _openCallPicker() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SelectContact(
          session: widget.session,
          embedded: false,
          forCall: true,
        ),
      ),
    );
    _callScreenKey.currentState?.refresh();
  }

  void _onDestinationSelected(int index) {
    final previous = _selectedIndex;
    setState(() => _selectedIndex = index);
    if (index == 0 && previous != 0) {
      _chatPageKey.currentState?.refresh();
    } else if (index == 2 && previous != 2) {
      _callScreenKey.currentState?.refresh();
    }
  }

  String get _title {
    switch (_selectedIndex) {
      case 1:
        return 'Contacts';
      case 2:
        return 'Calls';
      case 3:
        return 'Games';
      default:
        return 'Inbox';
    }
  }

  Widget _buildActiveCallBanner(BuildContext context) {
    return ListenableBuilder(
      listenable: CallService.instance,
      builder: (context, _) {
        final call = CallService.instance;
        if (call.state == CallState.idle) {
          return const SizedBox.shrink();
        }

        final peerName = call.peer?.name ?? 'AirMail Call';
        final isIncoming = call.state == CallState.incoming;

        String subtitle;
        if (call.state == CallState.active) {
          final start = call.connectedAt;
          final duration = start != null
              ? DateTime.now().difference(start)
              : Duration.zero;
          final m = duration.inMinutes.toString().padLeft(2, '0');
          final s = (duration.inSeconds % 60).toString().padLeft(2, '0');
          subtitle = 'Connected • $m:$s (Tap to expand)';
        } else if (call.state == CallState.connecting) {
          subtitle = 'Connecting... (Tap to expand)';
        } else if (call.state == CallState.outgoing) {
          subtitle = 'Calling... (Tap to expand)';
        } else {
          subtitle = 'Incoming call (Tap to answer)';
        }

        return Container(
          margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF0F172A), Color(0xFF1E293B)],
            ),
            borderRadius: BorderRadius.circular(16),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF10B981).withValues(alpha: 0.3),
                blurRadius: 10,
                offset: const Offset(0, 3),
              ),
            ],
            border: Border.all(
              color: const Color(0xFF10B981).withValues(alpha: 0.5),
              width: 1.2,
            ),
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const CallPage()),
                );
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: const BoxDecoration(
                        color: Color(0xFF10B981),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.phone_in_talk_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            peerName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Colors.white.withValues(alpha: 0.8),
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (isIncoming) ...[
                      IconButton(
                        tooltip: 'Decline',
                        icon: const Icon(Icons.call_end_rounded, color: Color(0xFFEF4444)),
                        onPressed: () => call.declineCall(),
                      ),
                      IconButton(
                        tooltip: 'Accept',
                        icon: const Icon(Icons.call_rounded, color: Color(0xFF10B981)),
                        onPressed: () => call.acceptCall(),
                      ),
                    ] else ...[
                      Container(
                        width: 36,
                        height: 36,
                        decoration: const BoxDecoration(
                          color: Color(0xFFEF4444),
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          tooltip: 'End call',
                          icon: const Icon(Icons.call_end_rounded, color: Colors.white, size: 20),
                          onPressed: () => call.endCall(),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        BackgroundService.moveToBackground();
      },
      child: Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                boxShadow: [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.25),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.asset(
                  'assets/images/airmail_logo.png',
                  width: 28,
                  height: 28,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              _selectedIndex == 0 ? 'AirMail' : _title,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 20,
                letterSpacing: -0.3,
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          Expanded(child: _pages[_selectedIndex]),
          _buildActiveCallBanner(context),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(
              color: scheme.outlineVariant.withValues(alpha: 0.4),
              width: 1,
            ),
          ),
        ),
        child: NavigationBar(
          backgroundColor: scheme.surface,
          indicatorColor: scheme.primary.withValues(alpha: 0.16),
          height: 66,
          selectedIndex: _selectedIndex,
          onDestinationSelected: _onDestinationSelected,
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.chat_bubble_outline_rounded),
              selectedIcon: Icon(Icons.chat_bubble_rounded),
              label: 'Inbox',
            ),
            NavigationDestination(
              icon: Icon(Icons.people_outline_rounded),
              selectedIcon: Icon(Icons.people_rounded),
              label: 'Contacts',
            ),
            NavigationDestination(
              icon: Icon(Icons.call_outlined),
              selectedIcon: Icon(Icons.call_rounded),
              label: 'Calls',
            ),
            NavigationDestination(
              icon: Icon(Icons.sports_esports_outlined),
              selectedIcon: Icon(Icons.sports_esports_rounded),
              label: 'Games',
            ),
          ],
        ),
      ),
      floatingActionButton: _selectedIndex == 0
          ? Container(
              decoration: BoxDecoration(
                gradient: AppColors.primaryGradient,
                borderRadius: BorderRadius.circular(18),
                boxShadow: [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.38),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: FloatingActionButton(
                backgroundColor: Colors.transparent,
                elevation: 0,
                focusElevation: 0,
                hoverElevation: 0,
                highlightElevation: 0,
                tooltip: 'New chat',
                onPressed: _openContactPicker,
                child: const Icon(Icons.edit_rounded, color: Colors.white),
              ),
            )
          : (_selectedIndex == 2
              ? Container(
                  decoration: BoxDecoration(
                    gradient: AppColors.primaryGradient,
                    borderRadius: BorderRadius.circular(18),
                    boxShadow: [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.38),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: FloatingActionButton(
                    backgroundColor: Colors.transparent,
                    elevation: 0,
                    focusElevation: 0,
                    hoverElevation: 0,
                    highlightElevation: 0,
                    tooltip: 'New call',
                    onPressed: _openCallPicker,
                    child: const Icon(Icons.add_call, color: Colors.white),
                  ),
                )
              : null),
      drawer: DrawerComponent(
        session: widget.session,
        onLogout: _logout,
      ),
    ));
  }
}
