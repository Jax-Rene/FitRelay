import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum HealthConnectAvailability { available, updateRequired, unavailable }

class HealthConnectStatus {
  const HealthConnectStatus({
    required this.availability,
    required this.granted,
    this.grantedAll = false,
  });

  final HealthConnectAvailability availability;
  final bool granted;
  final bool grantedAll;

  bool get isAvailable => availability == HealthConnectAvailability.available;

  static const unavailable = HealthConnectStatus(
    availability: HealthConnectAvailability.unavailable,
    granted: false,
  );
}

class HealthSleepSummary {
  const HealthSleepSummary({
    required this.totalMinutes,
    this.deepMinutes = 0,
    this.remMinutes = 0,
    this.lightMinutes = 0,
    this.awakeMinutes = 0,
    this.startTimeMs = 0,
    this.endTimeMs = 0,
  });

  final int totalMinutes;
  final int deepMinutes;
  final int remMinutes;
  final int lightMinutes;
  final int awakeMinutes;
  final int startTimeMs;
  final int endTimeMs;

  double get hours => totalMinutes / 60.0;

  String get formattedDuration {
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    if (h <= 0) return '$m 分钟';
    if (m == 0) return '$h 小时';
    return '$h 小时 $m 分';
  }

  Map<String, dynamic> toJson() => {
    'total_minutes': totalMinutes,
    'deep_minutes': deepMinutes,
    'rem_minutes': remMinutes,
    'light_minutes': lightMinutes,
    'awake_minutes': awakeMinutes,
    'start_time_ms': startTimeMs,
    'end_time_ms': endTimeMs,
  };

  factory HealthSleepSummary.fromJson(Map<String, dynamic> json) =>
      HealthSleepSummary(
        totalMinutes: (json['total_minutes'] as num?)?.toInt() ?? 0,
        deepMinutes: (json['deep_minutes'] as num?)?.toInt() ?? 0,
        remMinutes: (json['rem_minutes'] as num?)?.toInt() ?? 0,
        lightMinutes: (json['light_minutes'] as num?)?.toInt() ?? 0,
        awakeMinutes: (json['awake_minutes'] as num?)?.toInt() ?? 0,
        startTimeMs: (json['start_time_ms'] as num?)?.toInt() ?? 0,
        endTimeMs: (json['end_time_ms'] as num?)?.toInt() ?? 0,
      );
}

class HealthWorkoutSummary {
  const HealthWorkoutSummary({
    required this.title,
    required this.durationMinutes,
    required this.hoursAgo,
    this.exerciseType = 0,
    this.endTimeMs = 0,
  });

  final String title;
  final int durationMinutes;
  final int hoursAgo;
  final int exerciseType;
  final int endTimeMs;

  String get relativeTimeLabel {
    if (hoursAgo < 1) return '刚刚';
    if (hoursAgo < 24) return '$hoursAgo 小时前';
    return '${hoursAgo ~/ 24} 天前';
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'duration_minutes': durationMinutes,
    'hours_ago': hoursAgo,
    'exercise_type': exerciseType,
    'end_time_ms': endTimeMs,
  };

  factory HealthWorkoutSummary.fromJson(Map<String, dynamic> json) =>
      HealthWorkoutSummary(
        title: (json['title'] as String?)?.trim().isNotEmpty == true
            ? (json['title'] as String).trim()
            : '运动',
        durationMinutes: (json['duration_minutes'] as num?)?.toInt() ?? 0,
        hoursAgo: (json['hours_ago'] as num?)?.toInt() ?? 0,
        exerciseType: (json['exercise_type'] as num?)?.toInt() ?? 0,
        endTimeMs: (json['end_time_ms'] as num?)?.toInt() ?? 0,
      );
}

class HealthSnapshot {
  const HealthSnapshot({
    this.sleep,
    this.latestWorkout,
    this.workoutsLast7DaysCount = 0,
    this.workoutsLast7DaysMinutes = 0,
    this.stepsToday,
    this.activeCaloriesToday,
    this.restingHeartRateBpm,
    required this.updatedAtMs,
  });

  final HealthSleepSummary? sleep;
  final HealthWorkoutSummary? latestWorkout;
  final int workoutsLast7DaysCount;
  final int workoutsLast7DaysMinutes;
  final int? stepsToday;
  final int? activeCaloriesToday;
  final int? restingHeartRateBpm;
  final int updatedAtMs;

  bool get hasAnyData =>
      sleep != null ||
      latestWorkout != null ||
      stepsToday != null ||
      activeCaloriesToday != null ||
      restingHeartRateBpm != null ||
      workoutsLast7DaysCount > 0;

