import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/set_timer.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  const sound = MethodChannel('ai.suilian.suilian_ai/rest_timer');
  const notification = MethodChannel(
    'ai.suilian.suilian_ai/workout_notification',
  );
  final toggle = find.byKey(const ValueKey('set_timer_toggle'));
  final log = find.byKey(const ValueKey('complete_set_button'));
  final alarmTimes = <int>[];
  final notices = <Map>[];
  final coordinator = ActiveWorkoutCoordinator.instance;
  late FitRelayStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    coordinator.resetForTest();
    store = FitRelayStore();
    alarmTimes.clear();
    notices.clear();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(sound, (call) async {
      if (call.method == 'playCompletionSound') {
        alarmTimes.add((call.arguments as Map)['deadline_ms'] as int);
      }
      return null;
    });
    messenger.setMockMethodCallHandler(notification, (call) async {
      if (call.method == 'updateWorkoutNotification') {
        notices.add(call.arguments as Map);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(notification, null);
      messenger.setMockMethodCallHandler(sound, null);
      coordinator.resetForTest();
    });
  });

  Future<void> open(
    WidgetTester tester, {
    String slug = 'ex_stationary_bike_run_v_3',
    String? blockType,
    int seconds = 90,
    String? courseNote,
    int sets = 1,
    int rest = 0,
    double load = 0,
    bool extra = false,
    ActiveWorkoutSession? resume,
    Size size = const Size(390, 844),
    double scale = 1,
    bool reduced = false,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final plan =
        resume?.plan ??
        WorkoutPlan.fromJson({
          'title': '计时训练',
          'exercises': [
            <String, dynamic>{
              'item_id': 'timed',
              if (courseNote != null) ...{
                'cue': courseNote,
                'cue_is_course_note': true,
              },
              'exercise_slug': slug,
              'block_type': ?blockType,
              'sets': sets,
              'rest_seconds': rest,
              'target_duration_seconds': seconds,
              if (load > 0) 'suggested_load_kg': load,
            },
            if (extra)
              <String, dynamic>{
                'item_id': 'move',
                'exercise_slug': 'leg_press',
                'sets': 2,
                'rest_seconds': 15,
                'suggested_load_kg': 30,
              },
          ],
        });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduced,
            textScaler: TextScaler.linear(scale),
          ),
          child: child!,
        ),
        home: WorkoutScreen(
          key: UniqueKey(),
          plan: plan,
          store: store,
          resumeSession: resume,
          apiClient: ApiClient(
            baseUrl: 'https://offline.fitrelay.test',
            store: store,
            client: MockClient((_) async => http.Response('{}', 503)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.tap(target);
    await t.pump();
  }

  testWidgets(
    'swipe timer before start, lock duration during a set and retain it on unfolding',
    (t) async {
      await open(t, seconds: 600, extra: true);
      final ring = find.byKey(const ValueKey('set_timer_dial'));
      await t.drag(ring, const Offset(-50, 0));
      await t.pumpAndSettle();
      expect(find.text('08:00'), findsOneWidget);
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 2));
      await t.binding.setSurfaceSize(const Size(816, 784));
      await t.pump(const Duration(milliseconds: 450));
      expect(find.byKey(const ValueKey('workout_wide_layout')), findsOneWidget);
      expect(find.text('暂停计时'), findsOneWidget);
      await t.drag(ring, const Offset(75, 0));
      await t.pump(const Duration(milliseconds: 450));
      final saved = (await store.loadActiveSession())!;
      expect(saved.plan.exercises.first.targetDurationSeconds, 480);
      expect(saved.currentExerciseIndex, 0);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'imported hold notes appear on a plan and during a short-screen timer',
    (tester) async {
      final plan = WorkoutPlan.fromJson({
        'title': '周四课堂',
        'source': 'course_pack',
        'exercises': [
          {
            'item_id': 'timed',
            'exercise_slug': 'custom_bridge',
            'name': '侧桥',
            'sets': 3,
            'target_duration_seconds': 35,
            'cue': '左右各 3 组',
            'cue_is_course_note': true,
            'custom_muscle': '核心',
          },
        ],
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: PlanScreen(plan: plan, store: store),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('左右各 3 组'), findsOneWidget);
      await open(
        tester,
        slug: 'custom_bridge',
        seconds: 35,
        sets: 3,
        blockType: 'strength',
        courseNote: '左右各 3 组',
        size: const Size(334, 580),
        scale: 1.4,
      );
      expect(find.text('左右各 3 组'), findsOneWidget);
      await tap(tester, toggle);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('暂停计时'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'rest picker keeps custom values and permits no rest on small screens',
    (tester) async {
      await open(
        tester,
        slug: 'ex_weighted_front_plank',
        seconds: 35,
        sets: 2,
        rest: 360,
        size: const Size(360, 650),
        scale: 1.3,
      );
      await tap(tester, find.byKey(const ValueKey('workout_adjust_button')));
      await tester.pumpAndSettle();
      await tap(tester, find.text('休息 360 秒'));
      await tester.pumpAndSettle();
      expect(find.text('15 秒'), findsOneWidget);
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '360 秒'))
            .selected,
        isTrue,
      );
      await tap(tester, find.text('0 秒'));
      await tester.pumpAndSettle();
      expect((await store.loadActiveSession())!.perExerciseRestSeconds[0], 0);
      expect(
        (await store.loadExercisePresets())['ex_weighted_front_plank']
            ?.restSeconds,
        0,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('quick swap badges agree with machine labels in the library', () {
    const pool = {'ex_stationary_bike_walk', 'ex_run_equipment'};
    final candidates = const LocalWorkoutPlanner().pickQuickSwapCandidates(
      current: WorkoutExercise.fromJson({
        'exercise_slug': 'ex_stationary_bike_run_v_3',
        'block_type': 'cardio',
      }),
      excludeSlugs: {
        for (final entry in exerciseCatalog)
          if (!pool.contains(entry.slug)) entry.slug,
      },
    );
    expect(candidates.map((c) => c.entry.slug), unorderedEquals(pool));
    expect(candidates.first.badge, '最贴合');
    expect(candidates.last.badge, '有氧器械');
  });

  for (final inWorkout in [false, true]) {
    testWidgets(
      'quick swap labels a treadmill as cardio equipment (workout: $inWorkout)',
      (t) async {
        await store.toggleFrequentExercise('ex_run_equipment');
        if (inWorkout) {
          await open(t);
          await tap(t, find.text('换动作'));
        } else {
          final plan = WorkoutPlan.fromJson({
            'title': '有氧训练',
            'exercises': [
              {
                'exercise_slug': 'ex_stationary_bike_run_v_3',
                'block_type': 'cardio',
                'sets': 1,
              },
            ],
          });
          await t.pumpWidget(
            MaterialApp(
              theme: AppTheme.light,
              home: PlanScreen(plan: plan, store: store),
            ),
          );
          await t.pumpAndSettle();
          await tap(t, find.byIcon(Icons.more_horiz_rounded));
          await t.pumpAndSettle();
          await tap(t, find.text('替换动作'));
        }
        await t.pumpAndSettle();
        final treadmill = find
            .ancestor(of: find.text('跑步机跑步'), matching: find.byType(Column))
            .first;
        expect(
          find.descendant(of: treadmill, matching: find.text('有氧器械 · 有氧')),
          findsOneWidget,
        );
        await t.pumpWidget(const SizedBox());
        await t.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'cycling preserves 90 seconds and fractional pauses, emits one cue and waits to log',
    (t) async {
      await open(t);
      expect(find.text('01:30'), findsOneWidget);
      await tap(t, toggle);
      expect(notices.last['timed_label'], '目标 1 分 30 秒');
      expect(notices.last['set_ends_at_ms'], isNotNull);
      await t.pump(const Duration(milliseconds: 3150));
      expect(find.text('01:27'), findsOneWidget);
      await tap(t, toggle);
      expect(notices.last['set_ends_at_ms'], isNull);
      expect(notices.last['timed_status'], '计时暂停');
      expect(notices.last['timed_label'], '剩余 1 分 27 秒');
      await t.pump(const Duration(minutes: 3));
      expect(find.text('01:27'), findsOneWidget);
      expect(alarmTimes, isEmpty);
      await tap(t, toggle);
      final deadline = notices.last['set_ends_at_ms'];
      await t.pump(const Duration(milliseconds: 86849));
      expect(find.text('00:01'), findsOneWidget);
      expect(alarmTimes, isEmpty);
      await t.pump(const Duration(milliseconds: 1));
      expect(find.text('目标达成'), findsOneWidget);
      await t.pump(const Duration(seconds: 4));
      expect(alarmTimes, [deadline]);
      expect(notices.last['timed_status'], '目标达成');
      expect(notices.last['timed_label'], '待记录 · 1 分 30 秒');
      expect(notices.last['set_ends_at_ms'], isNull);
      final saved = (await store.loadActiveSession())!;
      expect(saved.completedSetLogs, isEmpty);
      expect(saved.setTimer!.elapsedMs, 90000);
      expect(saved.setTimer!.isRunning, isFalse);
      await tap(t, log);
      await t.pumpAndSettle();
      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.completedSets, 1);
      expect(summary.setLogs.single.durationSeconds, 90);
      expect(summary.performedExercises.single.targetDurationSeconds, 90);
      expect(find.textContaining('0 kg ×'), findsNothing);
    },
  );

  testWidgets(
    'running can finish early without counting paused or dialog time',
    (t) async {
      await open(t, slug: 'ex_run', seconds: 600);
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 19));
      final early = find.byKey(const ValueKey('set_timer_log_elapsed'));
      await tap(t, early);
      await t.pumpAndSettle();
      expect(find.textContaining('已练 19 秒'), findsOneWidget);
      await t.pump(const Duration(seconds: 5));
      await tap(t, find.text('继续计时').last);
      await t.pump(const Duration(seconds: 3));
      await tap(t, early);
      await t.pumpAndSettle();
      await tap(t, find.text('确认记录'));
      await t.pumpAndSettle();
      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.setLogs.single.durationSeconds, 22);
      expect(summary.cardioMinutes, 0);
      expect(summary.performedExercises.single.targetDurationSeconds, 22);
      expect(alarmTimes, isEmpty);
    },
  );

  testWidgets(
    'positive explicit duration supports non-cardio holds without adding cardio minutes',
    (t) async {
      await open(t, slug: 'ex_weighted_front_plank', seconds: 45);
      expect(find.text('00:45'), findsOneWidget);
      await tap(t, log);
      await t.pumpAndSettle();
      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.cardioMinutes, 0);
      expect(summary.setLogs.single.durationSeconds, 45);
      expect(summary.performedExercises.single.targetDurationSeconds, 45);
    },
  );

  testWidgets('pause, cancel and reset do not leave a pending chime', (
    t,
  ) async {
    await open(t, seconds: 12);
    await tap(t, toggle);
    await t.pump(const Duration(seconds: 3));
    await tap(t, toggle);
    await tap(t, find.text('重新计时'));
    await t.pumpAndSettle();
    await tap(t, find.text('取消'));
    await t.pumpAndSettle();
    expect(find.text('00:09'), findsOneWidget);
    await tap(t, find.text('重新计时'));
    await t.pumpAndSettle();
    await tap(t, find.text('确认重置'));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 20));
    expect(find.text('00:12'), findsOneWidget);
    expect((await store.loadActiveSession())!.setTimer, isNull);
    expect(alarmTimes, isEmpty);
  });

  testWidgets('rest preview keeps timed load and seconds together at 2x', (
    t,
  ) async {
    await open(
      t,
      slug: 'ex_weighted_front_plank',
      seconds: 45,
      load: 2.5,
      sets: 2,
      rest: 15,
      size: const Size(320, 568),
      scale: 2,
    );
    await tap(t, log);
    await t.pump(const Duration(milliseconds: 500));
    final next = find.byKey(const Key('rest_next_metrics'));
    expect(t.widget<Text>(next).data, '2.5 kg × 45 秒');
    expect(t.getRect(next).right, lessThanOrEqualTo(320));
    expect(t.getRect(next).bottom, lessThanOrEqualTo(568));
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'two timed sets advance exactly once on rest and both contribute to summary',
    (t) async {
      await open(t, seconds: 60, sets: 2, rest: 15);
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 61));
      await t.pump(const Duration(milliseconds: 400));
      await tap(t, log);
      await t.pump(const Duration(milliseconds: 400));
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsOneWidget,
      );
      expect(
        t.widget<Text>(find.byKey(const Key('rest_next_metrics'))).data,
        '1 分钟',
      );
      expect(notices.last['rest_ends_at_ms'], isNotNull);
      expect(notices.last['set_ends_at_ms'], isNull);
      await t.pump(const Duration(seconds: 15));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('第 2 组 · 开始'), findsOneWidget);
      expect(find.text('开始计时'), findsOneWidget);
      expect(alarmTimes.toSet(), hasLength(2));
      expect((await store.loadActiveSession())!.completedSets, 1);
      await tap(t, log);
      await t.pumpAndSettle();
      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.cardioMinutes, 2);
      expect(summary.completedSets, 2);
      expect(summary.setLogs.map((log) => log.durationSeconds), [60, 60]);
    },
  );

  testWidgets('minimize, reopen and restart respect the original deadline', (
    t,
  ) async {
    await open(t, seconds: 30);
    await tap(t, toggle);
    final end = notices.last['set_ends_at_ms'];
    await t.pump(const Duration(seconds: 4));
    await tap(t, find.byTooltip('收起训练'));
    await t.pump(const Duration(seconds: 2));
    final session = coordinator.minimizedSession!;
    expect(session.setTimer!.endsAtMs, end);
    await t.pumpWidget(const SizedBox());
    await open(t, resume: session);
    expect(find.text('00:24'), findsOneWidget);
    expect(notices.last['set_ends_at_ms'], end);
    await t.pump(const Duration(seconds: 25));
    expect(alarmTimes, [end]);
    await t.pumpWidget(const SizedBox());
    await open(t, resume: session);
    expect(find.text('目标达成'), findsOneWidget);
    expect(alarmTimes, [end]);
    expect((await store.loadActiveSession())!.completedSets, 0);
  });

  testWidgets(
    'switch and replacement cannot discard an active set, wrong slot timer ignored on restore',
    (t) async {
      await open(t, seconds: 75, extra: true);
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 2));
      await t.drag(
        find.byKey(const ValueKey('workout_focus_view')),
        const Offset(-300, 0),
      );
      await t.pumpAndSettle();
      await tap(t, find.text('换动作'));
      await t.pumpAndSettle();
      final session = (await store.loadActiveSession())!;
      expect(session.setTimer!.itemId, 'timed');
      expect(session.currentExerciseIndex, 0);
      await t.pumpWidget(const SizedBox());
      await open(
        t,
        resume: session.copyWith(
          setTimer: SetTimer(
            itemId: 'another',
            setIndex: 1,
            targetSeconds: 75,
          ).start(1234),
        ),
      );
      expect(find.text('01:15'), findsOneWidget);
      expect((await store.loadActiveSession())!.setTimer, isNull);
    },
  );

  testWidgets(
    'an old timer cannot chime or write a new session after switching accounts',
    (t) async {
      await open(t, seconds: 5);
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 1));
      await AccountPreferences.activateForLogin(
        await SharedPreferences.getInstance(),
        origin: 'https://fixture.test',
        apiKey: 'timer-account-2',
      );
      final count = notices.length;
      await t.pump(const Duration(seconds: 10));
      expect(alarmTimes, isEmpty);
      expect(notices.length, count);
      expect(await store.loadActiveSession(), isNull);
    },
  );

  for (final scale in [1.0, 1.5, 2.0]) {
    testWidgets(
      '320dp at ${scale}x reduced motion can start and pause without overflow',
      (t) async {
        await open(
          t,
          size: const Size(320, 568),
          scale: scale,
          seconds: 10800,
          reduced: true,
        );
        expect(find.text('180:00'), findsOneWidget);
        await tap(t, toggle);
        await t.pump(const Duration(seconds: 2));
        expect(find.text('179:58'), findsOneWidget);
        await tap(t, toggle);
        expect(find.text('已暂停'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'minute and second inputs reject invalid values and round-trip through course history',
    (t) async {
      await open(t, slug: 'ex_run', seconds: 123);
      await tap(t, find.byKey(const ValueKey('set_timer_dial')));
      await t.pumpAndSettle();
      final minutes = find.byKey(const ValueKey('duration_minutes'));
      final seconds = find.byKey(const ValueKey('duration_seconds'));
      final ok = find.widgetWithText(FilledButton, '确定');
      for (final (min, sec) in [('0', '0'), ('1', '60'), ('180', '1')]) {
        await t.enterText(minutes, min);
        await t.enterText(seconds, sec);
        await tap(t, ok);
        expect(find.textContaining('秒数需小于'), findsOneWidget);
      }
      await t.enterText(minutes, '0');
      await t.enterText(seconds, '47');
      await tap(t, ok);
      await t.pumpAndSettle();
      expect(find.text('00:47'), findsOneWidget);
      await tap(t, log);
      await t.pumpAndSettle();
      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.setLogs.single.durationSeconds, 47);
      expect(
        deriveExercisesForCoursePack(
          setLogs: summary.setLogs,
        ).single.targetDurationSeconds,
        47,
      );
    },
  );
  testWidgets(
    'ending a workout asks about active timed work without a duplicate entry',
    (t) async {
      await open(t, seconds: 240);
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 85));
      await tap(t, find.text('结束'));
      await t.pumpAndSettle();
      expect(find.text('记录本组并结束训练？'), findsOneWidget);
      await tap(t, find.text('保存并结束'));
      await t.pumpAndSettle();
      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.completedSets, 1);
      expect(summary.setLogs.single.durationSeconds, 85);
      expect(await store.loadActiveSession(), isNull);
      expect(alarmTimes, isEmpty);
    },
  );
  testWidgets(
    'finish during timed work saves just this set without starting rest',
    (t) async {
      await open(t, seconds: 45, sets: 3, rest: 30, extra: true);
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 12));
      await tap(t, find.text('结束'));
      await t.pumpAndSettle();
      expect(find.textContaining('剩余 4 组'), findsOneWidget);
      await tap(t, find.text('继续计时').last);
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 2));
      await tap(t, find.text('结束'));
      await t.pumpAndSettle();
      await tap(t, find.text('保存并结束'));
      await t.pumpAndSettle();
      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.endedEarly, isTrue);
      expect(summary.completedSets, 1);
      expect(summary.setLogs.single.durationSeconds, 14);
      expect(notices.any((item) => item['rest_ends_at_ms'] != null), isFalse);
      expect(alarmTimes, isEmpty);
    },
  );

  testWidgets(
    'end at zero still requires explicit confirmation, cancel keeps the set',
    (t) async {
      await open(t, seconds: 5);
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 5));
      await tap(t, find.text('结束'));
      await t.pumpAndSettle();
      expect(find.text('记录本组并结束训练？'), findsOneWidget);
      await tap(t, find.text('取消'));
      await t.pumpAndSettle();
      expect(find.text('目标达成'), findsOneWidget);
      expect((await store.loadActiveSession())!.completedSetLogs, isEmpty);
      await tap(t, log);
      await t.pumpAndSettle();
      expect(
        t
            .widget<SummaryScreen>(find.byType(SummaryScreen))
            .setLogs
            .single
            .durationSeconds,
        5,
      );
      expect(alarmTimes, hasLength(1));
    },
  );

  testWidgets(
    'clock rollback retains an accumulated pause when restoring a timer',
    (t) async {
      await open(t, seconds: 80);
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 22));
      await tap(t, toggle);
      final saved = (await store.loadActiveSession())!;
      await open(
        t,
        resume: saved.copyWith(
          setTimer: saved.setTimer!.start(saved.updatedAtMs + 3000),
        ),
      );
      expect(find.text('00:58'), findsOneWidget);
      await t.pump(const Duration(seconds: 3));
      expect(find.text('00:55'), findsOneWidget);
    },
  );
  testWidgets(
    'editing target on narrow display with double font keeps all controls reachable',
    (t) async {
      await open(t, size: const Size(320, 568), scale: 2, reduced: true);
      await tap(t, find.byKey(const ValueKey('set_timer_dial')));
      await t.pumpAndSettle();
      await tap(t, find.text('30 秒'));
      await t.pumpAndSettle();
      expect(find.text('00:30'), findsOneWidget);
    },
  );

  testWidgets(
    'adjust panel shows exact duration for cardio and preserves single-cardio rule',
    (t) async {
      await open(t, seconds: 90, sets: 1, rest: 0, extra: true);
      await tap(t, find.byKey(const ValueKey('workout_adjust_button')));
      await t.pumpAndSettle();
      expect(find.text('时长 1 分 30 秒'), findsOneWidget);
      expect(find.text('时长 2 分钟'), findsNothing);
      expect(find.textContaining('加一组'), findsNothing);
      expect(find.text('− 减一组'), findsNothing);
      expect(find.textContaining('休息 '), findsNothing);

      await tap(t, find.text('时长 1 分 30 秒'));
      await t.pumpAndSettle();
      await tap(t, find.text('30 秒'));
      await t.pumpAndSettle();
      expect(find.text('00:30'), findsOneWidget);

      await tap(t, log);
      await t.pumpAndSettle();
      await tap(t, find.text('全部'));
      await t.pumpAndSettle();
      await tap(t, find.byType(ListTile).first);
      await t.pumpAndSettle();
      expect(find.text('需要加练？点下方「调整」'), findsNothing);

      await tap(t, find.byKey(const ValueKey('workout_adjust_button')));
      await t.pumpAndSettle();
      expect(find.text('本项有氧已完成（30 秒）'), findsOneWidget);
      expect(find.textContaining('加一组'), findsNothing);
      expect(find.text('时长 30 秒'), findsNothing);
      expect(find.text('跳过本动作'), findsNothing);
    },
  );

  testWidgets(
    'non-cardio timed move edits sets, rest and exact duration without cardio copy and protects active timer',
    (t) async {
      await open(
        t,
        slug: 'ex_weighted_front_plank',
        seconds: 90,
        sets: 2,
        rest: 60,
        extra: true,
      );
      expect(find.textContaining('有氧'), findsNothing);

      await tap(t, find.byKey(const ValueKey('workout_adjust_button')));
      await t.pumpAndSettle();
      expect(find.text('时长 1 分 30 秒'), findsOneWidget);
      expect(find.text('时长 2 分钟'), findsNothing);
      expect(find.text('＋ 加一组（现 2 组）'), findsOneWidget);
      expect(find.text('− 减一组'), findsOneWidget);
      expect(find.text('休息 60 秒'), findsOneWidget);
      expect(find.textContaining('有氧'), findsNothing);

      await tap(t, find.text('＋ 加一组（现 2 组）'));
      await t.pumpAndSettle();
      expect(find.text('第 1 组 / 共 3 组'), findsOneWidget);

      await tap(t, find.byKey(const ValueKey('workout_adjust_button')));
      await t.pumpAndSettle();
      await tap(t, find.text('− 减一组'));
      await t.pumpAndSettle();
      expect(find.text('第 1 组 / 共 2 组'), findsOneWidget);

      await tap(t, find.byKey(const ValueKey('workout_adjust_button')));
      await t.pumpAndSettle();
      await tap(t, find.text('休息 60 秒'));
      await t.pumpAndSettle();
      await tap(t, find.text('90 秒'));
      await t.pumpAndSettle();
      expect((await store.loadActiveSession())!.perExerciseRestSeconds[0], 90);

      // Active timer cannot be silently discarded via adjust controls.
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 2));
      await tap(t, find.byKey(const ValueKey('workout_adjust_button')));
      expect(find.text('调整训练'), findsNothing);
      expect(find.text('先记录本组，或暂停后重新计时'), findsOneWidget);
      expect((await store.loadActiveSession())!.setTimer, isNotNull);

      await tap(t, toggle);
      await tap(t, find.byKey(const ValueKey('set_timer_reset')));
      await t.pumpAndSettle();
      await tap(t, find.text('确认重置'));
      await t.pumpAndSettle();

      await tap(t, find.byKey(const ValueKey('workout_adjust_button')));
      await t.pumpAndSettle();
      await tap(t, find.text('− 减一组'));
      await t.pumpAndSettle();
      expect(find.text('第 1 组 / 共 1 组'), findsOneWidget);

      await tap(t, log);
      await t.pumpAndSettle();
      await tap(t, find.text('全部'));
      await t.pumpAndSettle();
      await tap(t, find.byType(ListTile).first);
      await t.pumpAndSettle();
      expect(find.text('已完成 · 1 分 30 秒'), findsOneWidget);
      expect(find.text('需要加练？点下方「调整」'), findsOneWidget);
      expect(find.textContaining('有氧'), findsNothing);

      await tap(t, find.byKey(const ValueKey('workout_adjust_button')));
      await t.pumpAndSettle();
      expect(find.text('已完成 1/1 组，可加一组继续'), findsOneWidget);
      expect(find.textContaining('有氧'), findsNothing);
      expect(find.text('＋ 加一组（现 1 组）'), findsOneWidget);
      expect(find.text('− 减一组'), findsNothing);
      expect(find.text('休息 90 秒'), findsNothing);
      expect(find.text('时长 1 分 30 秒'), findsNothing);
      expect(find.text('跳过本动作'), findsNothing);

      await tap(t, find.text('＋ 加一组（现 1 组）'));
      await t.pumpAndSettle();
      expect(find.text('第 2 组 / 共 2 组'), findsOneWidget);
      expect(find.text('01:30'), findsOneWidget);
    },
  );

  testWidgets(
    'completed compound duration renders both numbers in matching style without narrow overflow',
    (t) async {
      await open(
        t,
        slug: 'ex_weighted_front_plank',
        seconds: 10799,
        sets: 1,
        extra: true,
        size: const Size(320, 568),
        scale: 2,
        reduced: true,
      );
      await tap(t, log);
      await t.pumpAndSettle();
      await tap(t, find.text('全部'));
      await t.pumpAndSettle();
      await tap(t, find.byType(ListTile).first);
      await t.pumpAndSettle();

      expect(t.takeException(), isNull);
      final summary = find.byKey(const ValueKey('workout_completed_summary'));
      expect(summary, findsOneWidget);
      final richText = t.widget<Text>(
        find.descendant(
          of: summary,
          matching: find.byWidgetPredicate(
            (w) => w is Text && w.textSpan != null,
          ),
        ),
      );
      final root = richText.textSpan! as TextSpan;
      expect(root.toPlainText(), '179 分 59 秒');
      final spans = root.children!.cast<TextSpan>();
      expect(spans.map((s) => s.text).toList(), ['179', ' 分 ', '59', ' 秒']);
      expect(spans[0].style, equals(spans[2].style));
      expect(spans[1].style, equals(spans[3].style));
      expect(spans[0].style!.fontSize, greaterThan(spans[1].style!.fontSize!));
    },
  );

  testWidgets(
    'rest completion after timed set protects start and direct-log actions for 300ms under reduced motion',
    (t) async {
      await open(
        t,
        slug: 'ex_weighted_front_plank',
        seconds: 60,
        sets: 2,
        rest: 15,
        reduced: true,
      );
      await tap(t, log);
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsOneWidget,
      );

      for (var i = 0; i < 15; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      expect(find.byKey(const ValueKey('workout_focus_view')), findsOneWidget);
      expect(find.text('第 2 组 · 开始'), findsOneWidget);

      await tap(t, log);
      expect((await store.loadActiveSession())!.completedSets, 1);

      await t.pump(const Duration(milliseconds: 150));
      await tap(t, toggle);
      expect((await store.loadActiveSession())!.setTimer, isNull);

      await t.pump(const Duration(milliseconds: 200));
      expect((await store.loadActiveSession())!.completedSets, 1);
      expect((await store.loadActiveSession())!.setTimer, isNull);

      await tap(t, toggle);
      expect((await store.loadActiveSession())!.setTimer, isNotNull);
      expect(find.text('暂停计时'), findsOneWidget);
    },
  );

  testWidgets(
    'non-cardio timed exercise edits weight via input sheet, locks during active timer, and shows weight in completed cap',
    (t) async {
      await open(
        t,
        slug: 'ex_weighted_front_plank',
        seconds: 45,
        sets: 1,
        extra: true,
      );
      final weightButton = find.byKey(
        const ValueKey('set_timer_weight_button'),
      );
      expect(weightButton, findsOneWidget);
      expect(find.text('自重'), findsOneWidget);
      expect(find.textContaining('有氧'), findsNothing);

      // Edit bodyweight -> 12.5 kg via _openWeightInputSheet.
      await tap(t, weightButton);
      await t.pumpAndSettle();
      expect(find.text('设置重量（kg）'), findsOneWidget);
      await t.enterText(
        find.byKey(const ValueKey('direct_weight_input')),
        '12.5',
      );
      await tap(t, find.widgetWithText(FilledButton, '确定'));
      await t.pumpAndSettle();
      expect(find.text('负重 12.5 kg'), findsOneWidget);
      expect(find.text('自重'), findsNothing);
      expect((await store.loadActiveSession())!.perExerciseLoadKg[0], 12.5);

      // Weight chip stays visible but is locked while setTimer is running or paused.
      await tap(t, toggle);
      await t.pump(const Duration(seconds: 2));
      expect(find.text('负重 12.5 kg'), findsOneWidget);
      await tap(t, weightButton);
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('direct_weight_input')), findsNothing);

      await tap(t, toggle);
      await tap(t, weightButton);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('direct_weight_input')), findsNothing);

      // Reset timer unlocks editing again; switch via quick chip and verify bodyweight chip exists.
      await tap(t, find.byKey(const ValueKey('set_timer_reset')));
      await t.pumpAndSettle();
      await tap(t, find.text('确认重置'));
      await t.pumpAndSettle();

      await tap(t, weightButton);
      await t.pumpAndSettle();
      expect(find.widgetWithText(ActionChip, '自重'), findsOneWidget);
      await tap(t, find.widgetWithText(ActionChip, '15 kg'));
      await t.pumpAndSettle();
      expect(find.text('负重 15 kg'), findsOneWidget);

      // Log set, revisit completed slot, and verify both weight and seconds in completed cap.
      await tap(t, log);
      await t.pumpAndSettle();
      await tap(t, find.text('全部'));
      await t.pumpAndSettle();
      expect(find.text('已完成 1 / 1 组 · 15 kg · 45 秒'), findsOneWidget);
      await tap(t, find.byType(ListTile).first);
      await t.pumpAndSettle();

      expect(weightButton, findsNothing);
      expect(
        find.byKey(const ValueKey('workout_completed_summary')),
        findsOneWidget,
      );
      expect(find.text('已完成 · 15 kg · 45 秒'), findsOneWidget);
      expect(find.text('15 kg × 45 秒', findRichText: true), findsOneWidget);
      expect(find.textContaining('有氧'), findsNothing);

      // Finish early and confirm weight and duration persist without adding cardio minutes.
      await tap(t, find.text('结束'));
      await t.pumpAndSettle();
      await tap(t, find.text('保存并结束'));
      await t.pumpAndSettle();
      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.cardioMinutes, 0);
      expect(summary.setLogs.single.loadKg, 15);
      expect(summary.setLogs.single.durationSeconds, 45);
      expect(summary.performedExercises.single.loadKg, 15);
      expect(summary.performedExercises.single.targetDurationSeconds, 45);
      expect(
        (await store.loadExercisePresets())['ex_weighted_front_plank']?.loadKg,
        15,
      );
    },
  );

  testWidgets(
    'cardio timer omits weight chip and weighted timed move fits 320dp at 2x reduced motion',
    (t) async {
      await open(
        t,
        slug: 'ex_stationary_bike_run_v_3',
        seconds: 90,
        size: const Size(320, 568),
        scale: 2,
        reduced: true,
      );
      expect(
        find.byKey(const ValueKey('set_timer_weight_button')),
        findsNothing,
      );

      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await open(
        t,
        slug: 'ex_weighted_front_plank',
        seconds: 10799,
        load: 22.5,
        sets: 1,
        extra: true,
        size: const Size(320, 568),
        scale: 2,
        reduced: true,
      );
      expect(t.takeException(), isNull);
      expect(find.text('负重 22.5 kg'), findsOneWidget);
      expect(find.text('179:59'), findsOneWidget);

      await tap(t, log);
      await t.pumpAndSettle();
      await tap(t, find.text('全部'));
      await t.pumpAndSettle();
      await tap(t, find.byType(ListTile).first);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(
        find.text('22.5 kg × 179 分 59 秒', findRichText: true),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'plan row and editor show weight and exact seconds for non-cardio timed move on 320dp 2x reduced motion',
    (t) async {
      await t.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => t.binding.setSurfaceSize(null));

      const plan = WorkoutPlan(
        id: 'plan_timed_weighted',
        title: '核心力量 + 有氧',
        goalSummary: '',
        coachMessage: '',
        estimatedMinutes: 30,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            itemId: 'plank_1',
            slug: 'ex_weighted_front_plank',
            name: '负重平板支撑',
            blockType: 'strength',
            sets: 3,
            repsMin: 12,
            repsMax: 12,
            targetDurationSeconds: 45,
            restSeconds: 60,
            loadKg: 10,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'leg_1',
            slug: 'leg_press',
            name: '腿举',
            blockType: 'strength',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 50,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'cardio_1',
            slug: 'incline_treadmill_walk',
            name: '跑步机快走',
            blockType: 'cardio',
            sets: 1,
            repsMin: 15,
            repsMax: 15,
            targetDurationSeconds: 900,
            restSeconds: 0,
            loadKg: 0,
            cue: '',
          ),
        ],
      );

      final api = ApiClient(
        baseUrl: 'https://offline.fitrelay.test',
        store: store,
        client: MockClient((_) async => http.Response('{}', 503)),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: true,
              textScaler: const TextScaler.linear(2),
            ),
            child: child!,
          ),
          home: PlanScreen(plan: plan, store: store, apiClient: api),
        ),
      );
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);

      // Plan rows render seconds + weight for timed strength and keep normal/cardio rows intact.
      expect(find.text('3 组 × 45 秒 · 10 kg · 计时'), findsOneWidget);
      expect(find.text('4 组 × 10–12 次 · 50 kg · 休 90 秒'), findsOneWidget);
      expect(find.text('15 分钟 · 稳态有氧'), findsOneWidget);

      // Edit timed non-cardio move: sets, load, and exact seconds via shared duration_sheet.
      await tap(t, find.text('3 组 × 45 秒 · 10 kg · 计时'));
      await t.pumpAndSettle();
      await tap(t, find.text('调整时长、重量或组数'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('训练组数'), findsOneWidget);
      expect(find.text('目标时长'), findsOneWidget);
      expect(find.text('建议重量'), findsOneWidget);
      expect(find.textContaining('次数'), findsNothing);

      await tap(t, find.byTooltip('增加训练组数'));
      await tap(t, find.byTooltip('增加建议重量'));
      await tap(t, find.byKey(const ValueKey('plan_duration_picker_button')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('duration_minutes')), '1');
      await t.enterText(find.byKey(const ValueKey('duration_seconds')), '25');
      await tap(t, find.widgetWithText(FilledButton, '确定'));
      await t.pumpAndSettle();
      expect(find.text('1 分 25 秒'), findsOneWidget);

      await tap(t, find.text('保存调整'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('4 组 × 1 分 25 秒 · 12.5 kg · 计时'), findsOneWidget);

      // Cardio row editor still uses minutes stepper without regressing.
      await tap(t, find.text('15 分钟 · 稳态有氧'));
      await t.pumpAndSettle();
      await tap(t, find.text('调整时长'));
      await t.pumpAndSettle();
      expect(find.text('训练时长'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('plan_duration_picker_button')),
        findsOneWidget,
      );
      await tap(t, find.byTooltip('增加训练时长'));
      await tap(t, find.text('保存调整'));
      await t.pumpAndSettle();
      expect(find.text('16 分钟 · 稳态有氧'), findsOneWidget);

      // Exact seconds must survive the minute-based compatibility field and a second save.
      await tap(t, find.text('16 分钟 · 稳态有氧'));
      await t.pumpAndSettle();
      await tap(t, find.text('调整时长'));
      await t.pumpAndSettle();
      await tap(t, find.byKey(const ValueKey('plan_duration_picker_button')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('duration_minutes')), '0');
      await t.enterText(find.byKey(const ValueKey('duration_seconds')), '35');
      await tap(t, find.widgetWithText(FilledButton, '确定'));
      await t.pumpAndSettle();
      await tap(t, find.text('保存调整'));
      await t.pumpAndSettle();
      await tap(t, find.text('35 秒 · 稳态有氧'));
      await t.pumpAndSettle();
      await tap(t, find.text('调整时长'));
      await t.pumpAndSettle();
      expect(find.text('35 秒'), findsOneWidget);
      await tap(t, find.text('保存调整'));
      await t.pumpAndSettle();

      // Start workout and verify itemIds, classification, and exact duration are preserved.
      await tap(t, find.byKey(const ValueKey('plan_slide_start_button')));
      await t.pumpAndSettle();
      final startedPlan = t
          .widget<WorkoutScreen>(find.byType(WorkoutScreen))
          .plan;
      final editedPlank = startedPlan.exercises.first;
      expect(editedPlank.itemId, 'plank_1');
      expect(editedPlank.blockType, 'strength');
      expect(editedPlank.isCardio, isFalse);
      expect(editedPlank.isTimed, isTrue);
      expect(editedPlank.sets, 4);
      expect(editedPlank.loadKg, 12.5);
      expect(editedPlank.targetDurationSeconds, 85);
      expect(editedPlank.repsMin, 12);
      expect(editedPlank.repsMax, 12);
      expect(startedPlan.exercises[2].itemId, 'cardio_1');
      expect(startedPlan.exercises[2].isCardio, isTrue);
      expect(startedPlan.exercises[2].targetDurationSeconds, 35);
      expect(find.text('01:25'), findsOneWidget);
      expect(find.text('负重 12.5 kg'), findsOneWidget);
    },
  );

  for (final sourceSlug in [
    'ex_stationary_bike_run_v_3',
    'custom_rowing_interval',
  ]) {
    testWidgets(
      'replacing a partially logged multi-set cardio slot keeps its minutes after restoring $sourceSlug',
      (t) async {
        await open(
          t,
          slug: sourceSlug,
          blockType: 'cardio',
          seconds: 600,
          sets: 2,
          rest: 0,
        );
        await tap(t, log);
        await t.pumpAndSettle();
        final before = (await store.loadActiveSession())!;
        expect(before.completedSets, 1);
        expect(before.completedSetLogs.single.durationSeconds, 600);

        // Simulate slot 0 replaced with strength and slot 1 as timed non-cardio strength.
        final replacedPlan = before.plan.copyWith(
          exercises: const [
            WorkoutExercise(
              itemId: 'timed',
              slug: 'leg_press',
              name: '腿举',
              blockType: 'strength',
              sets: 1,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 0,
              loadKg: 40,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'plank_timed',
              slug: 'ex_weighted_front_plank',
              name: '负重平板支撑',
              blockType: 'strength',
              sets: 1,
              repsMin: 12,
              repsMax: 12,
              targetDurationSeconds: 180,
              restSeconds: 0,
              loadKg: 10,
              cue: '',
            ),
          ],
        );
        final replaced = before.copyWith(
          plan: replacedPlan,
          currentExerciseIndex: 0,
          perExerciseSetIndex: const {0: 1, 1: 1},
          completedSetsBySlot: const {},
          lastLogIndexBySlot: const {},
          perExerciseLoadKg: const {0: 40, 1: 10},
          perExerciseReps: const {0: 12, 1: 3},
          perExerciseRestSeconds: const {0: 0, 1: 0},
          skippedExerciseIndices: const [],
        );
        await store.saveActiveSession(replaced);

        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
        await open(t, resume: (await store.loadActiveSession())!);
        await tap(t, log);
        await t.pump(const Duration(milliseconds: 500));
        await t.pumpAndSettle();
        await tap(t, log);
        await t.pumpAndSettle();

        final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
        expect(summary.completedSets, 3);
        expect(summary.cardioMinutes, 10);
        expect(summary.setLogs.map((row) => row.exerciseSlug).toList(), [
          sourceSlug,
          'leg_press',
          'ex_weighted_front_plank',
        ]);
      },
    );
  }

  testWidgets(
    'cardioMinutes combines explicit non-catalog cardio slugs and replaced catalog cardio logs without counting timed strength',
    (t) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final session = ActiveWorkoutSession(
        sessionId: 'sess_mixed_cardio_replaced',
        plan: const WorkoutPlan(
          id: 'plan_mixed_cardio',
          title: '混合训练',
          goalSummary: '',
          coachMessage: '',
          estimatedMinutes: 20,
          source: 'local_fallback',
          exercises: [
            WorkoutExercise(
              itemId: 'custom_cardio',
              slug: 'custom_rowing_interval',
              name: '自定义划船',
              blockType: 'cardio',
              sets: 1,
              repsMin: 5,
              repsMax: 5,
              targetDurationSeconds: 300,
              restSeconds: 0,
              loadKg: 0,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'timed_plank',
              slug: 'ex_weighted_front_plank',
              name: '负重平板支撑',
              blockType: 'strength',
              sets: 1,
              repsMin: 12,
              repsMax: 12,
              targetDurationSeconds: 180,
              restSeconds: 0,
              loadKg: 10,
              cue: '',
            ),
          ],
        ),
        startedAtMs: now - 600000,
        currentExerciseIndex: 0,
        perExerciseSetIndex: const {0: 1, 1: 1},
        completedSetsBySlot: const {},
        lastLogIndexBySlot: const {},
        perExerciseLoadKg: const {0: 0, 1: 10},
        perExerciseReps: const {0: 5, 1: 3},
        perExerciseRestSeconds: const {0: 0, 1: 0},
        completedSetLogs: [
          CompletedSetLog(
            exerciseSlug: 'ex_stationary_bike_run_v_3',
            exerciseName: '固定单车',
            setIndex: 1,
            loadKg: 0,
            reps: 10,
            durationSeconds: 600,
            completedAtMs: now - 120000,
          ),
        ],
        skippedExerciseIndices: const [],
        updatedAtMs: now,
      );

      await open(t, resume: session);
      await tap(t, log);
      await t.pump(const Duration(milliseconds: 500));
      await t.pumpAndSettle();
      await tap(t, log);
      await t.pumpAndSettle();

      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.completedSets, 3);
      expect(summary.cardioMinutes, 15);
    },
  );

  test(
    'applyTimedStrengthAdjustment clamps values and preserves IDs and non-cardio classification',
    () {
      const original = WorkoutExercise(
        itemId: 'item_plank_keep',
        slug: 'ex_weighted_front_plank',
        name: '负重平板支撑',
        blockType: 'strength',
        sets: 3,
        repsMin: 10,
        repsMax: 12,
        targetDurationSeconds: 45,
        restSeconds: 60,
        loadKg: 10,
        cue: '收紧核心',
      );
      final updated = applyTimedStrengthAdjustment(
        original,
        sets: 10,
        loadKg: 0,
        restSeconds: 5,
        durationSeconds: 99999,
      );
      expect(updated.itemId, 'item_plank_keep');
      expect(updated.blockType, 'strength');
      expect(updated.isCardio, isFalse);
      expect(updated.isTimed, isTrue);
      expect(updated.sets, 8);
      expect(updated.loadKg, 0);
      expect(updated.loadBasis, 'explore');
      expect(updated.restSeconds, 5);
      expect(updated.targetDurationSeconds, SetTimer.maxTargetSeconds);
      expect(updated.repsMin, 10);
      expect(updated.repsMax, 12);
    },
  );
}
