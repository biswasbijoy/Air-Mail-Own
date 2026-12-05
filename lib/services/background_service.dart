import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class BackgroundService {
  BackgroundService._();
  static const MethodChannel _channel =
      MethodChannel('com.example.airmail/background');

  static Future<void> start() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod('startService');
    } catch (e) {
      debugPrint('BackgroundService start error: $e');
    }
  }

  static Future<void> stop() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod('stopService');
    } catch (e) {
      debugPrint('BackgroundService stop error: $e');
    }
  }

  static Future<void> bringToForeground() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod('bringToForeground');
    } catch (e) {
      debugPrint('BackgroundService bringToForeground error: $e');
    }
  }

  static Future<void> moveToBackground() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod('moveToBackground');
    } catch (e) {
      debugPrint('BackgroundService moveToBackground error: $e');
    }
  }

  static Future<bool> isIgnoringBatteryOptimizations() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>(
            'isIgnoringBatteryOptimizations',
          ) ??
          false;
    } catch (e) {
      debugPrint('BackgroundService battery status error: $e');
      return false;
    }
  }

  static Future<void> requestIgnoreBatteryOptimizations() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod('requestIgnoreBatteryOptimizations');
    } catch (e) {
      debugPrint('BackgroundService battery request error: $e');
    }
  }

  static Future<void> openOemBatterySettings() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod('openOemBatterySettings');
    } catch (e) {
      debugPrint('BackgroundService OEM settings error: $e');
    }
  }
}