  String get recoveryHint {
    final sleepMinutes = sleep?.totalMinutes;
    if (sleepMinutes != null && sleepMinutes > 0 && sleepMinutes < 360) {
      return '昨晚睡眠不足 6 小时，今天建议控量并多留余力。';
    }
    if (latestWorkout != null && latestWorkout!.hoursAgo < 16) {
      return '距离上次「${latestWorkout!.title}」不久，注意避开同部位过劳。';
    }
    if (sleepMinutes != null && sleepMinutes >= 420) {
      return '睡眠恢复不错，可以按正常节奏完成今日训练。';
    }
    return '已同步健康数据，生成计划时会自动参考你的恢复状态。';
  }

  Map<String, dynamic> toApiContext() => {
    if (sleep != null && sleep!.totalMinutes > 0) ...{
      'sleep_minutes': sleep!.totalMinutes,
      'deep_sleep_minutes': sleep!.deepMinutes,
      'rem_sleep_minutes': sleep!.remMinutes,
    },
    'workouts_last_7_days_count': workoutsLast7DaysCount,
    'workouts_last_7_days_minutes': workoutsLast7DaysMinutes,
    if (latestWorkout != null)
      'latest_workout': {
        'title': latestWorkout!.title,
        'duration_minutes': latestWorkout!.durationMinutes,
        'hours_ago': latestWorkout!.hoursAgo,
      },
    if (stepsToday != null) 'steps_today': stepsToday,
    if (activeCaloriesToday != null)
      'active_calories_today': activeCaloriesToday,
    if (restingHeartRateBpm != null)
      'resting_heart_rate_bpm': restingHeartRateBpm,
  };

  Map<String, dynamic> toJson() => {
    if (sleep != null) 'sleep': sleep!.toJson(),
    if (latestWorkout != null) 'latest_workout': latestWorkout!.toJson(),
    'workouts_last_7_days_count': workoutsLast7DaysCount,
    'workouts_last_7_days_minutes': workoutsLast7DaysMinutes,
    if (stepsToday != null) 'steps_today': stepsToday,
    if (activeCaloriesToday != null)
      'active_calories_today': activeCaloriesToday,
    if (restingHeartRateBpm != null)
      'resting_heart_rate_bpm': restingHeartRateBpm,
    'updated_at_ms': updatedAtMs,
  };

  factory HealthSnapshot.fromJson(Map<String, dynamic> json) {
    final sleepRaw = json['sleep'];
    final workoutRaw = json['latest_workout'];
    return HealthSnapshot(
      sleep: sleepRaw is Map
          ? HealthSleepSummary.fromJson(Map<String, dynamic>.from(sleepRaw))
          : null,
      latestWorkout: workoutRaw is Map
          ? HealthWorkoutSummary.fromJson(Map<String, dynamic>.from(workoutRaw))
          : null,
      workoutsLast7DaysCount:
          (json['workouts_last_7_days_count'] as num?)?.toInt() ?? 0,
      workoutsLast7DaysMinutes:
          (json['workouts_last_7_days_minutes'] as num?)?.toInt() ?? 0,
      stepsToday: (json['steps_today'] as num?)?.toInt(),
      activeCaloriesToday: (json['active_calories_today'] as num?)?.toInt(),
      restingHeartRateBpm: (json['resting_heart_rate_bpm'] as num?)?.toInt(),
      updatedAtMs:
          (json['updated_at_ms'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }
}

abstract interface class HealthConnectService {
  Future<HealthConnectStatus> getStatus();
  Future<bool> requestPermissions();
  Future<HealthSnapshot?> readRecentSummary();
  Future<HealthSnapshot?> cachedSummary();
  Future<void> openSettings();
}

class MethodChannelHealthConnectService implements HealthConnectService {
  const MethodChannelHealthConnectService();

  static const _channel = MethodChannel('ai.suilian.suilian_ai/health_connect');
  static const _cacheKey = 'health_connect_summary_v1';

  @override
  Future<HealthConnectStatus> getStatus() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'getStatus',
      );
      if (result == null) return HealthConnectStatus.unavailable;
      final statusStr = (result['status'] as String?) ?? 'unavailable';
      final availability = switch (statusStr) {
        'available' => HealthConnectAvailability.available,
        'update_required' => HealthConnectAvailability.updateRequired,
        _ => HealthConnectAvailability.unavailable,
      };
      return HealthConnectStatus(
        availability: availability,
        granted: result['granted'] == true,
        grantedAll: result['granted_all'] == true,
      );
    } on MissingPluginException {
      return HealthConnectStatus.unavailable;
    } on PlatformException {
      return HealthConnectStatus.unavailable;
    }
  }

  @override
  Future<bool> requestPermissions() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'requestPermissions',
      );
      return result?['granted'] == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<HealthSnapshot?> readRecentSummary() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'readRecentSummary',
      );
      if (result == null) return null;
      final snapshot = HealthSnapshot.fromJson(
        Map<String, dynamic>.from(result),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey, jsonEncode(snapshot.toJson()));
      return snapshot;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<HealthSnapshot?> cachedSummary() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return HealthSnapshot.fromJson(decoded);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> openSettings() async {
    try {
      await _channel.invokeMethod<bool>('openSettings');
    } catch (_) {}
  }
}
