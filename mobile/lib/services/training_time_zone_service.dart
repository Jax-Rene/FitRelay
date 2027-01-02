import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/training_time_zone.dart';
import 'account_preferences.dart';

extension TrainingTimePreferences on AccountPreferences {
  TrainingTimeZone get trainingTimeZone => TrainingTimeZone.fromId(
    getString(AccountPreferences.trainingTimeZoneKey),
  );
}

/// Only the OS can disambiguate regional IDs that share today's UTC offset.
/// This never requests location access.
class TrainingTimeZoneService {
  static const channel = MethodChannel('ai.suilian.suilian_ai/time_zone');

  static Future<String> identifier(TrainingTimeZone zone) async {
    final fixed = zone.id;
    if (fixed != null) return fixed;
    try {
      // A missing or unresponsive host must never delay a training plan.
      final name = await channel
          .invokeMethod<String>('identifier')
          .timeout(const Duration(milliseconds: 250), onTimeout: () => null);
      if (name != null && name.isNotEmpty) return name;
    } on FlutterError {
      // The local planner may run without an initialized Flutter binding.
    } on MissingPluginException {
      // A preview or older host may have no platform channel.
    } on PlatformException {
      // An offset is preferable to guessing a region from an abbreviation.
    }
    final offset = zone.now().timeZoneOffset;
    return offset == Duration.zero
        ? 'UTC'
        : TrainingTimeZone.offsetLabel(offset);
  }

  static Future<Map<String, String>> cityNames(List<String> ids) async {
    try {
      return await channel.invokeMapMethod<String, String>('cityNames', ids) ??
          const {};
    } on MissingPluginException {
      return const {};
    } on PlatformException {
      return const {};
    }
  }
}
