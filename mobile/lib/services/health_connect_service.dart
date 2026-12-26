import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_preferences.dart';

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

class _NativeStatusResult {
  const _NativeStatusResult({
    this.status,
    this.grantScope,
    this.grantedPermissions,
    this.hadPlatformError = false,
  });

  final HealthConnectStatus? status;
  final String? grantScope;
  final Set<String>? grantedPermissions;
  final bool hadPlatformError;

  bool get hasResponse => status != null;
}

class MethodChannelHealthConnectService implements HealthConnectService {
  const MethodChannelHealthConnectService();

  static const _channel = MethodChannel('ai.suilian.suilian_ai/health_connect');
  static const _cacheKey = 'health_connect_summary_v1';
  static const _consentKey = 'health_connect_consent_v1';
  static const _cacheGrantScopeField = '_cache_grant_scope';

  bool _hasConsent(AccountPreferences accountPrefs) =>
      accountPrefs.getBool(_consentKey) == true;

  Future<_NativeStatusResult> _queryNativeStatus() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'getStatus',
      );
      if (result == null) {
        return const _NativeStatusResult();
      }
      final statusStr = (result['status'] as String?) ?? 'unavailable';
      final availability = switch (statusStr) {
        'available' => HealthConnectAvailability.available,
        'update_required' => HealthConnectAvailability.updateRequired,
        _ => HealthConnectAvailability.unavailable,
      };
      final granted =
          availability == HealthConnectAvailability.available &&
          result['granted'] == true;
      final grantedAll = granted && result['granted_all'] == true;

      Set<String>? grantedPermissions;
      final rawPermissions = result['granted_permissions'];
      if (rawPermissions is List) {
        grantedPermissions = rawPermissions.map((e) => e.toString()).toSet();
      }

      final String? grantScope;
      if (!granted) {
        grantScope = null;
      } else if (grantedPermissions != null) {
        final sorted = grantedPermissions.toList()..sort();
        grantScope = 'perms:${sorted.join(',')}';
      } else {
        grantScope = grantedAll ? 'all' : 'partial';
      }

      return _NativeStatusResult(
        status: HealthConnectStatus(
          availability: availability,
          granted: granted,
          grantedAll: grantedAll,
        ),
        grantScope: grantScope,
        grantedPermissions: grantedPermissions,
      );
    } on MissingPluginException {
      return const _NativeStatusResult();
    } on PlatformException {
      return const _NativeStatusResult(hadPlatformError: true);
    }
  }

  bool _isCacheNarrowed(String? cachedScope, _NativeStatusResult statusResult) {
    final status = statusResult.status;
    if (status == null || !status.isAvailable || !status.granted) {
      return true;
    }

    final livePermissions = statusResult.grantedPermissions;
    if (cachedScope != null && cachedScope.startsWith('perms:')) {
      if (status.grantedAll) return false;
      if (livePermissions == null) return true;
      final body = cachedScope.substring('perms:'.length);
      final cachedPermissions = body.isEmpty
          ? <String>{}
          : body.split(',').toSet();
      return !livePermissions.containsAll(cachedPermissions);
    }

    if (status.grantedAll) {
      return false;
    }

    // Live grant is partial; only a cache explicitly captured under a partial
    // grant (without finer permission IDs) can remain valid.
    if (cachedScope == 'partial' && livePermissions == null) {
      return false;
    }

    return true;
  }

  Future<void> _invalidateCacheIfNarrowed(
    AccountPreferences accountPrefs,
    _NativeStatusResult statusResult,
  ) async {
    final raw = accountPrefs.getString(_cacheKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      final rawScope = decoded is Map ? decoded[_cacheGrantScopeField] : null;
      final cachedScope = rawScope is String ? rawScope : null;
      if (_isCacheNarrowed(cachedScope, statusResult)) {
        await accountPrefs.remove(_cacheKey);
      }
    } catch (_) {
      await accountPrefs.remove(_cacheKey);
    }
  }

  @override
  Future<HealthConnectStatus> getStatus() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final accountPrefs = await AccountPreferences.resolve(prefs);
      final statusResult = await _queryNativeStatus();
      if (!statusResult.hasResponse) {
        if (statusResult.hadPlatformError &&
            accountPrefs.isStillActive(prefs)) {
          await accountPrefs.remove(_cacheKey);
        }
        return HealthConnectStatus.unavailable;
      }

      final nativeStatus = statusResult.status!;
      if (!accountPrefs.isStillActive(prefs)) {
        return HealthConnectStatus(
          availability: nativeStatus.availability,
          granted: false,
          grantedAll: false,
        );
      }

      if (accountPrefs.isScoped && !_hasConsent(accountPrefs)) {
        return HealthConnectStatus(
          availability: nativeStatus.availability,
          granted: false,
          grantedAll: false,
        );
      }

      if (!nativeStatus.isAvailable || !nativeStatus.granted) {
        await accountPrefs.remove(_cacheKey);
        if (accountPrefs.isScoped &&
            nativeStatus.isAvailable &&
            !nativeStatus.granted) {
          await accountPrefs.remove(_consentKey);
        }
        return HealthConnectStatus(
          availability: nativeStatus.availability,
          granted: false,
          grantedAll: false,
        );
      }

      await _invalidateCacheIfNarrowed(accountPrefs, statusResult);
      return nativeStatus;
    } on MissingPluginException {
      return HealthConnectStatus.unavailable;
    } on PlatformException {
      return HealthConnectStatus.unavailable;
    }
  }

  @override
  Future<bool> requestPermissions() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final accountPrefs = await AccountPreferences.resolve(prefs);
      if (!accountPrefs.canWrite) return false;

      final result = await _channel.invokeMapMethod<String, dynamic>(
        'requestPermissions',
      );
      final granted = result?['granted'] == true;
      if (!accountPrefs.isStillActive(prefs)) return false;

      // Clear prior cached summary so revoked, narrowed, or pre-consent data
      // cannot be returned before a fresh read succeeds.
      await accountPrefs.remove(_cacheKey);

      if (accountPrefs.isScoped) {
        if (granted) {
          await accountPrefs.setBool(_consentKey, true);
        } else {
          await accountPrefs.remove(_consentKey);
        }
      }
      return granted;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<HealthSnapshot?> readRecentSummary() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final accountPrefs = await AccountPreferences.resolve(prefs);
      if (!accountPrefs.canWrite) return null;
      if (accountPrefs.isScoped && !_hasConsent(accountPrefs)) {
        return null;
      }

      final statusResult = await _queryNativeStatus();
      if (!accountPrefs.isStillActive(prefs)) return null;
      if (accountPrefs.isScoped && !_hasConsent(accountPrefs)) return null;

      String? grantScope;
      if (statusResult.hasResponse) {
        final status = statusResult.status!;
        if (!status.isAvailable || !status.granted) {
          await accountPrefs.remove(_cacheKey);
          if (accountPrefs.isScoped && status.isAvailable && !status.granted) {
            await accountPrefs.remove(_consentKey);
          }
          return null;
        }
        grantScope = statusResult.grantScope;
      } else if (statusResult.hadPlatformError) {
        await accountPrefs.remove(_cacheKey);
        return null;
      }

      final Map<String, dynamic>? result;
      try {
        result = await _channel.invokeMapMethod<String, dynamic>(
          'readRecentSummary',
        );
      } on PlatformException {
        if (accountPrefs.isStillActive(prefs)) {
          await accountPrefs.remove(_cacheKey);
        }
        return null;
      }

      if (!accountPrefs.isStillActive(prefs)) return null;
      if (accountPrefs.isScoped && !_hasConsent(accountPrefs)) return null;

      if (result == null) {
        await accountPrefs.remove(_cacheKey);
        return null;
      }

      final snapshot = HealthSnapshot.fromJson(
        Map<String, dynamic>.from(result),
      );
      final payload = <String, dynamic>{
        ...snapshot.toJson(),
        _cacheGrantScopeField: ?grantScope,
      };
      await accountPrefs.setString(_cacheKey, jsonEncode(payload));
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
      final accountPrefs = await AccountPreferences.resolve(prefs);
      if (accountPrefs.isSignedOut) return null;
      if (accountPrefs.isScoped && !_hasConsent(accountPrefs)) {
        return null;
      }

      final raw = accountPrefs.getString(_cacheKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final rawScope = map[_cacheGrantScopeField];
      final cachedScope = rawScope is String ? rawScope : null;

      final statusResult = await _queryNativeStatus();
      if (!accountPrefs.isStillActive(prefs)) return null;
      if (accountPrefs.isScoped && !_hasConsent(accountPrefs)) return null;

      if (statusResult.hasResponse) {
        final status = statusResult.status!;
        if (!status.isAvailable || !status.granted) {
          await accountPrefs.remove(_cacheKey);
          if (accountPrefs.isScoped && status.isAvailable && !status.granted) {
            await accountPrefs.remove(_consentKey);
          }
          return null;
        }
        if (_isCacheNarrowed(cachedScope, statusResult)) {
          await accountPrefs.remove(_cacheKey);
          return null;
        }
      } else if (statusResult.hadPlatformError) {
        await accountPrefs.remove(_cacheKey);
        return null;
      }

      return HealthSnapshot.fromJson(map);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> openSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final accountPrefs = await AccountPreferences.resolve(prefs);
      if (accountPrefs.canWrite && accountPrefs.isStillActive(prefs)) {
        await accountPrefs.remove(_cacheKey);
      }
      await _channel.invokeMethod<bool>('openSettings');
    } catch (_) {}
  }
}
