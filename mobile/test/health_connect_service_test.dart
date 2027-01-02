import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/account/account_screen.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/health_connect_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';

import 'helpers/account_navigation.dart';
import 'helpers/text_layout.dart';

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
    bool? grantedAll,
    this.requestResult = false,
    this.snapshot,
    this.cached,
    this.onReadSummary,
  }) : grantedAll = grantedAll ?? granted;

  bool granted;
  bool grantedAll;
  HealthConnectAvailability availability = HealthConnectAvailability.available;
  bool requestResult;
  HealthSnapshot? snapshot;
  HealthSnapshot? cached;
  Future<HealthSnapshot?> Function()? onReadSummary;
  int requestCalls = 0;
  int openSettingsCalls = 0;
  int cachedSummaryCalls = 0;
  int readSummaryCalls = 0;

  @override
  Future<HealthSnapshot?> cachedSummary() async {
    cachedSummaryCalls++;
    return cached;
  }

  @override
  Future<HealthConnectStatus> getStatus() async => HealthConnectStatus(
    availability: availability,
    granted: granted,
    grantedAll: grantedAll,
  );

  @override
  Future<void> openSettings() async {
    openSettingsCalls++;
  }

  @override
  Future<HealthSnapshot?> readRecentSummary() async {
    readSummaryCalls++;
    if (onReadSummary != null) {
      return onReadSummary!();
    }
    return snapshot;
  }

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
    final latestWorkoutCtx = context['latest_workout'] as Map;
    expect(latestWorkoutCtx.containsKey('title'), isFalse);
    expect(latestWorkoutCtx['duration_minutes'], 35);
    expect(latestWorkoutCtx['hours_ago'], 12);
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
      expect(find.textContaining('睡眠 7 小时 30 分'), findsOneWidget);
    },
  );

  testWidgets('HomeScreen offers direct 去授权 action when permission is denied', (
    tester,
  ) async {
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

    await tester.ensureVisible(find.text('连接 Android 健康'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('连接 Android 健康').hitTestable());
    await tester.pumpAndSettle();

    expect(healthService.requestCalls, 1);
    expect(find.text('尚未开启健康数据读取权限'), findsOneWidget);
    expect(find.text('去授权'), findsOneWidget);

    await tester.tap(find.text('去授权'));
    await tester.pumpAndSettle();
    expect(healthService.openSettingsCalls, 1);
  });

  testWidgets(
    'HomeScreen never loads or sends cached health metrics when permission is revoked',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final capturedBodies = <String>[];
      final mockHttp = MockClient((request) async {
        capturedBodies.add(request.body);
        return http.Response('{}', 404);
      });
      final apiClient = ApiClient(client: mockHttp, baseUrl: 'http://api.test');
      final healthService = _FakeHealthConnectService(
        granted: false,
        grantedAll: false,
        cached: const HealthSnapshot(
          sleep: HealthSleepSummary(totalMinutes: 450),
          stepsToday: 8420,
          updatedAtMs: 1000,
        ),
        snapshot: const HealthSnapshot(
          sleep: HealthSleepSummary(totalMinutes: 450),
          stepsToday: 8420,
          updatedAtMs: 1000,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: HomeScreen(
            date: DateTime(2026, 12, 20),
            environmentService: _FakeEnvironmentService(),
            healthService: healthService,
            apiClient: apiClient,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(healthService.cachedSummaryCalls, 0);
      expect(healthService.readSummaryCalls, 0);
      expect(find.textContaining('7 小时 30 分'), findsNothing);
      expect(find.textContaining('8420'), findsNothing);
      expect(find.text('连接 Android 健康'), findsOneWidget);
      for (final body in capturedBodies) {
        expect(body, isNot(contains('sleep_minutes')));
        expect(body, isNot(contains('8420')));
      }
    },
  );

  testWidgets(
    'HomeScreen clears UI and ignores stale async health read after revocation and partial change',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final slowRead = Completer<HealthSnapshot?>();
      var useSlowRead = true;
      final healthService = _FakeHealthConnectService(
        granted: true,
        grantedAll: true,
        snapshot: const HealthSnapshot(
          sleep: HealthSleepSummary(totalMinutes: 450),
          stepsToday: 6200,
          updatedAtMs: 1000,
        ),
        onReadSummary: () {
          if (useSlowRead) return slowRead.future;
          return Future<HealthSnapshot?>.value(
            const HealthSnapshot(stepsToday: 5100, updatedAtMs: 2000),
          );
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: HomeScreen(
            date: DateTime(2026, 12, 20),
            environmentService: _FakeEnvironmentService(),
            healthService: healthService,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Permission is revoked while the initial slow read is still in flight.
      healthService.granted = false;
      healthService.grantedAll = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Complete the stale read after revocation; it must be ignored.
      slowRead.complete(
        const HealthSnapshot(
          sleep: HealthSleepSummary(totalMinutes: 450),
          stepsToday: 6200,
          updatedAtMs: 1000,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('7 小时 30 分'), findsNothing);
      expect(find.textContaining('6200'), findsNothing);
      expect(find.text('连接 Android 健康'), findsOneWidget);

      // Re-grant only partial permission (steps only, no sleep).
      useSlowRead = false;
      healthService.granted = true;
      healthService.grantedAll = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.textContaining('5100'), findsOneWidget);
      expect(find.textContaining('7 小时 30 分'), findsNothing);
      expect(find.text('已开启部分健康权限 · 补充授权'), findsOneWidget);
    },
  );

  testWidgets(
    'AccountScreen avoids stale cache, refreshes on resume, and labels partial permission clearly',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final healthService = _FakeHealthConnectService(
        granted: false,
        grantedAll: false,
        cached: const HealthSnapshot(
          sleep: HealthSleepSummary(totalMinutes: 450),
          stepsToday: 8420,
          updatedAtMs: 1000,
        ),
        snapshot: const HealthSnapshot(
          sleep: HealthSleepSummary(totalMinutes: 450),
          stepsToday: 8420,
          updatedAtMs: 1000,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: AccountScreen(
            onLogout: () async {},
            healthService: healthService,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);

      // Revoked / ungranted: never displays cached metrics.
      expect(healthService.cachedSummaryCalls, 0);
      expect(find.text('未授权'), findsOneWidget);
      expect(find.text('授权读取健康数据'), findsOneWidget);
      expect(find.textContaining('8420'), findsNothing);
      expect(find.textContaining('7 小时 30 分'), findsNothing);

      // Full grant after returning from background.
      healthService.granted = true;
      healthService.grantedAll = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('已授权'), findsOneWidget);
      expect(find.textContaining('8420'), findsOneWidget);
      expect(find.textContaining('7 小时 30 分'), findsOneWidget);

      // Narrow to partial permission in background (sleep revoked, fresh steps updated).
      healthService.granted = true;
      healthService.grantedAll = false;
      healthService.snapshot = const HealthSnapshot(
        stepsToday: 9100,
        updatedAtMs: 2000,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('部分授权'), findsOneWidget);
      expect(find.text('补充授权'), findsOneWidget);
      expect(find.text('立即同步'), findsOneWidget);
      expect(find.text('健康管理设置'), findsOneWidget);
      expect(find.textContaining('9100'), findsOneWidget);
      expect(find.textContaining('7 小时 30 分'), findsNothing);

      // Full revocation in background clears displayed metrics immediately.
      healthService.granted = false;
      healthService.grantedAll = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('未授权'), findsOneWidget);
      expect(find.text('授权读取健康数据'), findsOneWidget);
      expect(find.textContaining('9100'), findsNothing);
    },
  );

  testWidgets(
    'AccountScreen guards against stale async health read completing after revocation',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final slowRead = Completer<HealthSnapshot?>();
      final healthService = _FakeHealthConnectService(
        granted: true,
        grantedAll: true,
        onReadSummary: () => slowRead.future,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AccountScreen(
            onLogout: () async {},
            healthService: healthService,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await openHealthAndWeather(tester);

      healthService.granted = false;
      healthService.grantedAll = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      slowRead.complete(
        const HealthSnapshot(
          sleep: HealthSleepSummary(totalMinutes: 420),
          stepsToday: 7777,
          updatedAtMs: 3000,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('未授权'), findsOneWidget);
      expect(find.textContaining('7777'), findsNothing);
      expect(find.textContaining('7 小时'), findsNothing);
    },
  );

  testWidgets(
    'AccountScreen preserves full Android Health Connect title and wraps badge cleanly on 360dp@1.3x and normal viewports',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final healthService = _FakeHealthConnectService(
        granted: true,
        grantedAll: false,
        snapshot: const HealthSnapshot(stepsToday: 6200, updatedAtMs: 1000),
      );

      for (final vp in const [
        (size: Size(411, 915), scale: 1.0),
        (size: Size(360, 800), scale: 1.3),
        (size: Size(412, 915), scale: 1.3),
      ]) {
        await tester.binding.setSurfaceSize(vp.size);
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('account_health_${vp.size.width}_${vp.scale}'),
            theme: AppTheme.dark,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(vp.scale)),
              child: child!,
            ),
            home: AccountScreen(
              onLogout: () async {},
              healthService: healthService,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await openHealthAndWeather(tester);
        expect(tester.takeException(), isNull);

        final titleFinder = find.text('Android Health Connect');
        final badgeFinder = find.text('部分授权');
        expect(titleFinder, findsOneWidget);
        expect(badgeFinder, findsOneWidget);
        expect(tester.widget<Text>(titleFinder).overflow, isNull);
        expect(
          tester.renderObject<RenderParagraph>(titleFinder).didExceedMaxLines,
          isFalse,
        );
        expectPhraseOnSingleLine(tester, badgeFinder, '部分授权');

        final titleRect = tester.getRect(titleFinder);
        final badgeRect = tester.getRect(badgeFinder);
        expect(titleRect.right, lessThanOrEqualTo(vp.size.width));
        expect(badgeRect.right, lessThanOrEqualTo(vp.size.width));
        final sideBySide = badgeRect.left >= titleRect.right - 0.5;
        final wrappedBelow = badgeRect.top >= titleRect.bottom - 0.5;
        expect(sideBySide || wrappedBelow, isTrue);
      }
    },
  );

  testWidgets(
    'HomeScreen partial health hint avoids orphaned char at 360dp@1.3x while keeping normal screen copy and tap action',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // Standard viewport keeps exact single-line copy for existing tests.
      await tester.binding.setSurfaceSize(const Size(411, 915));
      final normalHealth = _FakeHealthConnectService(
        granted: true,
        grantedAll: false,
        snapshot: const HealthSnapshot(stepsToday: 5100, updatedAtMs: 2000),
      );
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('home_partial_normal'),
          theme: AppTheme.dark,
          home: HomeScreen(
            date: DateTime(2026, 12, 20),
            environmentService: _FakeEnvironmentService(),
            healthService: normalHealth,
            autoCheckUpdate: false,
            embeddedInShell: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final normalHint = find.text('已开启部分健康权限 · 补充授权');
      expect(normalHint, findsOneWidget);
      expectPhraseOnSingleLine(tester, normalHint, '已开启部分健康权限 · 补充授权');

      // Narrow and 1.3x viewports wrap semantically without stranding "权" and
      // preserve the tap-to-authorize action.
      for (final vp in const [
        (size: Size(360, 800), scale: 1.3, embedded: true),
        (size: Size(360, 800), scale: 1.3, embedded: false),
        (size: Size(412, 915), scale: 1.3, embedded: false),
      ]) {
        await tester.binding.setSurfaceSize(vp.size);
        final healthService = _FakeHealthConnectService(
          granted: true,
          grantedAll: false,
          snapshot: const HealthSnapshot(stepsToday: 5100, updatedAtMs: 2000),
        );
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(
              'home_partial_${vp.size.width}_${vp.scale}_${vp.embedded}',
            ),
            theme: AppTheme.dark,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(vp.scale)),
              child: child!,
            ),
            home: HomeScreen(
              date: DateTime(2026, 12, 20),
              environmentService: _FakeEnvironmentService(),
              healthService: healthService,
              autoCheckUpdate: false,
              embeddedInShell: vp.embedded,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final hintFinder = find.textContaining('补充授权');
        expect(hintFinder, findsOneWidget);
        final hintText = tester.widget<Text>(hintFinder).data!;
        expect(hintText, contains('健康'));
        expect(hintText, contains('补充授权'));
        for (final line in hintText.split('\n')) {
          expectPhraseOnSingleLine(tester, hintFinder, line);
        }

        await tester.ensureVisible(hintFinder);
        await tester.tap(hintFinder);
        await tester.pumpAndSettle();
        expect(healthService.requestCalls, 1);
      }
    },
  );
}
