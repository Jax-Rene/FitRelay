import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/checkin_parser.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('FitRelayStore ExerciseTrainingPreset', () {
    test('saves, merges, loads, clears, exports, and wipes presets', () async {
      final store = FitRelayStore();

      await store.saveExercisePreset(slug: 'machine_chest_press', loadKg: 35);
      await store.saveExercisePreset(slug: 'machine_chest_press', sets: 5);
      await store.saveExercisePreset(slug: 'incline_treadmill_walk', loadKg: 5);

      final loaded = await store.loadExercisePresets();
      expect(loaded.containsKey('incline_treadmill_walk'), isFalse);
      expect(loaded['machine_chest_press']?.loadKg, 35);
      expect(loaded['machine_chest_press']?.sets, 5);

      final exported =
          jsonDecode(await store.exportAllAsJson()) as Map<String, dynamic>;
      final exportedPresets =
          exported['exercise_presets'] as Map<String, dynamic>;
      expect(
        (exportedPresets['machine_chest_press']
            as Map<String, dynamic>)['load_kg'],
        35,
      );
      expect(
        (exportedPresets['machine_chest_press']
            as Map<String, dynamic>)['sets'],
        5,
      );

      await store.clearExercisePreset('machine_chest_press');
      expect(await store.loadExercisePresets(), isEmpty);

      await store.saveExercisePreset(slug: 'lat_pulldown', loadKg: 45, sets: 4);
      await store.clearAllData(keepLogin: true);
      expect(await store.loadExercisePresets(), isEmpty);
    });

    test(
      'saveWorkoutAndDeriveStats updates weight without overwriting remembered sets',
      () async {
        final store = FitRelayStore();
        await store.saveExercisePreset(
          slug: 'machine_chest_press',
          loadKg: 30,
          sets: 5,
        );

        final now = DateTime(2026, 12, 22, 18);
        await store.saveWorkoutAndDeriveStats(
          WorkoutRecord(
            id: 'early_finish_1',
            completedAt: now,
            durationSeconds: 900,
            completedSets: 2,
            completedSetsByExercise: const {'machine_chest_press': 2},
            endedEarly: true,
            setLogs: [
              CompletedSetLog(
                exerciseSlug: 'machine_chest_press',
                exerciseName: '器械推胸',
                setIndex: 1,
                loadKg: 32.5,
                reps: 12,
                effort: SetEffort.good,
                completedAtMs: now.millisecondsSinceEpoch,
              ),
              CompletedSetLog(
                exerciseSlug: 'machine_chest_press',
                exerciseName: '器械推胸',
                setIndex: 2,
                loadKg: 35,
                reps: 12,
                effort: SetEffort.good,
                completedAtMs: now.millisecondsSinceEpoch + 90000,
              ),
            ],
          ),
        );

        final presets = await store.loadExercisePresets();
        expect(presets['machine_chest_press']?.loadKg, 35);
        expect(presets['machine_chest_press']?.sets, 5);

        final caps = await store.loadCapabilities();
        expect(caps['machine_chest_press']?.lastSets, 2);
      },
    );
  });

  group('LocalWorkoutPlanner defaults and presets', () {
    const planner = LocalWorkoutPlanner();

    test(
      'defaults to 4 sets x 12 reps and restores remembered weight & sets',
      () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final result = await planner.generate(
          WorkoutPlanningContext(
            profile: UserProfile(),
            parsedCheckIn: CheckInParser.parse('今天 60 分钟，想练胸和背'),
            daysSinceLastWorkout: 2,
            memories: const [],
            capabilities: const {},
            muscleStates: const [],
            exercisePresets: {
              'machine_chest_press': ExerciseTrainingPreset(
                exerciseSlug: 'machine_chest_press',
                loadKg: 42.5,
                sets: 5,
                updatedAtMs: now,
              ),
            },
          ),
        );
        final plan = (result as WorkoutPlanResult).plan;
        final chest = plan.exercises.firstWhere(
          (e) => e.slug == 'machine_chest_press',
        );
        final back = plan.exercises.firstWhere((e) => e.slug == 'lat_pulldown');

        expect(chest.sets, 5);
        expect(chest.loadKg, 42.5);
        expect(chest.loadBasis, 'user_input');
        expect(chest.repsMin, 12);
        expect(chest.repsMax, 12);

        expect(back.sets, 4);
        expect(back.repsMin, 12);
        expect(back.repsMax, 12);
      },
    );

    test(
      'trims non-preset exercises before user-remembered sets when tight on time',
      () async {
        final now = DateTime.now().millisecondsSinceEpoch;
        final result = await planner.generate(
          WorkoutPlanningContext(
            profile: UserProfile(),
            parsedCheckIn: CheckInParser.parse('今天 20 分钟，想练胸和背'),
            daysSinceLastWorkout: 2,
            memories: const [],
            capabilities: const {},
            muscleStates: const [],
            exercisePresets: {
              'machine_chest_press': ExerciseTrainingPreset(
                exerciseSlug: 'machine_chest_press',
                sets: 4,
                updatedAtMs: now,
              ),
            },
          ),
        );
        final plan = (result as WorkoutPlanResult).plan;
        final chest = plan.exercises.firstWhere(
          (e) => e.slug == 'machine_chest_press',
        );
        final back = plan.exercises.firstWhere((e) => e.slug == 'lat_pulldown');
        expect(chest.sets, greaterThanOrEqualTo(back.sets));
      },
    );
  });

  group('ApiClient presets and defaults', () {
    test(
      'sends 4 sets x 12 reps defaults and user presets, and hydrates remote AI plan',
      () async {
        SharedPreferences.setMockInitialValues({
          'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
          'access_token_origin': 'http://api.test',
        });
        final store = FitRelayStore();
        await store.saveExercisePreset(
          slug: 'machine_chest_press',
          loadKg: 40,
          sets: 5,
        );

        Map<String, dynamic>? capturedPlanReq;
        Map<String, dynamic>? capturedAdjustReq;
        final client = MockClient((request) async {
          if (request.url.path == '/v1/coach/plans') {
            capturedPlanReq = jsonDecode(request.body) as Map<String, dynamic>;
            return http.Response(
              jsonEncode({
                'result_type': 'workout_plan',
                'request_id': 'req_preset',
                'source': 'ai',
                'plan': {
                  'plan_id': 'plan_preset',
                  'title': '胸部训练',
                  'goal_summary': '专注推胸',
                  'coach_message': '稳定控制',
                  'estimated_minutes': 40,
                  'exercises': [
                    {
                      'item_id': 'item_1',
                      'exercise_slug': 'machine_chest_press',
                      'sets': 4,
                      'reps_min': 12,
                      'reps_max': 12,
                      'rest_seconds': 90,
                      'cue': '沉肩稳定',
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          capturedAdjustReq = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'result_type': 'workout_plan',
              'request_id': 'req_shorten',
              'source': 'ai',
              'plan': {
                'plan_id': 'plan_short',
                'title': '缩短版训练',
                'goal_summary': '精简组数',
                'coach_message': '已缩短',
                'estimated_minutes': 15,
                'exercises': [
                  {
                    'item_id': 'item_1',
                    'exercise_slug': 'machine_chest_press',
                    'sets': 2,
                    'reps_min': 12,
                    'reps_max': 12,
                    'rest_seconds': 60,
                    'suggested_load_kg': 35,
                    'load_basis': 'conservative_adjustment',
                    'cue': '沉肩稳定',
                  },
                ],
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final apiClient = ApiClient(
          client: client,
          baseUrl: 'http://api.test',
          store: store,
        );
        final plan = await apiClient.generatePlan('今天 40 分钟练胸');

        expect(capturedPlanReq?['preferred_sets_per_exercise'], 4);
        expect(capturedPlanReq?['preferred_reps_per_set'], 12);
        final caps = capturedPlanReq?['exercise_capabilities'] as List<dynamic>;
        final chestCap = caps.first as Map<String, dynamic>;
        expect(chestCap['exercise_slug'], 'machine_chest_press');
        expect(chestCap['last_load_kg'], 40);
        expect(chestCap['preferred_sets'], 5);
        expect(chestCap['source'], 'user_preset');

        expect(plan.exercises.single.loadKg, 40);
        expect(plan.exercises.single.loadBasis, 'user_input');
        expect(plan.exercises.single.sets, 5);
        expect(plan.exercises.single.repsMin, 12);
        expect(plan.exercises.single.repsMax, 12);

        final shortened = await apiClient.adjustPlan(
          plan,
          type: 'shorten',
          remainingMinutes: 15,
        );
        expect(capturedAdjustReq?['preferred_reps_per_set'], 12);
        expect(shortened.exercises.single.sets, 2);
        expect(shortened.exercises.single.loadKg, 35);
      },
    );
  });

  group('Widget tests for remembered weight and sets', () {
    testWidgets(
      'PlanScreen saves preset on edit and restores preset on replace/add',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        await store.saveExercisePreset(
          slug: 'dumbbell_bench_press',
          loadKg: 16,
          sets: 5,
        );

        const plan = WorkoutPlan(
          id: 'p_edit',
          title: '今日力量',
          goalSummary: '测试记忆',
          coachMessage: '稳定发力',
          estimatedMinutes: 40,
          source: 'ai',
          exercises: [
            WorkoutExercise(
              itemId: 'item_1',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 30,
              cue: '沉肩',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: PlanScreen(plan: plan, store: store),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('4 组 × 12 次 · 30 kg · 休 90 秒'), findsOneWidget);

        // Edit sets +1 and load +5 on machine_chest_press
        await tester.tap(find.byTooltip('调整器械推胸'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('调整重量或组数'));
        await tester.pumpAndSettle();
        final plusButtons = find.byIcon(Icons.add);
        await tester.tap(plusButtons.first);
        await tester.tap(plusButtons.last);
        await tester.pumpAndSettle();
        await tester.tap(find.text('保存调整'));
        await tester.pumpAndSettle();

        final presetsAfterEdit = await store.loadExercisePresets();
        expect(presetsAfterEdit['machine_chest_press']?.sets, 5);
        expect(presetsAfterEdit['machine_chest_press']?.loadKg, 35);

        // Replace with dumbbell_bench_press which has preset 16 kg / 5 sets
        await tester.tap(find.byTooltip('调整器械推胸'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('替换动作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('浏览全部动作库  ›'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilterChip, '哑铃'));
        await tester.pumpAndSettle();
        final selectDb = find.byTooltip('选择 哑铃卧推');
        await tester.ensureVisible(selectDb);
        await tester.pumpAndSettle();
        await tester.tap(selectDb);
        await tester.pumpAndSettle();

        expect(find.text('哑铃卧推'), findsWidgets);
        expect(find.text('5 组 × 12 次 · 16 kg · 休 90 秒'), findsOneWidget);
      },
    );

    testWidgets(
      'WorkoutScreen keeps draft edits and remembers the weight after confirmation',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        const plan = WorkoutPlan(
          id: 'p_work',
          title: '今日力量',
          goalSummary: '测试',
          coachMessage: '稳定',
          estimatedMinutes: 30,
          source: 'ai',
          exercises: [
            WorkoutExercise(
              itemId: 'item_1',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 30,
              cue: '沉肩',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: WorkoutScreen(plan: plan, store: store),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('第 1 组 / 共 4 组'), findsOneWidget);
        expect(find.text('12'), findsOneWidget);

        // Increase weight by +5 kg
        await tester.tap(find.byKey(const ValueKey('weight_plus_button')));
        await tester.pumpAndSettle();
        expect(find.text('35'), findsOneWidget);

        // Increase set count via unified adjust sheet
        await tester.tap(find.text('调整'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('＋ 加一组（现 4 组）'));
        await tester.pumpAndSettle();
        expect(find.text('第 1 组 / 共 5 组'), findsOneWidget);

        final draft = (await store.loadActiveSession())!;
        expect(draft.perExerciseLoadKg[0], 35);
        expect(draft.completedSets, 0);
        final before = await store.loadExercisePresets();
        expect(before['machine_chest_press']?.loadKg, isNull);
        expect(before['machine_chest_press']?.sets, 5);
        await tester.tap(find.byKey(const ValueKey('complete_set_button')));
        await tester.pumpAndSettle();
        expect(
          (await store.loadActiveSession())!.completedSetLogs.single.loadKg,
          35,
        );
        final presets = await store.loadExercisePresets();
        expect(presets['machine_chest_press']?.loadKg, 35);
        expect(presets['machine_chest_press']?.sets, 5);
      },
    );

    testWidgets('ExerciseDetailScreen sets and resets remembered preset', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      final entry = exerciseCatalog.first;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: ExerciseDetailScreen(entry: entry, store: store),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('常用重量与组数'), findsOneWidget);
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      final plusButtons = find.byIcon(Icons.add);
      await tester.tap(plusButtons.first);
      await tester.tap(plusButtons.last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存设定'));
      await tester.pumpAndSettle();

      final saved = await store.loadExercisePresets();
      expect(saved[entry.slug]?.sets, 5);
      expect(saved[entry.slug]?.loadKg, 35);
      expect(find.text('35 kg · 5 组 × 12 次'), findsOneWidget);

      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();

      expect(await store.loadExercisePresets(), isEmpty);
      expect(find.text('未设重量 · 4 组 × 12 次'), findsOneWidget);
    });
  });
}
