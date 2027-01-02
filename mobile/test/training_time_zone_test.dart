import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/account/account_screen.dart';
import 'package:suilian_ai/features/history/history_overview.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/onboarding/onboarding_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/training_time_zone.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/health_connect_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/training_time_zone_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/training_time_zone_picker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const system = TrainingTimeZone.system();
  final shanghai = TrainingTimeZone.fromId('Asia/Shanghai');
  final la = TrainingTimeZone.fromId('America/Los_Angeles');
  final ny = TrainingTimeZone.fromId('America/New_York');
  final moment = DateTime.utc(2027, 1, 2, 4, 10);
  late FitRelayStore store;

  WorkoutRecord workout(DateTime instant) => WorkoutRecord(
    id: 'r${instant.millisecondsSinceEpoch}',
    planTitle: '背部力量',
    completedAt: instant,
    durationSeconds: 1800,
    completedSets: 3,
    completedSetsByExercise: const {'lat_pulldown': 3},
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = FitRelayStore();
  });

  test(
    'fixed city keeps the instant, negotiates the date line and fractional UTC offsets',
    () {
      expect(
        TrainingTimeZone.identifiers,
        containsAll([
          'Asia/Shanghai',
          'Asia/Kathmandu',
          'Asia/Kuala_Lumpur',
          'UTC',
          'America/New_York',
          'Europe/London',
          'Europe/Amsterdam',
        ]),
      );
      expect(TrainingTimeZone.fromId('unknown'), system);
      expect(TrainingTimeZone.fromId('UTC').id, 'UTC');
      expect(system.at(la.at(moment)), moment.toLocal());
      expect(shanghai.stamp(moment), '2027-01-02');
      expect(la.stamp(moment), '2027-01-01');
      expect(la.at(moment).hour, 20);
      expect(shanghai.at(la.at(moment)).toUtc(), moment);
      final nepal = TrainingTimeZone.fromId('Asia/Kathmandu');
      expect(
        TrainingTimeZone.offsetLabel(nepal.at(moment).timeZoneOffset),
        'UTC+05:45',
      );
      expect(
        TrainingTimeZone.offsetLabel(ny.at(moment).timeZoneOffset),
        'UTC-05:00',
      );
      final last = workout(DateTime.utc(2027, 1, 1, 15, 59));
      expect(last.daysSinceCompletion(moment, zone: shanghai), 1);
      expect(last.daysSinceCompletion(moment, zone: la), 0);
    },
  );

  test(
    'calendar boundaries remain correct through spring, fall and half-hour DST',
    () {
      for (final (zone, instant, minutes) in [
        (ny, DateTime.utc(2026, 3, 8, 12), 23 * 60),
        (ny, DateTime.utc(2026, 11, 1, 12), 25 * 60),
        (
          TrainingTimeZone.fromId('Australia/Lord_Howe'),
          DateTime.utc(2026, 10, 4, 6),
          23 * 60 + 30,
        ),
      ]) {
        final start = zone.midnight(instant);
        final next = zone.midnight(instant, addDays: 1);
        expect(next.difference(start).inMinutes, minutes);
        expect(
          zone.daysSince(start, next.subtract(const Duration(seconds: 1))),
          0,
        );
        expect(zone.daysSince(start, next), 1);
      }
      expect(ny.at(DateTime.utc(2026, 3, 8, 6, 59)).hour, 1);
      expect(ny.at(DateTime.utc(2026, 3, 8, 7)).hour, 3);
    },
  );

  test(
    'a timezone switch cannot affect another account or survive a local data reset',
    () async {
      final prefs = await SharedPreferences.getInstance();
      Future<void> login(String key) async {
        await AccountPreferences.signOut(prefs, clearCredentials: false);
        await AccountPreferences.activateForLogin(
          prefs,
          origin: 'https://api.test',
          apiKey: key,
        );
        store.handleAccountSwitch();
      }

      await login('a');
      final epoch = AccountPreferences.currentEpoch;
      expect(await store.loadTrainingTimeZone(), system);
      expect(await store.saveTrainingTimeZone(la), isTrue);
      expect(await FitRelayStore().loadTrainingTimeZone(), la);
      expect(prefs.getString(AccountPreferences.trainingTimeZoneKey), isNull);
      expect(
        jsonDecode(await store.exportAllAsJson())['training_time_zone'],
        la.id,
      );
      await login('b');
      expect(await store.loadTrainingTimeZone(), system);
      expect(
        await store.saveTrainingTimeZone(ny, expectedEpoch: epoch),
        isFalse,
      );
      expect(await store.saveTrainingTimeZone(shanghai), isTrue);
      await login('a');
      expect(await store.loadTrainingTimeZone(), la);
      await store.clearAllData();
      expect(await store.loadTrainingTimeZone(), system);
      await login('b');
      expect(await store.loadTrainingTimeZone(), shanghai);
      expect(await store.saveTrainingTimeZone(system), isTrue);
      expect(await store.loadTrainingTimeZone(), system);
      await AccountPreferences.signOut(prefs, clearCredentials: false);
      expect(await store.saveTrainingTimeZone(la), isFalse);
    },
  );

  test(
    'today cache is date-bound, historical instants and active workouts stay untouched',
    () async {
      await store.saveTrainingTimeZone(shanghai);
      final plan = buildStarterCoursePacks().first.toWorkoutPlan();
      await store.saveTodayCachedPlan(plan, now: moment);
      await store.saveActiveSession(
        ActiveWorkoutSession(
          sessionId: 'in-progress',
          plan: plan,
          startedAtMs: moment.millisecondsSinceEpoch,
          currentExerciseIndex: 0,
          perExerciseSetIndex: const {0: 1},
          perExerciseLoadKg: const {0: 30},
          perExerciseReps: const {0: 10},
          perExerciseRestSeconds: const {0: 90},
          completedSetLogs: const [],
          skippedExerciseIndices: const [],
          updatedAtMs: moment.millisecondsSinceEpoch,
        ),
      );
      await store.saveCachedCoachGreeting('old', {'greeting': '中午好'});
      expect((await store.loadTodayCachedPlan(now: moment))?.id, plan.id);
      await store.saveTrainingTimeZone(la);
      expect(await store.loadTodayCachedPlan(now: moment), isNull);
      expect(await store.loadCachedCoachGreeting('old'), isNull);
      expect((await store.loadActiveSession())?.sessionId, 'in-progress');
      await store.saveTrainingTimeZone(shanghai);
      expect((await store.loadTodayCachedPlan(now: moment))?.id, plan.id);
      expect(
        await store.loadTodayCachedPlan(now: DateTime.utc(2027, 1, 2, 16)),
        isNull,
      );
    },
  );

  test(
    'Kimo recalculates the training period from the same workout timestamps',
    () async {
      for (final day in [1, 2, 3]) {
        await store.saveWorkoutAndDeriveStats(
          workout(DateTime.utc(2027, 1, day, 2)),
        );
      }
      final now = DateTime.utc(2027, 1, 3, 3);
      final originals = (await store.loadRecords())
          .map((r) => r.toJson())
          .toList();
      await store.saveTrainingTimeZone(shanghai);
      expect(
        (await store.loadCoachInsights(now: now)).training.join(),
        contains('上午'),
      );
      await store.saveTrainingTimeZone(la);
      expect(
        (await store.loadCoachInsights(now: now)).training.join(),
        contains('晚上'),
      );
      expect(
        (await store.loadRecords()).map((r) => r.toJson()).toList(),
        originals,
      );
    },
  );

  test(
    'plan request uses the OS identifier or the fixed zone and its day count',
    () async {
      const origin = 'https://api.test';
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': origin,
      });
      messenger.setMockMethodCallHandler(
        TrainingTimeZoneService.channel,
        (call) async => 'Pacific/Auckland',
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          TrainingTimeZoneService.channel,
          null,
        ),
      );
      final sent = <Map<String, dynamic>>[];
      final api = ApiClient(
        store: store,
        baseUrl: origin,
        client: MockClient((req) async {
          if (req.url.path == '/v1/coach/plans') sent.add(jsonDecode(req.body));
          return http.Response('{}', 503);
        }),
      );
      await store.saveWorkoutAndDeriveStats(
        workout(DateTime.utc(2027, 1, 1, 15, 59)),
      );
      await withClock(Clock.fixed(moment), () async {
        await api.generatePlanResult('想练背 40 分钟');
        await store.saveTrainingTimeZone(shanghai);
        await api.generatePlanResult('想练背 40 分钟');
        await store.saveTrainingTimeZone(la);
        await api.generatePlanResult('想练背 40 分钟');
      });
      expect(sent.map((e) => e['timezone']), [
        'Pacific/Auckland',
        shanghai.id,
        la.id,
      ]);
      expect(sent[1]['checkin']['days_since_last_workout'], 1);
      expect(sent[2]['checkin']['days_since_last_workout'], 0);
    },
  );

  testWidgets(
    'a non-responsive platform falls back to the offset without blocking plans',
    (tester) async {
      final host = Completer<String>();
      messenger.setMockMethodCallHandler(
        TrainingTimeZoneService.channel,
        (call) => host.future,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          TrainingTimeZoneService.channel,
          null,
        ),
      );
      final pending = TrainingTimeZoneService.identifier(system);
      await tester.pump(const Duration(milliseconds: 300));
      final offset = system.now().timeZoneOffset;
      expect(
        await pending,
        offset == Duration.zero ? 'UTC' : TrainingTimeZone.offsetLabel(offset),
      );
      host.complete('Asia/Shanghai');
      await tester.pump();
    },
  );

  test(
    'an account change during timezone lookup cannot send the old plan request',
    () async {
      final prefs = await SharedPreferences.getInstance();
      const origin = 'https://api.test';
      await prefs.setString(
        'access_token',
        'abcdefghijklmnopqrstuvwxyz1234567890',
      );
      await prefs.setString('access_token_origin', origin);
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'one',
      );
      final started = Completer<void>();
      final lookup = Completer<String>();
      messenger.setMockMethodCallHandler(TrainingTimeZoneService.channel, (
        call,
      ) {
        started.complete();
        return lookup.future;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          TrainingTimeZoneService.channel,
          null,
        ),
      );
      var count = 0;
      final api = ApiClient(
        baseUrl: origin,
        store: store,
        client: MockClient((_) async {
          count++;
          return http.Response('{}', 503);
        }),
      );
      final pending = api.generatePlanResult('肩背 40 分钟');
      await started.future;
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'two',
      );
      lookup.complete('Asia/Shanghai');
      await expectLater(
        pending,
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'code', 409)),
      );
      expect(count, 0);
    },
  );

  test(
    'Health Connect totals belong to one regional midnight, including cached reads',
    () async {
      const channel = MethodChannel('ai.suilian.suilian_ai/health_connect');
      const service = MethodChannelHealthConnectService();
      final reads = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'readRecentSummary') {
          reads.add(call.arguments);
          return {
            'steps_today': 500,
            'updated_at_ms': clock.now().millisecondsSinceEpoch,
          };
        }
        return {
          'status': 'available',
          'granted': true,
          'granted_all': true,
          'granted_permissions': ['READ_STEPS'],
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await withClock(Clock.fixed(moment), () async {
        await store.saveTrainingTimeZone(ny);
        expect((await service.readRecentSummary())?.stepsToday, 500);
        expect((await service.cachedSummary())?.stepsToday, 500);
        await store.saveTrainingTimeZone(shanghai);
        expect(await service.cachedSummary(), isNull);
        await service.readRecentSummary();
        expect(reads, [
          {'day_start_ms': DateTime.utc(2027, 1, 1, 5).millisecondsSinceEpoch},
          {'day_start_ms': DateTime.utc(2027, 1, 1, 16).millisecondsSinceEpoch},
        ]);
      });
      await withClock(Clock.fixed(DateTime.utc(2027, 1, 2, 16)), () async {
        expect(await service.cachedSummary(), isNull);
      });
    },
  );

  testWidgets(
    'welcome offers a nonblocking timezone choice and keeps the seven setup steps',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: OnboardingScreen(onCompleted: () {}, store: store),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('跟随系统'), findsOneWidget);
      await tester.tap(find.text('训练时区'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '北京');
      await tester.pumpAndSettle();
      await tester.tap(find.text('北京 / 上海'));
      await tester.pumpAndSettle();
      expect(find.text('北京 / 上海 · UTC+08:00'), findsOneWidget);
      expect(await store.loadTrainingTimeZone(), shanghai);
      await tester.tap(find.text('开始设置  →'));
      await tester.pumpAndSettle();
      expect(find.text('1 / 7 · 性别'), findsOneWidget);
    },
  );

  testWidgets(
    'settings previews city search, cancel keeps the selection, restore system clears it',
    (tester) async {
      await store.saveTrainingTimeZone(la);
      await tester.binding.setSurfaceSize(const Size(820, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AccountScreen(store: store, onLogout: () async {}),
        ),
      );
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('training_time_zone'));
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
      final search = find.byType(TextField);
      await tester.enterText(search, 'not-a-city');
      await tester.pumpAndSettle();
      expect(find.textContaining('未找到时区'), findsOneWidget);
      await tester.enterText(search, 'UTC+5:45');
      await tester.pumpAndSettle();
      expect(find.textContaining('Asia/Kathmandu'), findsOneWidget);
      await tester.enterText(search, 'new york');
      await tester.pumpAndSettle();
      expect(find.text('纽约'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(await store.loadTrainingTimeZone(), la);
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('zone_system')));
      await tester.pumpAndSettle();
      expect(await store.loadTrainingTimeZone(), system);
      expect(find.textContaining('跟随系统 · '), findsOneWidget);
    },
  );

  testWidgets(
    'narrow screens with large type and a keyboard can still select a region',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.7),
              viewInsets: const EdgeInsets.only(bottom: 270),
            ),
            child: child!,
          ),
          home: Scaffold(body: TrainingTimeZoneSetting(store: store)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('训练时区'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'America/Los_Angeles');
      await tester.pumpAndSettle();
      await tester.tap(find.text('洛杉矶'));
      await tester.pumpAndSettle();
      expect(await store.loadTrainingTimeZone(), la);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'home and review switch dates without changing the stored instant',
    (tester) async {
      await store.saveTrainingTimeZone(shanghai);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: HomeScreen(date: moment, store: store, autoCheckUpdate: false),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.textContaining('1 月 2 日'), findsWidgets);
      await store.saveTrainingTimeZone(la);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.textContaining('1 月 1 日'), findsWidgets);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: SummaryScreen.fromRecord(workout(moment), store: store),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('2027 年 1 月 1 日  /  背部力量'), findsOneWidget);
    },
  );

  testWidgets(
    'the calendar rolls on regional midnight and after a background date change',
    (tester) async {
      await store.saveTrainingTimeZone(la);
      var now = DateTime.utc(2027, 1, 2, 7, 59, 58);
      await withClock(Clock(() => now), () async {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark,
            home: HomeScreen(store: store, autoCheckUpdate: false),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.textContaining('1 月 1 日'), findsWidgets);
        now = now.add(const Duration(seconds: 3));
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.textContaining('1 月 2 日'), findsWidgets);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        now = now.add(const Duration(days: 1));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.textContaining('1 月 3 日'), findsWidgets);
        await tester.pumpWidget(const SizedBox());
      });
    },
  );

  testWidgets('weekly history groups the same two sessions by the local date', (
    tester,
  ) async {
    await withClock(Clock.fixed(moment), () async {
      // Both sessions are on Friday in Los Angeles. In Shanghai the second
      // one is on Saturday, 10 minutes after local midnight.
      final midnight = shanghai.midnight(moment).toUtc();
      final records = [
        workout(midnight.add(const Duration(minutes: 10))),
        workout(midnight.subtract(const Duration(minutes: 10))),
      ];
      for (final (zone, days) in [(shanghai, 2), (la, 1)]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark,
            home: Scaffold(
              body: SingleChildScrollView(
                child: HistoryOverview(
                  zone: zone,
                  records: records,
                  onOpen: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('本周 $days 天'), findsOneWidget);
      }
    });
  });
}
