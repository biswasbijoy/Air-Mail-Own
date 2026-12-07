import 'dart:async';
import 'package:flutter/material.dart';

import 'Games/Ludo/ludo_invitations_screen.dart';
import 'Games/Ludo/ludo_online_game_screen.dart';
import 'Games/Ludo/ludo_online_models.dart';
import 'Model/chat_model.dart';
import 'Screens/call_page.dart';
import 'Screens/home_screen.dart';
import 'Screens/indivisual_page.dart';
import 'Screens/login_screen.dart';
import 'services/background_service.dart';
import 'services/call_service.dart';
import 'services/ludo_online_service.dart';
import 'services/notification_sound_service.dart';
import 'services/push_notification_service.dart';
import 'services/realtime_service.dart';
import 'services/session.dart';
import 'services/settings_service.dart';
import 'theme/app_theme.dart';
import 'theme/theme_controller.dart';

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();
bool _callPageOpen = false;
bool _ludoInvitationsOpen = false;

void _openLudoGame() {
  final service = LudoOnlineService.instance;
  if (service.gameScreenOpen) return;

  final navState = rootNavigatorKey.currentState;
  if (navState == null) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _openLudoGame());
    return;
  }

  service.gameScreenOpen = true;
  navState
      .push(
    MaterialPageRoute<void>(builder: (_) => const LudoOnlineGameScreen()),
  )
      .whenComplete(() {
    service.gameScreenOpen = false;
  });
}

void _openLudoInvitations() {
  BackgroundService.bringToForeground();
  if (_ludoInvitationsOpen) return;

  final navState = rootNavigatorKey.currentState;
  if (navState == null) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _openLudoInvitations());
    return;
  }

  _ludoInvitationsOpen = true;
  unawaited(LudoOnlineService.instance.refreshInvitations());
  navState
      .push(
    MaterialPageRoute<void>(builder: (_) => const LudoInvitationsScreen()),
  )
      .whenComplete(() {
    _ludoInvitationsOpen = false;
  });
}

void _showLudoInviteNotification(LudoInvitation invitation) {
  unawaited(
    NotificationSoundService.instance.showLudoInviteNotification(
      hostName:
          invitation.hostName.isEmpty ? 'A player' : invitation.hostName,
      inviteId: invitation.inviteId,
      gameId: invitation.gameId,
      hostId: invitation.hostId,
      playerCount: invitation.playerCount,
      expiresAt: invitation.expiresAt.millisecondsSinceEpoch,
    ),
  );
}

void _ensureCallPageOpen() {
  if (_callPageOpen) return;
  final navState = rootNavigatorKey.currentState;
  if (navState != null) {
    _callPageOpen = true;
    navState
        .push(
      MaterialPageRoute<void>(builder: (_) => const CallPage()),
    )
        .whenComplete(() {
      _callPageOpen = false;
      final nextState = CallService.instance.state;
      if (nextState == CallState.incoming || nextState == CallState.outgoing) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _ensureCallPageOpen();
        });
      }
    });
  } else {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ensureCallPageOpen();
    });
  }
}

Future<void> _openChatFromNotification(String senderId) async {
  BackgroundService.bringToForeground();
  final session = await SessionStore.load();
  if (session == null) return;

  void openChat() {
    rootNavigatorKey.currentState?.push(
      MaterialPageRoute<void>(
        builder: (_) => IndivisualPage(
          chatModel: ChatModel(id: senderId, name: 'Chat'),
          session: session,
        ),
      ),
    );
  }

  if (rootNavigatorKey.currentState == null) {
    WidgetsBinding.instance.addPostFrameCallback((_) => openChat());
  } else {
    openChat();
  }
}

void _handlePushCall(Map<String, dynamic> data) {
  CallService.instance.handlePushIncoming(data);
}

Future<void> _waitForRealtimeConnection() async {
  if (RealtimeService.instance.isConnected) return;

  final completer = Completer<void>();
  void listener() {
    if (RealtimeService.instance.connected.value && !completer.isCompleted) {
      completer.complete();
    }
  }

  RealtimeService.instance.connected.addListener(listener);
  try {
    await completer.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () {},
    );
  } finally {
    RealtimeService.instance.connected.removeListener(listener);
  }
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  PushNotificationService.registerBackgroundHandler();
  await ThemeController.instance.loadThemeMode();
  await SettingsService.instance.loadSettings();
  try {
    await NotificationSoundService.instance.init();
  } catch (e) {
    debugPrint('NotificationSoundService init failed: $e');
  }

  final ludoService = LudoOnlineService.instance;
  ludoService.onGameStarted = _openLudoGame;
  ludoService.onOpenGame = _openLudoGame;
  ludoService.onOpenInvitations = _openLudoInvitations;
  ludoService.onInvitationReceived = _showLudoInviteNotification;
  NotificationSoundService.instance.onOpenLudoInvitations = _openLudoInvitations;
  PushNotificationService.instance.onOpenLudoInvitations = _openLudoInvitations;

  // Pre-connect session on startup so background service & socket are immediately active
  final savedSession = await SessionStore.load();
  if (savedSession != null) {
    RealtimeService.instance.connect(savedSession);
    CallService.instance.currentUserId = savedSession.userId;
    CallService.instance.attach();
    unawaited(BackgroundService.start());
    unawaited(ludoService.refreshInvitations());
  }

  NotificationSoundService.instance.onReturnToCall = () {
    if (CallService.instance.state != CallState.idle) {
      BackgroundService.bringToForeground();
      _ensureCallPageOpen();
    }
  };

  NotificationSoundService.instance.onAnswerCall = () async {
    await _waitForRealtimeConnection();
    CallService.instance.acceptCall();
  };

  NotificationSoundService.instance.onDeclineCall = () async {
    await _waitForRealtimeConnection();
    CallService.instance.declineCall();
  };

  NotificationSoundService.instance.onOpenChat = _openChatFromNotification;
  NotificationSoundService.instance.onPushCall = _handlePushCall;

  PushNotificationService.instance.onOpenChat = _openChatFromNotification;
  PushNotificationService.instance.onIncomingCall = _handlePushCall;

  CallService.instance.addListener(() {
    final state = CallService.instance.state;
    if (state == CallState.incoming || state == CallState.outgoing) {
      BackgroundService.bringToForeground();
      _ensureCallPageOpen();
    }
  });

  NotificationSoundService.instance.processPendingLaunchPayload();
  unawaited(PushNotificationService.instance.initialize());

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ThemeController.instance,
      builder: (context, _) {
        return MaterialApp(
          navigatorKey: rootNavigatorKey,
          debugShowCheckedModeBanner: false,
          title: 'AirMail',
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: ThemeController.instance.themeMode,
          home: const SessionGate(),
        );
      },
    );
  }
}

class SessionGate extends StatefulWidget {
  const SessionGate({super.key});

  @override
  State<SessionGate> createState() => _SessionGateState();
}

class _SessionGateState extends State<SessionGate> {
  late final Future<Session?> _sessionFuture;

  @override
  void initState() {
    super.initState();
    _sessionFuture = SessionStore.load();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Session?>(
      future: _sessionFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final session = snapshot.data;
        if (session == null) {
          return const LoginScreen();
        }
        return HomeScreen(session: session);
      },
    );
  }
}
