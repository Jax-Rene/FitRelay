import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_preferences.dart';
import 'training_time_zone_service.dart';

enum HealthConnectAvailability { available, updateRequired, unavailable }

class HealthConnectStatus {
  const HealthConnectStatus({
    required this.availability,
    required this.granted,
    this.grantedAll = false,
    this.needsAccountConsent = false,
    this.grantedPermissions,
  });

  static const readSleep = 'android.permission.health.READ_SLEEP';
  static const readExercise = 'android.permission.health.READ_EXERCISE';
  static const readSteps = 'android.permission.health.READ_STEPS';
  static const readActiveCaloriesBurned =
      'android.permission.health.READ_ACTIVE_CALORIES_BURNED';
  static const readRestingHeartRate =
      'android.permission.health.READ_RESTING_HEART_RATE';

  static String _permissionName(String permission) {
    const prefix = 'android.permission.health.';
    return permission.startsWith(prefix)
        ? permission.substring(prefix.length)
        : permission;
  }

  final HealthConnectAvailability availability;
  final bool granted;
  final bool grantedAll;

  /// True when Health Connect is available and Android already holds at least
  /// one device-level permission, but the current account has not explicitly
  /// consented to read device health data yet.
  final bool needsAccountConsent;

  /// Effective OS-granted permission identifiers when known; null when
  /// unavailable, ungranted, or omitted by the platform/test double.
  final Set<String>? grantedPermissions;

  bool get isAvailable => availability == HealthConnectAvailability.available;

  /// Whether [permission] is authorized; unknown partial sets fail closed.
  bool allowsPermission(String permission) {
    if (!isAvailable || !granted) return false;
    if (grantedAll) return true;
    final perms = grantedPermissions;
    if (perms == null || perms.isEmpty) return false;
    final target = _permissionName(permission);
    return perms.any((p) => _permissionName(p) == target);
  }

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

/// Optional capability for [HealthConnectService] implementations that isolate
/// per-account consent from Android's device-level Health Connect grants.
abstract interface class AccountHealthConsentService
    implements HealthConnectService {
  /// Grants current-account consent for existing OS-granted permissions only,
  /// without issuing an Android permission prompt or elevating permissions.
  Future<bool> confirmCurrentAccountConsent();
}

/// Shows an explicit per-account confirmation dialog when Android already holds
/// device-level Health Connect grants but the active account has not consented.
Future<bool?> showHealthConnectConsentDialog(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final scheme = Theme.of(dialogContext).colorScheme;
      return AlertDialog(
        title: const Text('允许当前账号读取健康数据？'),
        content: const SingleChildScrollView(
          child: Text(
            '本机已开启健康权限。数据默认仅保留在设备本地供当前账号使用；如需让在线教练参考，可在“健康数据同步”中单独开启。',
          ),
        ),
        actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
        actionsOverflowButtonSpacing: 8,
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(76, 44),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: scheme.primary,
              foregroundColor: scheme.onPrimary,
              minimumSize: const Size(96, 44),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              textStyle: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            child: const Text('允许读取'),
          ),
        ],
      );
    },
  );
}

void _showHealthPermissionDeniedSnackBar(
  BuildContext context,
  HealthConnectService healthService,
) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: const Text('尚未开启健康数据读取权限'),
      action: SnackBarAction(
        label: '去授权',
        onPressed: () => unawaited(healthService.openSettings()),
      ),
    ),
  );
}

