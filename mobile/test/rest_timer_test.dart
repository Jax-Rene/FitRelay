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

void main() {
  const channel = MethodChannel('ai.suilian.suilian_ai/rest_timer');

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('plays alternating tick-tock and final countdown before completion chime', (
    tester,
  ) async {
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

    // Tick to 0: completion sound plays once and ticks stop.
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('0:00'), findsOneWidget);
    expect(find.text('休息完成 · 点击继续'), findsOneWidget);
    expect(completionCalls, 1);

    await tester.pump(const Duration(seconds: 3));
    expect(tickCalls, hasLength(14));
    expect(completionCalls, 1);
  });

  testWidgets('mute toggle stops tick-tock audio and persists preference', (
    tester,
  ) async {
    var tickCalls = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'playTickSound') tickCalls++;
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
          plan: _singleStrengthPlan(restSeconds: 30),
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
  });

  testWidgets('live rest adjustment in timer sheet updates countdown and remembers preset', (
    tester,
  ) async {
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
    expect((await store.loadExercisePresets())['machine_chest_press']?.restSeconds, 105);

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
  });

  testWidgets('PlanScreen adjustment and ExerciseDetailScreen preset remember rest seconds', (
    tester,
  ) async {
    final store = FitRelayStore();
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 1. PlanScreen adjustment modal saves restSeconds.
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: PlanScreen(plan: _singleStrengthPlan(restSeconds: 90), store: store),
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
  });

  testWidgets('Rest timer sheet fits small phone at 1.2x text scale without overflow', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(375, 667));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.2),
          ),
          child: child!,
        ),
        home: WorkoutScreen(plan: _singleStrengthPlan(restSeconds: 90)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('complete_set_button')));
    await tester.tap(find.byKey(const ValueKey('complete_set_button')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('1:30'), findsOneWidget);
    expect(find.text('休息 · 点击任意处跳过'), findsOneWidget);
  });
}
