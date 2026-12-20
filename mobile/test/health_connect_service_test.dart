import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/health_connect_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';

class _FakeEnvironmentService implements EnvironmentService {
  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async => EnvironmentSnapshot(
    locationLabel: '上海市 · 徐汇区',
    weatherLabel: '晴 24°',
    humidity: 55,
    updatedAt: DateTime(2026, 12, 20, 12),
  );
}

class _FakeHealthConnectService implements HealthConnectService {
  _FakeHealthConnectService({
    required this.granted,
    this.requestResult = false,
    this.snapshot,
  });

  bool granted;
  bool requestResult;
  HealthSnapshot? snapshot;
  int requestCalls = 0;
  int openSettingsCalls = 0;

  @override
  Future<HealthSnapshot?> cachedSummary() async => null;

  @override
  Future<HealthConnectStatus> getStatus() async => HealthConnectStatus(
    availability: HealthConnectAvailability.available,
    granted: granted,
    grantedAll: granted,
  );

  @override
  Future<void> openSettings() async {
    openSettingsCalls++;
  }

  @override
  Future<HealthSnapshot?> readRecentSummary() async => snapshot;

  @override
  Future<bool> requestPermissions() async {
    requestCalls++;
    return requestResult;
  }
}

void main() {
  test('HealthSnapshot round-trips JSON and builds API context', () {
    const snapshot = HealthSnapshot(
      sleep: HealthSleepSummary(
        totalMinutes: 330,
        deepMinutes: 65,
        remMinutes: 80,
        lightMinutes: 185,
        awakeMinutes: 15,
        startTimeMs: 1000,
        endTimeMs: 2000,
      ),
      latestWorkout: HealthWorkoutSummary(
        title: '跑步',
        durationMinutes: 35,
        hoursAgo: 12,
        exerciseType: 56,
        endTimeMs: 3000,
      ),
      workoutsLast7DaysCount: 3,
      workoutsLast7DaysMinutes: 120,
      stepsToday: 8420,
      activeCaloriesToday: 390,
      restingHeartRateBpm: 58,
      updatedAtMs: 4000,
    );

    final decoded = HealthSnapshot.fromJson(snapshot.toJson());
    expect(decoded.sleep?.formattedDuration, '5 小时 30 分');
    expect(decoded.latestWorkout?.relativeTimeLabel, '12 小时前');
    expect(decoded.stepsToday, 8420);
    expect(decoded.activeCaloriesToday, 390);
    expect(decoded.restingHeartRateBpm, 58);

    final context = decoded.toApiContext();
    expect(context['sleep_minutes'], 330);
    expect(context['deep_sleep_minutes'], 65);
    expect(context['rem_sleep_minutes'], 80);
    expect(context['workouts_last_7_days_count'], 3);
    expect(context['workouts_last_7_days_minutes'], 120);
    expect(context['steps_today'], 8420);
    expect(context['active_calories_today'], 390);
    expect(context['resting_heart_rate_bpm'], 58);
    expect((context['latest_workout'] as Map)['title'], '跑步');
  });

  test('recoveryHint adapts to short sleep and recent workout', () {
    const shortSleep = HealthSnapshot(
      sleep: HealthSleepSummary(totalMinutes: 310),
      updatedAtMs: 1,
    );
    expect(shortSleep.recoveryHint, contains('不足 6 小时'));

    const recentWorkout = HealthSnapshot(
      sleep: HealthSleepSummary(totalMinutes: 450),
      latestWorkout: HealthWorkoutSummary(
        title: '力量训练',
        durationMinutes: 50,
        hoursAgo: 6,
      ),
      updatedAtMs: 2,
    );
    expect(recentWorkout.recoveryHint, contains('力量训练'));

    const wellRested = HealthSnapshot(
      sleep: HealthSleepSummary(totalMinutes: 460),
      updatedAtMs: 3,
    );
    expect(wellRested.recoveryHint, contains('恢复不错'));
  });

  testWidgets(
    'HomeScreen refreshes Health Connect status on resume and updates UI',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final healthService = _FakeHealthConnectService(
        granted: false,
        snapshot: const HealthSnapshot(
          sleep: HealthSleepSummary(totalMinutes: 450),
          stepsToday: 6200,
          updatedAtMs: 1000,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 12, 20),
            environmentService: _FakeEnvironmentService(),
            healthService: healthService,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('连接 Android 健康'), findsOneWidget);

      // Simulate user granting permission in system Health Connect settings.
      healthService.granted = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('连接 Android 健康'), findsNothing);
      expect(find.textContaining('6200'), findsOneWidget);
    },
  );

  testWidgets(
    'HomeScreen offers direct 去授权 action when permission is denied',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final healthService = _FakeHealthConnectService(
        granted: false,
        requestResult: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 12, 20),
            environmentService: _FakeEnvironmentService(),
            healthService: healthService,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('连接 Android 健康'));
      await tester.pumpAndSettle();

      expect(healthService.requestCalls, 1);
      expect(find.text('尚未开启健康数据读取权限'), findsOneWidget);
      expect(find.text('去授权'), findsOneWidget);

      await tester.tap(find.text('去授权'));
      await tester.pumpAndSettle();
      expect(healthService.openSettingsCalls, 1);
    },
  );
}
