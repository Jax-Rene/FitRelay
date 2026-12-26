import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/checkin_parser.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

WorkoutPlan _singleStrengthPlan({int restSeconds = 90}) => WorkoutPlan(
  id: 'plan_rest_test',
  title: '休息计时测试计划',
  sessionType: 'upper_body',
  goalSummary: '测试组间休息记忆',
  coachMessage: '控制呼吸',
  estimatedMinutes: 30,
  source: 'local',
  intensityGuidance: '稳定',
  exercises: [
    WorkoutExercise(
      itemId: 'item_1',
      slug: 'machine_chest_press',
      name: '器械推胸',
      blockType: 'strength',
      sets: 4,
      repsMin: 12,
      repsMax: 12,
      restSeconds: restSeconds,
      loadKg: 30,
      cue: '肩胛稳定',
    ),
  ],
);

Future<ActiveWorkoutSession?> _readPersistedActiveSession() async {
  final prefs = await SharedPreferences.getInstance();
  for (final key in prefs.getKeys()) {
    final value = prefs.get(key);
    if (value is String && value.contains('"session_id"')) {
      final decoded = jsonDecode(value);
      if (decoded is Map<String, dynamic> &&
          decoded.containsKey('completed_set_logs') &&
          decoded.containsKey('plan')) {
        return ActiveWorkoutSession.fromJson(decoded);
      }
    }
  }
  return null;
}

