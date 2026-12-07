import 'dart:async';
import 'dart:ui';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'api_service.dart';
import 'notification_sound_service.dart';
import 'session.dart';
import 'settings_service.dart';

class PushNotificationService {
  PushNotificationService._();

  static final PushNotificationService instance = PushNotificationService._();

  bool _initialized = false;
  bool _ready = false;
  bool _tokenRegistered = false;
  String? _token;

  void Function(String senderId)? onOpenChat;
  void Function(Map<String, dynamic> data)? onIncomingCall;
  VoidCallback? onOpenLudoInvitations;

  bool get isReady => _ready && _tokenRegistered;

  static void registerBackgroundHandler() {
    if (kIsWeb) return;
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  }

  Future<void> initialize() async {
    if (_initialized || kIsWeb) return;
    _initialized = true;
    _tokenRegistered = false;

    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp();
      }

      final messaging = FirebaseMessaging.instance;
      await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
      await messaging.setForegroundNotificationPresentationOptions(
        alert: false,
        badge: false,
        sound: false,
      );

      _ready = true;
      _token = await messaging.getToken();

      messaging.onTokenRefresh.listen(_handleTokenRefresh);
      FirebaseMessaging.onMessage.listen(_handleForegroundMessage);
      FirebaseMessaging.onMessageOpenedApp.listen(_handleMessageOpened);

      final initialMessage = await messaging.getInitialMessage();
      if (initialMessage != null) {
        _handleMessageOpened(initialMessage);
      }

      final session = await SessionStore.load();
      final token = _token;
      if (session != null && token != null && token.isNotEmpty) {
        await _registerToken(session, token);
      }
    } catch (error) {
      _ready = false;
      debugPrint('Firebase messaging init skipped: $error');
    }
  }

  Future<void> registerForSession(Session session) async {
    if (!_ready) return;

    try {
      _token ??= await FirebaseMessaging.instance.getToken();
      final token = _token;
      if (token != null && token.isNotEmpty) {
        await _registerToken(session, token);
      }
    } catch (error) {
      debugPrint('Push token registration skipped: $error');
    }
  }

  Future<void> unregisterForSession(Session session) async {
    _tokenRegistered = false;
    if (!_ready) return;

    try {
      _token ??= await FirebaseMessaging.instance.getToken();
      final token = _token;
      if (token == null || token.isEmpty) return;
      await ApiService(token: session.token).unregisterPushToken(token);
    } catch (error) {
      debugPrint('Push token unregister skipped: $error');
    }
  }

  Future<void> _registerToken(Session session, String token) async {
    try {
      await ApiService(token: session.token).registerPushToken(token);
      _tokenRegistered = true;
    } catch (error) {
      debugPrint('Push token registration failed: $error');
    }
  }

  Future<void> _handleTokenRefresh(String token) async {
    _token = token;
    final session = await SessionStore.load();
    if (session == null) {
      _tokenRegistered = false;
      return;
    }
    await _registerToken(session, token);
  }

  Future<void> _handleForegroundMessage(RemoteMessage message) async {
    final data = Map<String, dynamic>.from(message.data);
    final type = data['type']?.toString();

    if (type == 'call') {
      onIncomingCall?.call(data);
      return;
    }

    if (type == 'call_ended') {
      await NotificationSoundService.instance.cancelCallNotification();
      return;
    }

    if (type == 'ludo_invite') {
      final inviteId = data['inviteId']?.toString() ?? '';
      if (inviteId.isEmpty) return;
      await NotificationSoundService.instance.showLudoInviteNotification(
        hostName: data['hostName']?.toString() ?? 'A player',
        inviteId: inviteId,
        gameId: data['gameId']?.toString() ?? '',
        hostId: data['hostId']?.toString() ?? '',
        playerCount:
            int.tryParse(data['playerCount']?.toString() ?? '') ?? 2,
        expiresAt: int.tryParse(data['expiresAt']?.toString() ?? '') ?? 0,
      );
      return;
    }

    if (type != 'message') return;

    final body =
        data['message']?.toString() ?? message.notification?.body ?? '';
    if (body.isEmpty) return;

    final senderName = data['senderName']?.toString() ??
        message.notification?.title ??
        'New message';
    final senderId = data['senderId']?.toString();
    final messageId = data['messageId']?.toString() ?? message.messageId;

    if (messageId == null ||
        messageId.isEmpty ||
        NotificationSoundService.instance
            .claimNotification('chime:$messageId')) {
      unawaited(NotificationSoundService.instance.playMessageChime());
    }

    await NotificationSoundService.instance.showMessageNotification(
      senderName: senderName,
      message: body,
      senderId: senderId,
      messageId: messageId,
    );
  }

  void _handleMessageOpened(RemoteMessage message) {
    final data = Map<String, dynamic>.from(message.data);
    final type = data['type']?.toString();

    if (type == 'call') {
      onIncomingCall?.call(data);
      return;
    }

    if (type == 'ludo_invite') {
      onOpenLudoInvitations?.call();
      return;
    }

    if (type != 'message') return;
    final senderId = data['senderId']?.toString();
    if (senderId != null && senderId.isNotEmpty) {
      onOpenChat?.call(senderId);
    }
  }
}

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();

  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
  } catch (error) {
    debugPrint('Background FCM init skipped: $error');
    return;
  }

  await SettingsService.instance.loadSettings();
  await NotificationSoundService.instance.init(requestPermissions: false);

  final data = Map<String, dynamic>.from(message.data);
  final type = data['type']?.toString();

  if (type == 'call_ended') {
    await NotificationSoundService.instance.cancelCallNotification();
    return;
  }

  if (type == 'call') {
    await NotificationSoundService.instance.showIncomingCallNotification(
      callerName: data['callerName']?.toString() ??
          message.notification?.title ??
          'AirMail User',
      callId: data['callId']?.toString(),
      callerId: data['callerId']?.toString(),
      callerEmail: data['callerEmail']?.toString(),
    );
    return;
  }

  if (type == 'ludo_invite') {
    final inviteId = data['inviteId']?.toString() ?? '';
    if (inviteId.isEmpty) return;
    await NotificationSoundService.instance.showLudoInviteNotification(
      hostName: data['hostName']?.toString() ?? 'A player',
      inviteId: inviteId,
      gameId: data['gameId']?.toString() ?? '',
      hostId: data['hostId']?.toString() ?? '',
      playerCount: int.tryParse(data['playerCount']?.toString() ?? '') ?? 2,
      expiresAt: int.tryParse(data['expiresAt']?.toString() ?? '') ?? 0,
    );
    return;
  }
}
