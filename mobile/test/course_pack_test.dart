import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/course_packs/course_packs_screen.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('FitRelayStore CoursePacks CRUD', () {
    test('saves, orders by lastUsed/updated, renames, records usage, exports, and clears', () async {
      final store = FitRelayStore();
      const ex = [
        WorkoutExercise(
          itemId: 'item_1',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 35,
          loadBasis: 'user_input',
          cue: '沉肩稳定',
        ),
      ];

      await store.saveCoursePack(
        const WorkoutCoursePack(
          id: 'p1',
          name: '旧课程包',
          exercises: ex,
          createdAtMs: 1000,
          updatedAtMs: 1000,
        ),
      );
      await store.saveCoursePack(
        const WorkoutCoursePack(
          id: 'p2',
          name: '新课程包',
          exercises: ex,
          createdAtMs: 2000,
          updatedAtMs: 2000,
        ),
      );

      var packs = await store.loadCoursePacks();
      expect(packs.map((p) => p.id).toList(), ['p2', 'p1']);

      await store.recordCoursePackUsed('p1');
      packs = await store.loadCoursePacks();
      expect(packs.first.id, 'p1');
      expect(packs.first.usageCount, 1);

      final renamed = await store.renameCoursePack('p1', '  周三推胸  ');
      expect(renamed?.name, '周三推胸');
      packs = await store.loadCoursePacks();
      expect(packs.first.name, '周三推胸');

      final exported =
          jsonDecode(await store.exportAllAsJson()) as Map<String, dynamic>;
      final exportedPacks = exported['course_packs'] as List<dynamic>;
      expect(exportedPacks, hasLength(2));

      await store.deleteCoursePack('p2');
      packs = await store.loadCoursePacks();
      expect(packs.map((p) => p.id).toList(), ['p1']);

      await store.clearAllData(keepLogin: true);
      expect(await store.loadCoursePacks(), isEmpty);
    });
  });

  group('WorkoutCoursePack hydration and derivation', () {
    test('starter packs default to 4x12 and hydrate with remembered presets', () {
      final starters = buildStarterCoursePacks();
      expect(starters, hasLength(4));
      final chestPack = starters.firstWhere((p) => p.id == 'builtin_chest_push');
      expect(
        chestPack.exercises.every((e) => e.sets == 4 && e.repsMin == 12 && e.repsMax == 12),
        isTrue,
      );

      final plan = chestPack.toWorkoutPlan(
        presets: const {
          'machine_chest_press': ExerciseTrainingPreset(
            exerciseSlug: 'machine_chest_press',
            loadKg: 45,
            sets: 5,
            updatedAtMs: 5000,
          ),
        },
      );
      expect(plan.source, 'course_pack');
      final press = plan.exercises.firstWhere(
        (e) => e.slug == 'machine_chest_press',
      );
      expect(press.loadKg, 45);
      expect(press.sets, 5);
      expect(press.loadBasis, 'user_input');
    });

    test('custom packs preserve saved settings unless a newer preset exists', () {
      const pack = WorkoutCoursePack(
        id: 'custom_1',
        name: '我的胸背',
        createdAtMs: 1000,
        updatedAtMs: 1000,
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 12,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 35,
            loadBasis: 'user_input',
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'item_2',
            slug: 'lat_pulldown',
            name: '高位下拉',
            sets: 3,
            repsMin: 12,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            loadBasis: 'user_input',
            cue: '',
          ),
        ],
      );

      final plan = pack.toWorkoutPlan(
        presets: const {
          'machine_chest_press': ExerciseTrainingPreset(
            exerciseSlug: 'machine_chest_press',
            loadKg: 42.5,
            sets: 5,
            updatedAtMs: 2000, // newer than pack.updatedAtMs
          ),
          'lat_pulldown': ExerciseTrainingPreset(
            exerciseSlug: 'lat_pulldown',
            loadKg: 50,
            sets: 6,
            updatedAtMs: 500, // older than pack.updatedAtMs
          ),
        },
      );

      final chest = plan.exercises.firstWhere((e) => e.slug == 'machine_chest_press');
      final back = plan.exercises.firstWhere((e) => e.slug == 'lat_pulldown');
      expect(chest.loadKg, 42.5);
      expect(chest.sets, 5);
      expect(back.loadKg, 40);
      expect(back.sets, 3);
    });

    test('deriveExercisesForCoursePack handles performedExercises, setLogs, and completedSetsByExercise', () {
      const performed = [
        WorkoutExercise(
          itemId: 'old',
          slug: 'leg_press',
          name: '腿举',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 60,
          cue: '',
        ),
      ];
      final fromPerformed = deriveExercisesForCoursePack(performedExercises: performed);
      expect(fromPerformed.single.itemId, 'item_1');
      expect(fromPerformed.single.loadKg, 60);

      final fromLogs = deriveExercisesForCoursePack(
        setLogs: const [
          CompletedSetLog(
            exerciseSlug: 'machine_chest_press',
            exerciseName: '器械推胸',
            setIndex: 1,
            loadKg: 30,
            reps: 12,
            completedAtMs: 1,
          ),
          CompletedSetLog(
            exerciseSlug: 'machine_chest_press',
            exerciseName: '器械推胸',
            setIndex: 2,
            loadKg: 35,
            reps: 12,
            completedAtMs: 2,
          ),
        ],
      );
      expect(fromLogs.single.slug, 'machine_chest_press');
      expect(fromLogs.single.loadKg, 35);
      expect(fromLogs.single.sets, 2);

      final fromCounts = deriveExercisesForCoursePack(
        completedSetsByExercise: const {'lat_pulldown': 4},
        capabilities: const {
          'lat_pulldown': ExerciseCapability(
            exerciseSlug: 'lat_pulldown',
            lastLoadKg: 45,
            lastReps: 12,
            consecutiveEasyCount: 0,
            confidence: 0.8,
            lastPerformedAtMs: 100,
          ),
        },
      );
      expect(fromCounts.single.slug, 'lat_pulldown');
      expect(fromCounts.single.loadKg, 45);
      expect(fromCounts.single.sets, 4);
    });
  });

  group('Course pack widget flows', () {
    testWidgets('SummaryScreen saves workout as custom-named course pack', (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: SummaryScreen(
            completedSets: 4,
            durationSeconds: 1500,
            saveRecord: false,
            planTitle: '今日训练',
            completedSetsByExercise: const {'machine_chest_press': 4},
            performedExercises: const [
              WorkoutExercise(
                itemId: 'item_1',
                slug: 'machine_chest_press',
                name: '器械推胸',
                sets: 4,
                repsMin: 12,
                repsMax: 12,
                restSeconds: 90,
                loadKg: 40,
                cue: '沉肩',
              ),
            ],
            store: store,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('存为课程包'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('course_pack_name_input')),
        '周三推胸',
      );
      await tester.tap(find.text('保存课程包'));
      await tester.pumpAndSettle();

      expect(find.text('已存课程包 ✓'), findsOneWidget);
      final saved = await store.loadCoursePacks();
      expect(saved, hasLength(1));
      expect(saved.single.name, '周三推胸');
      expect(saved.single.exercises.single.loadKg, 40);
    });

    testWidgets('HomeScreen displays saved course pack and launches workout directly', (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      await store.saveCoursePack(
        const WorkoutCoursePack(
          id: 'my_push',
          name: '周三推胸',
          createdAtMs: 1000,
          updatedAtMs: 1000,
          exercises: [
            WorkoutExercise(
              itemId: 'item_1',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 40,
              cue: '沉肩',
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 12, 22),
            environmentService: _DummyEnvironment(),
            autoCheckUpdate: false,
            store: store,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final packFinder = find.text('周三推胸');
      await tester.scrollUntilVisible(
        packFinder,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(packFinder, findsOneWidget);

      await tester.tap(find.text('开练').first);
      await tester.pumpAndSettle();
      expect(find.text('器械推胸'), findsOneWidget);
      expect(find.text('目标 12 次'), findsOneWidget);

      final packsAfter = await store.loadCoursePacks();
      expect(packsAfter.single.usageCount, 1);
    });

    testWidgets('CoursePacksScreen renames, deletes, and clones starter template', (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      await store.saveCoursePack(
        const WorkoutCoursePack(
          id: 'p_manage',
          name: '原名称',
          createdAtMs: 1000,
          updatedAtMs: 1000,
          exercises: [
            WorkoutExercise(
              itemId: 'item_1',
              slug: 'leg_press',
              name: '腿举',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 60,
              cue: '',
            ),
          ],
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: CoursePacksScreen(store: store),
        ),
      );
      await tester.pumpAndSettle();

      // Rename
      await tester.tap(find.byTooltip('更多操作 原名称'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '周五腿部');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('周五腿部'), findsOneWidget);

      // Delete
      await tester.tap(find.byTooltip('更多操作 周五腿部'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除课程包'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.text('周五腿部'), findsNothing);
      expect(await store.loadCoursePacks(), isEmpty);

      // Save starter template as custom pack
      await tester.tap(find.byTooltip('更多操作 全身经典力量'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('另存为我的课程包'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('course_pack_name_input')),
        '我的全身包',
      );
      await tester.tap(find.text('保存课程包'));
      await tester.pumpAndSettle();
      expect((await store.loadCoursePacks()).single.name, '我的全身包');
    });

    testWidgets('PlanScreen saves current plan as course pack via adjustment menu', (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      const plan = WorkoutPlan(
        id: 'p_plan',
        title: '肩背训练',
        goalSummary: '测试计划',
        coachMessage: '稳定',
        estimatedMinutes: 40,
        source: 'course_pack',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'lat_pulldown',
            name: '高位下拉',
            sets: 4,
            repsMin: 12,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 45,
            cue: '',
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

      expect(find.text('课程包'), findsOneWidget);
      await tester.tap(find.text('调整计划'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存为课程包'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存课程包'));
      await tester.pumpAndSettle();

      final saved = await store.loadCoursePacks();
      expect(saved, hasLength(1));
      expect(saved.single.name, '肩背训练');
    });
  });
}

class _DummyEnvironment implements EnvironmentService {
  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async => EnvironmentSnapshot(
    locationLabel: '上海市',
    weatherLabel: '晴 24°',
    humidity: 50,
    updatedAt: DateTime(2026, 12, 22, 12),
  );
}
