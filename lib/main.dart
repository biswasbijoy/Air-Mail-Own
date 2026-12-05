import 'dart:async';
import 'package:flutter/material.dart';

import 'Model/chat_model.dart';
import 'Screens/call_page.dart';
import 'Screens/home_screen.dart';
import 'Screens/indivisual_page.dart';
import 'Screens/login_screen.dart';
import 'services/background_service.dart';
import 'services/call_service.dart';
import 'services/notification_sound_service.dart';
import 'services/push_notification_service.dart';
import 'services/realtime_service.dart';
import 'services/session.dart';
import 'services/settings_service.dart';
import 'theme/app_theme.dart';
import 'theme/theme_controller.dart';

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();
bool _callPageOpen = false;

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

  // Pre-connect session on startup so background service & socket are immediately active
  final savedSession = await SessionStore.load();
  if (savedSession != null) {
    RealtimeService.instance.connect(savedSession);
    CallService.instance.currentUserId = savedSession.userId;
    CallService.instance.attach();
    unawaited(BackgroundService.start());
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