void main() {
  const channel = MethodChannel('ai.suilian.suilian_ai/rest_timer');
  const notifChannel = MethodChannel(
    'ai.suilian.suilian_ai/workout_notification',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
  });

  testWidgets(
    'plays alternating tick-tock and final countdown, then auto-advances with single completion chime',
    (tester) async {
      final tickCalls = <Map<Object?, Object?>>[];
      var completionCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'playTickSound') {
          tickCalls.add(call.arguments as Map<Object?, Object?>);
        } else if (call.method == 'playCompletionSound') {
          completionCalls++;
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();

      expect(find.text('0:15'), findsOneWidget);
      expect(tickCalls, isEmpty);

      // Tick from 15 down to 1 (14 ticks).
      for (var i = 0; i < 14; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.text('0:01'), findsOneWidget);
      expect(tickCalls, hasLength(14));
      expect(completionCalls, 0);

      // Verify alternating tick/tock pattern.
      for (var i = 1; i < tickCalls.length; i++) {
        expect(tickCalls[i]['isTock'], isNot(tickCalls[i - 1]['isTock']));
      }
      // Verify last 3 ticks (remaining 3, 2, 1) mark isFinalCountdown = true.
      for (var i = tickCalls.length - 3; i < tickCalls.length; i++) {
        expect(tickCalls[i]['isFinalCountdown'], isTrue);
      }
      // Earlier tick (remaining 4) is not final countdown.
      expect(tickCalls[tickCalls.length - 4]['isFinalCountdown'], isFalse);

      // Tick to 0: completion sound plays once and rest auto-closes into set 2.
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('休息完成 · 点击继续'), findsNothing);
      expect(find.text('第 2 组 · 开始'), findsOneWidget);
      expect(find.text('第 2 组 / 共 4 组'), findsOneWidget);
      expect(find.byKey(const ValueKey('complete_set_button')), findsOneWidget);
      expect(completionCalls, 1);

      // Outgoing rest controls must not respond during the exit transition.
      await tester.pump(const Duration(milliseconds: 50));
      final exitingPlus = find.text('＋15 秒');
      if (exitingPlus.evaluate().isNotEmpty) {
        await tester.tap(exitingPlus, warnIfMissed: false);
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(find.text('第 2 组 · 开始'), findsOneWidget);
      expect(completionCalls, 1);

      final persisted = await _readPersistedActiveSession();
      expect(persisted, isNotNull);
      expect(persisted!.completedSetLogs, hasLength(1));
      expect(persisted.restEndsAtMs, isNull);

      // Brief ready banner dismisses automatically and no extra sounds fire.
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('第 2 组 · 开始'), findsNothing);
      expect(tickCalls, hasLength(14));
      expect(completionCalls, 1);
    },
  );

  testWidgets(
    'mute toggle stops tick-tock audio, persists preference, and keeps completion chime',
    (tester) async {
      var tickCalls = 0;
      var completionCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'playTickSound') {
          tickCalls++;
        } else if (call.method == 'playCompletionSound') {
          completionCalls++;
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      final store = FitRelayStore();
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(
            plan: _singleStrengthPlan(restSeconds: 15),
            store: store,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();

      await tester.pump(const Duration(seconds: 1));
      expect(tickCalls, 1);

      await tester.tap(find.byTooltip('关闭滴答声'));
      await tester.pump();
      expect(await store.loadRestTickSoundEnabled(), isFalse);

      await tester.pump(const Duration(seconds: 3));
      expect(tickCalls, 1);
      expect(completionCalls, 0);

      // Natural rest end still plays completion chime once while muted.
      await tester.pump(const Duration(seconds: 11));
      expect(tickCalls, 1);
      expect(completionCalls, 1);
      expect(find.text('第 2 组 · 开始'), findsOneWidget);
    },
  );

  testWidgets(
    'live rest adjustment in timer sheet updates countdown and remembers preset',
    (tester) async {
      final store = FitRelayStore();
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(
            plan: _singleStrengthPlan(restSeconds: 90),
            store: store,
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();

      await tester.tap(find.text('＋15 秒'));
      await tester.pump();
      expect(find.text('1:45'), findsOneWidget);
      expect(
        (await store.loadExercisePresets())['machine_chest_press']?.restSeconds,
        105,
      );

      await tester.tap(find.text('120s'));
      await tester.pump();
      expect(find.text('2:00'), findsOneWidget);
      expect(find.textContaining('已记住 120 秒'), findsOneWidget);

      final saved = await store.loadExercisePresets();
      expect(saved['machine_chest_press']?.restSeconds, 120);

      // Subsequent plans hydrate remembered restSeconds.
      final hydrated = applyExercisePresetsToPlan(
        _singleStrengthPlan(restSeconds: 60),
        presets: saved,
      );
      expect(hydrated.exercises.first.restSeconds, 120);

      // LocalWorkoutPlanner also respects remembered restSeconds.
      final result = await const LocalWorkoutPlanner().generate(
        WorkoutPlanningContext(
          profile: UserProfile(),
          parsedCheckIn: CheckInParser.parse('今天 45 分钟，想练胸'),
          daysSinceLastWorkout: 2,
          memories: const [],
          capabilities: const {},
          muscleStates: const [],
          exercisePresets: saved,
        ),
      );
      final localPlan = (result as WorkoutPlanResult).plan;
      for (final ex in localPlan.exercises) {
        if (ex.slug == 'machine_chest_press') {
          expect(ex.restSeconds, 120);
        }
      }
    },
  );

  testWidgets(
    'PlanScreen adjustment and ExerciseDetailScreen preset remember rest seconds',
    (tester) async {
      final store = FitRelayStore();
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // 1. PlanScreen adjustment modal saves restSeconds.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PlanScreen(
            plan: _singleStrengthPlan(restSeconds: 90),
            store: store,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('调整器械推胸'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('调整重量或组数'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, '120秒'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存调整'));
      await tester.pumpAndSettle();

      expect(find.text('4 组 × 12 次 · 30 kg · 休 120 秒'), findsOneWidget);
      expect(
        (await store.loadExercisePresets())['machine_chest_press']?.restSeconds,
        120,
      );

      // 2. ExerciseDetailScreen displays remembered restSeconds and resets cleanly.
      final entry = catalogEntryForSlug('machine_chest_press')!;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: ExerciseDetailScreen(entry: entry, store: store),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('休 120 秒'), findsOneWidget);

      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, '150秒'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存设定'));
      await tester.pumpAndSettle();

      expect(find.textContaining('休 150 秒'), findsOneWidget);
      expect(
        (await store.loadExercisePresets())['machine_chest_press']?.restSeconds,
        150,
      );

      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();

      expect(await store.loadExercisePresets(), isEmpty);
      expect(find.text('未设重量 · 4 组 × 12 次'), findsOneWidget);
    },
  );

  testWidgets(
    '320dp double text keeps strength controls, rest and return reachable',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 568));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(2),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> hit(String key) async {
        final finder = find.byKey(ValueKey(key));
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pump();
      }

      await hit('weight_plus_button');
      await hit('reps_plus_button');
      await hit('complete_set_button');
      await tester.pumpAndSettle();
      expect(find.text('滴答'), findsOneWidget);
      await hit('rest_collapse_button');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('collapsed_rest_bar')), findsOneWidget);
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('collapsed_rest_bar')), findsNothing);
      expect(find.text('第 2 组 / 共 4 组'), findsOneWidget);
    },
  );

  testWidgets(
    'Rest timer sheet fits small phone at 1.2x text scale without overflow',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(375, 667));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.2)),
            child: child!,
          ),
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 90)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('complete_set_button')),
      );
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('1:30'), findsOneWidget);
      expect(find.text('休息 · 点击任意处跳过'), findsOneWidget);
      expect(
        tester.getCenter(find.text('−15 秒')).dy,
        tester.getCenter(find.text('＋15 秒')).dy,
      );
    },
  );

  testWidgets(
    'collapsed rest bar auto-closes on natural end without blocking next set',
    (tester) async {
      var completionCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'playCompletionSound') completionCalls++;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('rest_collapse_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('collapsed_rest_bar')), findsOneWidget);
      expect(find.text('休息中 · 0:15'), findsOneWidget);

      // Finish countdown while collapsed.
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(seconds: 1));
      }

      expect(completionCalls, 1);
      expect(find.text('休息完成 · 准备下一组'), findsNothing);
      expect(find.text('第 2 组 · 开始'), findsOneWidget);
      expect(find.text('第 2 组 / 共 4 组'), findsOneWidget);

      // Outgoing collapsed bar controls must ignore taps during exit animation.
      await tester.pump(const Duration(milliseconds: 50));
      final exitingAdd15 = find.text('+15');
      if (exitingAdd15.evaluate().isNotEmpty) {
        await tester.tap(exitingAdd15, warnIfMissed: false);
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byKey(const ValueKey('collapsed_rest_bar')), findsNothing);
      expect(
        find.byKey(const ValueKey('workout_bottom_action_strip')),
        findsOneWidget,
      );
      expect(completionCalls, 1);

      final persisted = await _readPersistedActiveSession();
      expect(persisted, isNotNull);
      expect(persisted!.completedSetLogs, hasLength(1));
      expect(persisted.restEndsAtMs, isNull);

      expect(find.byType(BottomSheet), findsNothing);
      // Ready banner must not block completing the next set immediately.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsOneWidget,
      );
      expect(find.text('下一组 · 第 3 / 4 组'), findsOneWidget);
    },
  );

  testWidgets(
    'two consecutive rest rounds auto-advance cleanly with one chime per round',
    (tester) async {
      var completionCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'playCompletionSound') completionCalls++;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pump();

      // Round 1: complete set 1 -> rest naturally reaches 0 -> ready for set 2.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 15));
      await tester.pump(const Duration(milliseconds: 500));

      expect(completionCalls, 1);
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(find.text('第 2 组 · 开始'), findsOneWidget);
      expect(find.text('第 2 组 / 共 4 组'), findsOneWidget);
      expect(
        (await _readPersistedActiveSession())!.completedSetLogs,
        hasLength(1),
      );

      // Round 2: complete set 2 -> rest naturally reaches 0 -> ready for set 3.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(find.text('下一组 · 第 3 / 4 组'), findsOneWidget);

      await tester.pump(const Duration(seconds: 15));
      await tester.pump(const Duration(milliseconds: 500));

      expect(completionCalls, 2);
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(find.text('第 3 组 · 开始'), findsOneWidget);
      expect(find.text('第 3 组 / 共 4 组'), findsOneWidget);

      // No double jump or auto-logged extra set after waiting further.
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 500));
      expect(completionCalls, 2);
      expect(find.text('第 3 组 / 共 4 组'), findsOneWidget);
      expect(
        (await _readPersistedActiveSession())!.completedSetLogs,
        hasLength(2),
      );
    },
  );

  testWidgets(
    'manual skip from full-screen and collapsed bar plays no completion sound',
    (tester) async {
      var completionCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'playCompletionSound') completionCalls++;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pump();

      // Skip from full-screen rest.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.text('休息 · 点击任意处跳过'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(find.text('第 2 组 / 共 4 组'), findsOneWidget);
      expect(find.text('第 2 组 · 开始'), findsNothing);
      expect(completionCalls, 0);

      // Letting original rest duration pass still produces no completion chime.
      await tester.pump(const Duration(seconds: 20));
      expect(completionCalls, 0);
      expect(
        (await _readPersistedActiveSession())!.completedSetLogs,
        hasLength(1),
      );

      // Skip from collapsed rest bar.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('rest_collapse_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('collapsed_rest_bar')), findsOneWidget);

      await tester.tap(find.text('跳过'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byKey(const ValueKey('collapsed_rest_bar')), findsNothing);
      expect(find.text('第 3 组 / 共 4 组'), findsOneWidget);
      expect(find.text('第 3 组 · 开始'), findsNothing);
      expect(completionCalls, 0);

      await tester.pump(const Duration(seconds: 20));
      expect(completionCalls, 0);
      expect(
        (await _readPersistedActiveSession())!.completedSetLogs,
        hasLength(2),
      );
    },
  );

  testWidgets('skipping rest cannot turn the second tap into a logged set', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
      ),
    );
    await tester.pumpAndSettle();
    final complete = find.byKey(const ValueKey('complete_set_button'));
    await tester.tap(complete);
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('休息 · 点击任意处跳过'));
    await tester.pump();
    await tester.tap(complete);
    await tester.pump();
    expect(find.text('第 2 组 / 共 4 组'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 301));
    await tester.tap(complete);
    await tester.pump();
    expect(
      find.byKey(const ValueKey('workout_rest_fullscreen')),
      findsOneWidget,
    );
  });

  testWidgets('reduced motion switches directly between rest and focus views', (
    tester,
  ) async {
    var completionCalls = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'playCompletionSound') completionCalls++;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );

    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
      ),
    );
    await tester.pump();

    // Entering full-screen rest switches immediately without lingering old view.
    await tester.tap(find.byKey(const ValueKey('complete_set_button')));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('workout_rest_fullscreen')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('workout_focus_view')), findsNothing);

    // Natural end switches immediately to focus view on the exact final tick.
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.byKey(const ValueKey('workout_focus_view')), findsOneWidget);
    expect(find.byKey(const ValueKey('workout_rest_fullscreen')), findsNothing);
    expect(find.text('第 2 组 · 开始'), findsOneWidget);
    expect(completionCalls, 1);

    // Wait past the 300ms post-rest accidental-tap guard before logging set 2.
    await tester.pump(const Duration(milliseconds: 300));

    // Collapsed rest bar also switches directly when animations are disabled.
    await tester.tap(find.byKey(const ValueKey('complete_set_button')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('rest_collapse_button')));
    await tester.pump();
    expect(find.byKey(const ValueKey('collapsed_rest_bar')), findsOneWidget);
    expect(find.byKey(const ValueKey('workout_rest_fullscreen')), findsNothing);

    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.byKey(const ValueKey('collapsed_rest_bar')), findsNothing);
    expect(
      find.byKey(const ValueKey('workout_bottom_action_strip')),
      findsOneWidget,
    );
    expect(find.text('第 3 组 · 开始'), findsOneWidget);
    expect(completionCalls, 2);
  });

  testWidgets(
    'target-time sync corrects timer drift and completes expired rest on resume',
    (tester) async {
      var completionCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'playCompletionSound') completionCalls++;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      var fakeNow = DateTime(2026, 12, 26, 12, 0, 0);
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(
            plan: _singleStrengthPlan(restSeconds: 15),
            now: () => fakeNow,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(find.text('0:15'), findsOneWidget);

      // FakeAsync ticks advance even if wall clock stands still, and resuming must
      // never jump the remaining countdown backwards.
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('0:13'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('0:13'), findsOneWidget);

      // Returning after wall clock advances 6s catches up immediately to 0:09.
      fakeNow = fakeNow.add(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('0:09'), findsOneWidget);
      expect(completionCalls, 0);

      // Re-anchored timer keeps ticking cleanly via FakeAsync.
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('0:08'), findsOneWidget);

      // Periodic tick also catches up against target time if callbacks drift.
      fakeNow = fakeNow.add(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('0:04'), findsOneWidget);

      // Returning after target time expires completes rest once and cleans storage.
      fakeNow = fakeNow.add(const Duration(seconds: 5));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(completionCalls, 1);
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(find.text('第 2 组 · 开始'), findsOneWidget);
      expect((await _readPersistedActiveSession())!.restEndsAtMs, isNull);

      await tester.pump(const Duration(seconds: 5));
      expect(completionCalls, 1);
    },
  );

  testWidgets(
    'resuming a session with expired restEndsAtMs clears stored timestamp without chime',
    (tester) async {
      var completionCalls = 0;
      final notifUpdates = <Map<Object?, Object?>>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'playCompletionSound') completionCalls++;
        return null;
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        notifChannel,
        (call) async {
          if (call.method == 'updateWorkoutNotification') {
            notifUpdates.add(call.arguments as Map<Object?, Object?>);
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          notifChannel,
          null,
        );
      });

      final fakeNow = DateTime(2026, 12, 26, 12, 5, 0);
      final plan = _singleStrengthPlan(restSeconds: 90);
      final expiredSession = ActiveWorkoutSession(
        sessionId: 'sess_expired_rest',
        plan: plan,
        startedAtMs: fakeNow
            .subtract(const Duration(minutes: 3))
            .millisecondsSinceEpoch,
        currentExerciseIndex: 0,
        perExerciseSetIndex: const {0: 2},
        completedSetsBySlot: const {0: 1},
        lastLogIndexBySlot: const {0: 0},
        perExerciseLoadKg: const {0: 30},
        perExerciseReps: const {0: 12},
        perExerciseRestSeconds: const {0: 90},
        completedSetLogs: [
          CompletedSetLog(
            exerciseSlug: 'machine_chest_press',
            exerciseName: '器械推胸',
            setIndex: 1,
            loadKg: 30,
            reps: 12,
            completedAtMs: fakeNow
                .subtract(const Duration(minutes: 2))
                .millisecondsSinceEpoch,
          ),
        ],
        skippedExerciseIndices: const [],
        restEndsAtMs: fakeNow
            .subtract(const Duration(seconds: 5))
            .millisecondsSinceEpoch,
        updatedAtMs: fakeNow
            .subtract(const Duration(seconds: 95))
            .millisecondsSinceEpoch,
      );

      final store = FitRelayStore();
      await store.saveActiveSession(expiredSession);

      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(
            plan: plan,
            resumeSession: expiredSession,
            store: store,
            now: () => fakeNow,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const ValueKey('workout_focus_view')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('collapsed_rest_bar')), findsNothing);
      expect(find.text('第 2 组 / 共 4 组'), findsOneWidget);
      expect(completionCalls, 0);

      final persisted = await _readPersistedActiveSession();
      expect(persisted, isNotNull);
      expect(persisted!.restEndsAtMs, isNull);
      expect(persisted.completedSetLogs, hasLength(1));

      expect(notifUpdates, isNotEmpty);
      expect(notifUpdates.last['rest_ends_at_ms'], isNull);
    },
  );

  testWidgets(
    'rest completion protects newly revealed primary action for 300ms even with reduced motion',
    (tester) async {
      var completionCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'playCompletionSound') completionCalls++;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsOneWidget,
      );

      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.byKey(const ValueKey('workout_focus_view')), findsOneWidget);
      expect(find.text('第 2 组 · 开始'), findsOneWidget);
      expect(completionCalls, 1);

      // Late Skip taps landing right after rest finishes must not log set 2.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(find.text('第 2 组 / 共 4 组'), findsOneWidget);
      expect(
        (await _readPersistedActiveSession())!.completedSetLogs,
        hasLength(1),
      );

      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(
        (await _readPersistedActiveSession())!.completedSetLogs,
        hasLength(1),
      );

      // Passing 300ms does not auto-log, and a deliberate tap afterward succeeds.
      await tester.pump(const Duration(milliseconds: 150));
      expect(
        (await _readPersistedActiveSession())!.completedSetLogs,
        hasLength(1),
      );

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsOneWidget,
      );
      expect(find.text('下一组 · 第 3 / 4 组'), findsOneWidget);
      expect(
        (await _readPersistedActiveSession())!.completedSetLogs,
        hasLength(2),
      );
    },
  );

  testWidgets(
    'rest tick completes immediately when wall remaining crosses zero before re-anchor modulo',
    (tester) async {
      var completionCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'playCompletionSound') completionCalls++;
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );

      final start = DateTime(2026, 12, 26, 12, 0, 0);
      var fakeNow = start;
      var crossZeroOnNextRead = false;
      DateTime readNow() {
        final current = fakeNow;
        if (crossZeroOnNextRead) {
          crossZeroOnNextRead = false;
          fakeNow = fakeNow.add(const Duration(milliseconds: 10));
        }
        return current;
      }

      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(
            plan: _singleStrengthPlan(restSeconds: 15),
            now: readNow,
          ),
        ),
      );
      await tester.pump();
      // Offset rest timer from the 1s elapsed timer so only _onRestTick fires at +500ms.
      await tester.pump(const Duration(milliseconds: 500));

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(find.text('0:15'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 500));
      fakeNow = start.add(const Duration(milliseconds: 14995));
      crossZeroOnNextRead = true;

      await tester.pump(const Duration(milliseconds: 500));
      expect(completionCalls, 1);
      expect(find.text('第 2 组 · 开始'), findsOneWidget);
      expect(find.text('0:01'), findsNothing);

      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(completionCalls, 1);
      expect((await _readPersistedActiveSession())!.restEndsAtMs, isNull);
    },
  );

  testWidgets(
    'compact portrait phone keeps complete_set_button and helper visible above action strip before, during, and after auto-rest banner',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: const EdgeInsets.only(top: 24, bottom: 48),
              viewPadding: const EdgeInsets.only(top: 24, bottom: 48),
              textScaler: const TextScaler.linear(1.15),
            ),
            child: child!,
          ),
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pumpAndSettle();

      Rect expectCompactStrengthGeometry() {
        expect(tester.takeException(), isNull);
        final buttonFinder = find.byKey(const ValueKey('complete_set_button'));
        final helperFinder = find.text('完成本组 · 长按标记体感');
        final stripFinder = find.byKey(
          const ValueKey('workout_bottom_action_strip'),
        );
        final weightFinder = find.byKey(
          const ValueKey('workout_weight_display'),
        );
        final repsPlusFinder = find.byKey(const ValueKey('reps_plus_button'));

        expect(buttonFinder, findsOneWidget);
        expect(
          find.descendant(
            of: buttonFinder,
            matching: find.byIcon(Icons.check_rounded),
          ),
          findsOneWidget,
        );
        expect(helperFinder, findsOneWidget);
        expect(stripFinder, findsOneWidget);
        expect(weightFinder, findsOneWidget);
        expect(repsPlusFinder, findsOneWidget);

        // Primary completion control is docked outside the scrollable fields.
        expect(
          find.ancestor(
            of: weightFinder,
            matching: find.byType(SingleChildScrollView),
          ),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: buttonFinder,
            matching: find.byType(SingleChildScrollView),
          ),
          findsNothing,
        );

        final buttonRect = tester.getRect(buttonFinder);
        final helperRect = tester.getRect(helperFinder);
        final stripRect = tester.getRect(stripFinder);
        final weightRect = tester.getRect(weightFinder);
        final repsRect = tester.getRect(repsPlusFinder);

        expect(buttonRect.width, greaterThanOrEqualTo(64));
        expect(buttonRect.height, buttonRect.width);
        expect(buttonRect.top, greaterThanOrEqualTo(24));
        expect(buttonRect.bottom, lessThanOrEqualTo(helperRect.top));
        expect(helperRect.bottom, lessThanOrEqualTo(stripRect.top));
        expect(stripRect.bottom, lessThanOrEqualTo(640 - 48 + 0.5));
        expect(weightRect.top, greaterThanOrEqualTo(24));
        expect(repsRect.bottom, lessThanOrEqualTo(buttonRect.top));
        return buttonRect;
      }

      // 1. Initial active strength set (30kg x 12) before rest.
      final initialButtonRect = expectCompactStrengthGeometry();

      // Directly tappable without scrolling to complete set 1.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsOneWidget,
      );

      // 2. Auto-rest finishes and "第 2 组 · 开始" banner appears.
      await tester.pump(const Duration(seconds: 15));
      await tester.pump(const Duration(milliseconds: 500));
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('rest_ready_banner')), findsOneWidget);
      expect(find.text('第 2 组 · 开始'), findsOneWidget);
      expect(find.text('第 2 组 / 共 4 组'), findsOneWidget);

      final bannerButtonRect = expectCompactStrengthGeometry();
      // Layout mode stays docked when the banner appears, so the button remains anchored.
      expect(bannerButtonRect.top, closeTo(initialButtonRect.top, 0.5));
      expect(bannerButtonRect.bottom, closeTo(initialButtonRect.bottom, 0.5));

      // 3. After banner fades, completion button and helper stay fully visible and reachable.
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('rest_ready_banner')), findsNothing);
      expect(find.text('第 2 组 · 开始'), findsNothing);

      final postBannerButtonRect = expectCompactStrengthGeometry();
      expect(postBannerButtonRect.top, closeTo(initialButtonRect.top, 0.5));
      expect(
        postBannerButtonRect.bottom,
        closeTo(initialButtonRect.bottom, 0.5),
      );

      // Directly tappable without scrolling to complete set 2.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsOneWidget,
      );
      expect(find.text('下一组 · 第 3 / 4 组'), findsOneWidget);
    },
  );

  testWidgets(
    'large text shows current submission values even when the editor scrolls',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 640);
      tester.view.padding = const FakeViewPadding(top: 24, bottom: 48);
      tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 48);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pumpAndSettle();
      final done = find.byKey(const ValueKey('complete_set_button'));
      final values = find.byKey(const ValueKey('complete_set_values'));
      final strip = find.byKey(const ValueKey('workout_bottom_action_strip'));
      final initial = tester.getRect(done);
      void checkValues(String expected) {
        expect(tester.widget<Text>(values).data, expected);
        expect(tester.getRect(done), initial);
        expect(initial.contains(tester.getCenter(values)), isTrue);
        expect(initial.bottom, lessThan(tester.getTopLeft(strip).dy));
        expect(tester.takeException(), isNull);
      }

      checkValues('30 kg × 12 次');
      for (final id in ['weight_plus_button', 'reps_plus_button']) {
        final plus = find.byKey(ValueKey(id));
        await tester.ensureVisible(plus);
        await tester.pumpAndSettle();
        await tester.tap(plus);
        await tester.pumpAndSettle();
      }
      checkValues('35 kg × 13 次');
      await tester.tap(done);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final logged =
          (await _readPersistedActiveSession())!.completedSetLogs.single;
      expect(logged.loadKg, 35);
      expect(logged.reps, 13);
      final next = find.byKey(const Key('rest_next_metrics'));
      expect(tester.widget<Text>(next).data, '35 kg × 13 次');
      final bounds = tester.getRect(next);
      expect(bounds.top, greaterThan(24));
      expect(bounds.bottom, lessThanOrEqualTo(640 - 48));
      expect(bounds.right, lessThanOrEqualTo(360));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'landscape and very short viewports fall back to whole-body scroll without overflow while roomy portrait stays inline',
    (tester) async {
      // Landscape viewport uses whole-body scroll with no RenderFlex overflow.
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(731, 411);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: const EdgeInsets.only(top: 24, bottom: 24),
              viewPadding: const EdgeInsets.only(top: 24, bottom: 24),
              textScaler: const TextScaler.linear(1.15),
            ),
            child: child!,
          ),
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('complete_set_button')),
          matching: find.byType(SingleChildScrollView),
        ),
        findsOneWidget,
      );

      // Very short portrait viewport also allows whole-body scroll without overflow.
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 460);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              padding: const EdgeInsets.only(top: 24, bottom: 48),
              viewPadding: const EdgeInsets.only(top: 24, bottom: 48),
              textScaler: const TextScaler.linear(1.15),
            ),
            child: child!,
          ),
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('complete_set_button')),
          matching: find.byType(SingleChildScrollView),
        ),
        findsOneWidget,
      );

      // Roomy portrait screen at 1.0x preserves standard inline layout.
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 900);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 15)),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('complete_set_button')),
          matching: find.byType(SingleChildScrollView),
        ),
        findsOneWidget,
      );
    },
  );
}
