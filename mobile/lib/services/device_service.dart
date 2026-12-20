import 'package:flutter/services.dart';

class DeviceService {
  static const _channel = MethodChannel('ai.suilian.suilian_ai/device');

  static Future<void> setWakelock(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setWakelock', {'enabled': enabled});
    } on MissingPluginException {
      // Ignore in widget tests and unsupported platforms.
    } on PlatformException {
      // Best-effort wakelock.
    }
  }
}