/// Shared intentional authorization flow for both Home and Account screens.
///
/// - When Android already grants at least one permission but the active account
///   has not consented, shows an explicit confirmation dialog and never issues
///   an OS permission prompt. Confirming grants current-account consent for
///   existing OS permissions only (no elevation).
/// - When Android holds zero grants (or the active account is already consented
///   and requesting additional permissions), invokes [HealthConnectService.requestPermissions].
/// - Guards against logout and account switches across every async suspension.
Future<bool> authorizeHealthConnectWithConsent({
  required BuildContext context,
  required HealthConnectService healthService,
  required Future<void> Function() onRefresh,
  HealthConnectStatus? Function()? getCurrentStatus,
  bool Function()? isStale,
}) async {
  final startEpoch = AccountPreferences.currentEpoch;
  final startScope = await AccountPreferences.resolve();

  bool isScopeInvalid() =>
      startEpoch != AccountPreferences.currentEpoch ||
      !startScope.isStillActive() ||
      (isStale?.call() ?? false);

  if (!context.mounted || isScopeInvalid()) return false;

  HealthConnectStatus status;
  try {
    status = await healthService.getStatus();
  } catch (_) {
    status = HealthConnectStatus.unavailable;
  }
  if (!context.mounted || isScopeInvalid()) return false;

  if (!status.isAvailable) {
    await onRefresh();
    return false;
  }

  if (status.needsAccountConsent) {
    final confirmed = await showHealthConnectConsentDialog(context);
    if (!context.mounted || isScopeInvalid() || confirmed != true) {
      return false;
    }

    final consented = healthService is AccountHealthConsentService
        ? await healthService.confirmCurrentAccountConsent()
        : false;
    if (!context.mounted || isScopeInvalid()) return false;

    await onRefresh();
    if (!context.mounted || isScopeInvalid()) return false;

    if (!consented) {
      final latest = getCurrentStatus?.call();
      if (latest != null &&
          latest.isAvailable &&
          !latest.granted &&
          !latest.needsAccountConsent) {
        _showHealthPermissionDeniedSnackBar(context, healthService);
      }
    }
    return consented;
  }

  final granted = await healthService.requestPermissions();
  if (!context.mounted || isScopeInvalid()) return false;

  await onRefresh();
  if (!context.mounted || isScopeInvalid()) return false;

  final latest = getCurrentStatus?.call();
  if (!granted &&
      latest?.granted != true &&
      latest?.needsAccountConsent != true) {
    _showHealthPermissionDeniedSnackBar(context, healthService);
  }
  return granted || latest?.granted == true;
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

class MethodChannelHealthConnectService implements AccountHealthConsentService {
  const MethodChannelHealthConnectService();

  static const _channel = MethodChannel('ai.suilian.suilian_ai/health_connect');
  static const _cacheKey = 'health_connect_summary_v1';
  static const _consentKey = 'health_connect_consent_v1';
  static const String consentKey = _consentKey;
  static const _cacheDayStartField = '_training_day_start_ms';
  static const _cacheGrantScopeField = '_cache_grant_scope';

  /// Checks live OS Health Connect status; returns null if plugin absent.
  static Future<HealthConnectStatus?> checkLiveStatus({
    required SharedPreferences prefs,
    required AccountPreferences accountPrefs,
  }) async {
    const svc = MethodChannelHealthConnectService();
    final res = await svc._queryNativeStatus();
    if (!accountPrefs.isStillActive(prefs)) {
      return HealthConnectStatus.unavailable;
    }
    if (!res.hasResponse) {
      if (res.hadPlatformError) await accountPrefs.remove(_cacheKey);
      return res.hadPlatformError ? HealthConnectStatus.unavailable : null;
    }
    final status = res.status!;
    if (status.isAvailable && status.granted) {
      if (!accountPrefs.isScoped || svc._hasConsent(accountPrefs)) {
        await svc._invalidateCacheIfNarrowed(accountPrefs, res);
        if (!accountPrefs.isStillActive(prefs)) {
          return HealthConnectStatus.unavailable;
        }
      }
      return status;
    }
    await accountPrefs.remove(_cacheKey);
    if (accountPrefs.isScoped && status.isAvailable) {
      await accountPrefs.remove(_consentKey);
    }
    return HealthConnectStatus(
      availability: status.availability,
      granted: false,
    );
  }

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
        grantedPermissions = rawPermissions
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toSet();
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
          grantedPermissions: granted && grantedPermissions != null
              ? Set<String>.unmodifiable(grantedPermissions)
              : null,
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

      if (accountPrefs.isScoped && !_hasConsent(accountPrefs)) {
        return HealthConnectStatus(
          availability: nativeStatus.availability,
          granted: false,
          grantedAll: false,
          needsAccountConsent: true,
        );
      }

      await _invalidateCacheIfNarrowed(accountPrefs, statusResult);
      if (!accountPrefs.isStillActive(prefs)) {
        return HealthConnectStatus(
          availability: nativeStatus.availability,
          granted: false,
          grantedAll: false,
        );
      }
      return nativeStatus;
    } on MissingPluginException {
      return HealthConnectStatus.unavailable;
    } on PlatformException {
      return HealthConnectStatus.unavailable;
    }
  }

  @override
  Future<bool> confirmCurrentAccountConsent() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final accountPrefs = await AccountPreferences.resolve(prefs);
      if (!accountPrefs.canWrite || !accountPrefs.isStillActive(prefs)) {
        return false;
      }

      final statusResult = await _queryNativeStatus();
      if (!accountPrefs.isStillActive(prefs)) return false;

      if (!statusResult.hasResponse) {
        if (statusResult.hadPlatformError) {
          await accountPrefs.remove(_cacheKey);
        }
        return false;
      }

      final nativeStatus = statusResult.status!;
      if (!nativeStatus.isAvailable || !nativeStatus.granted) {
        await accountPrefs.remove(_cacheKey);
        if (accountPrefs.isScoped &&
            nativeStatus.isAvailable &&
            !nativeStatus.granted) {
          await accountPrefs.remove(_consentKey);
        }
        return false;
      }

      await accountPrefs.remove(_cacheKey);
      if (!accountPrefs.isStillActive(prefs)) return false;

      if (accountPrefs.isScoped) {
        return await accountPrefs.setBool(_consentKey, true);
      }
      return true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> requestPermissions() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final accountPrefs = await AccountPreferences.resolve(prefs);
      if (!accountPrefs.canWrite || !accountPrefs.isStillActive(prefs)) {
        return false;
      }

      final beforeStatus = await _queryNativeStatus();
      if (!accountPrefs.isStillActive(prefs)) return false;
      if (beforeStatus.hadPlatformError) {
        await accountPrefs.remove(_cacheKey);
        return false;
      }

      final alreadyConsented =
          !accountPrefs.isScoped || _hasConsent(accountPrefs);
      final beforeHasOsGrant =
          beforeStatus.hasResponse &&
          beforeStatus.status!.isAvailable &&
          beforeStatus.status!.granted;

      // Never issue an OS permission prompt or inherit pre-existing device
      // grants for an unconsented account; use confirmCurrentAccountConsent()
      // after explicit confirmation instead.
      if (accountPrefs.isScoped && !alreadyConsented && beforeHasOsGrant) {
        return false;
      }

      final beforePermissions =
          beforeStatus.grantedPermissions ?? const <String>{};

      final result = await _channel.invokeMapMethod<String, dynamic>(
        'requestPermissions',
      );
      if (!accountPrefs.isStillActive(prefs)) return false;

      final nativeGranted = result?['granted'] == true;
      final rawAfterPermissions = result?['granted_permissions'];
      final Set<String>? afterPermissions = rawAfterPermissions is List
          ? rawAfterPermissions
                .map((e) => e.toString())
                .where((e) => e.isNotEmpty)
                .toSet()
          : null;

      // Clear prior cached summary so revoked, narrowed, or pre-consent data
      // cannot be returned before a fresh read succeeds.
      await accountPrefs.remove(_cacheKey);
      if (!accountPrefs.isStillActive(prefs)) return false;

      if (!accountPrefs.isScoped) {
        return nativeGranted;
      }

      if (alreadyConsented) {
        if (nativeGranted) {
          return await accountPrefs.setBool(_consentKey, true);
        }
        await accountPrefs.remove(_consentKey);
        return false;
      }

      // Starting from zero OS grants for an unconsented account requires a real
      // newly granted permission before recording account consent.
      final gainedNewPermission =
          nativeGranted &&
          (afterPermissions == null
              ? !beforeHasOsGrant
              : afterPermissions.difference(beforePermissions).isNotEmpty);

      if (gainedNewPermission) {
        return await accountPrefs.setBool(_consentKey, true);
      }
      await accountPrefs.remove(_consentKey);
      return false;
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

      final zone = accountPrefs.trainingTimeZone;
      final dayStart = zone.todayStartMs;
      final Map<String, dynamic>? result;
      try {
        result = await _channel.invokeMapMethod<String, dynamic>(
          'readRecentSummary',
          // Send the same instant used for the cache. A device may ship
          // older timezone rules or lack a newly introduced region.
          {'day_start_ms': dayStart},
        );
      } on PlatformException {
        if (accountPrefs.isStillActive(prefs)) {
          await accountPrefs.remove(_cacheKey);
        }
        return null;
      }

      if (!accountPrefs.isStillActive(prefs)) return null;
      if (accountPrefs.isScoped && !_hasConsent(accountPrefs)) return null;

      if (zone != accountPrefs.trainingTimeZone ||
          dayStart != zone.todayStartMs) {
        return null;
      }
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
        _cacheDayStartField: dayStart,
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

      // A daily total from another midnight would misrepresent today's activity.
      final zone = accountPrefs.trainingTimeZone;
      final start = map[_cacheDayStartField];
      if (start == null ? !zone.followsSystem : start != zone.todayStartMs) {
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
