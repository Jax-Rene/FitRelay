import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/course_packs/course_packs_screen.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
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

      await tester.tap(find.text('直接开练 ›').first);
      await tester.pumpAndSettle();
      expect(find.text('器械推胸'), findsOneWidget);
      expect(find.text('12'), findsOneWidget);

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

      expect(find.textContaining('课程包'), findsOneWidget);
      await tester.tap(find.byTooltip('保存为课程包'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存课程包'));
      await tester.pumpAndSettle();

      final saved = await store.loadCoursePacks();
      expect(saved, hasLength(1));
      expect(saved.single.name, '肩背训练');
    });

    testWidgets(
      'PlanScreen edits cardio duration and syncs built-in title after cancelling cardio',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        final starter = buildStarterCoursePacks().firstWhere(
          (p) => p.id == 'builtin_lower_body',
        );
        final plan = starter.toWorkoutPlan();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: PlanScreen(plan: plan, store: store),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('下肢力量 + 有氧'), findsOneWidget);
        expect(find.text('15 分钟 · 稳态有氧'), findsOneWidget);

        // Cardio menu exposes duration editing without strength fields.
        await tester.tap(find.byTooltip('调整跑步机快走'));
        await tester.pumpAndSettle();
        expect(find.text('调整时长'), findsOneWidget);
        expect(find.text('调整重量或组数'), findsNothing);

        await tester.tap(find.text('调整时长'));
        await tester.pumpAndSettle();
        expect(find.text('训练时长'), findsOneWidget);
        expect(find.text('15 分钟'), findsOneWidget);
        expect(find.text('训练组数'), findsNothing);
        expect(find.text('建议重量'), findsNothing);
        expect(find.textContaining('kg'), findsNothing);
        expect(find.textContaining('步进'), findsNothing);
        expect(find.textContaining('组间休息'), findsNothing);

        // Adjust by +1 twice and -1 once -> 16 minutes.
        await tester.tap(find.byTooltip('增加训练时长'));
        await tester.tap(find.byTooltip('增加训练时长'));
        await tester.tap(find.byTooltip('减少训练时长'));
        await tester.pumpAndSettle();
        expect(find.text('16 分钟'), findsOneWidget);

        await tester.tap(find.text('保存调整'));
        await tester.pumpAndSettle();
        expect(find.text('16 分钟 · 稳态有氧'), findsOneWidget);
        expect(find.text('下肢力量 + 有氧'), findsOneWidget);
        expect(await store.loadExercisePresets(), isEmpty);

        // Verify persisted exercise fields via saving current plan snapshot.
        await tester.tap(find.byTooltip('保存为课程包'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('保存课程包'));
        await tester.pumpAndSettle();
        final savedPacks = await store.loadCoursePacks();
        expect(savedPacks.single.exercises, hasLength(3));
        final editedCardio = savedPacks.single.exercises.last;
        expect(editedCardio.itemId, 'item_3');
        expect(editedCardio.sets, 1);
        expect(editedCardio.loadKg, 0);
        expect(editedCardio.restSeconds, 0);
        expect(editedCardio.targetDurationSeconds, 960);
        expect(editedCardio.repsMin, 16);
        expect(editedCardio.repsMax, 16);

        // Verify clamping and itemId preservation on helper directly.
        final customCardio = editedCardio.copyWith(itemId: 'cardio_custom');
        final clampedLow = applyCardioDurationMinutes(customCardio, 0);
        expect(clampedLow.itemId, 'cardio_custom');
        expect(clampedLow.targetDurationSeconds, 60);
        expect(clampedLow.repsMin, 1);
        expect(clampedLow.repsMax, 1);
        final clampedHigh = applyCardioDurationMinutes(customCardio, 240);
        expect(clampedHigh.targetDurationSeconds, 10800);
        expect(clampedHigh.repsMin, 180);
        expect(clampedHigh.repsMax, 180);

        ScaffoldMessenger.of(
          tester.element(find.byType(PlanScreen)),
        ).hideCurrentSnackBar();
        await tester.pumpAndSettle();

        // Removing the last cardio exercise updates built-in title without
        // mutating the starter course pack or custom titles.
        await tester.scrollUntilVisible(
          find.text('取消有氧'),
          150,
          scrollable: find.descendant(
            of: find.byType(PlanScreen),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('取消有氧'));
        await tester.pumpAndSettle();

        expect(find.text('跑步机快走'), findsNothing);
        expect(find.text('下肢力量 + 有氧'), findsNothing);
        expect(find.text('下肢力量训练'), findsOneWidget);
        expect(
          buildStarterCoursePacks()
              .firstWhere((p) => p.id == 'builtin_lower_body')
              .name,
          '下肢力量 + 有氧',
        );
        await tester.ensureVisible(find.text('＋ 有氧'));
        await tester.tap(find.text('＋ 有氧'));
        await tester.pumpAndSettle();
        expect(find.text('下肢力量 + 有氧'), findsOneWidget);
      },
    );
  });

  group('Avoid-cardio constraint workout start guard', () {
    const strengthEx = WorkoutExercise(
      itemId: 'item_1',
      slug: 'leg_press',
      name: '腿举',
      sets: 4,
      repsMin: 12,
      repsMax: 12,
      restSeconds: 90,
      loadKg: 60,
      cue: '',
    );
    const cardioEx = WorkoutExercise(
      itemId: 'item_2',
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
    );
    const avoidCardioConstraint = CoachMemory(
      id: 'mem_avoid_cardio',
      type: MemoryType.constraint,
      content: '个人说明：不能做有氧',
      source: 'user',
      confidence: 1,
      status: 'confirmed',
      createdAtMs: 1,
      updatedAtMs: 1,
    );
    const avoidCardioPreference = CoachMemory(
      id: 'mem_pref_cardio',
      type: MemoryType.preference,
      content: '不喜欢做有氧',
      source: 'user',
      confidence: 1,
      status: 'confirmed',
      createdAtMs: 1,
      updatedAtMs: 1,
    );
    const mixedPack = WorkoutCoursePack(
      id: 'old_cardio_pack',
      name: '旧下肢有氧',
      createdAtMs: 1000,
      updatedAtMs: 1000,
      exercises: [strengthEx, cardioEx],
    );

    test('checkWorkoutStartCardioConflict only flags confirmed constraints on cardio plans', () async {
      final store = FitRelayStore();
      final mixedPlan = mixedPack.toWorkoutPlan();
      final onlyCardioPlan = mixedPlan.copyWith(exercises: const [cardioEx]);
      final strengthPlan = mixedPlan.copyWith(exercises: const [strengthEx]);

      // Preference and suggested memories do not block starting.
      await store.saveProfile(
        UserProfile(limitation: '暂无', spokenIntroduction: '不想做有氧'),
      );
      await store.saveMemory(avoidCardioPreference);
      await store.saveMemory(
        avoidCardioConstraint.copyWith(id: 'suggested', status: 'suggested'),
      );
      expect(
        await checkWorkoutStartCardioConflict(mixedPlan, store),
        WorkoutStartCardioConflict.none,
      );

      // Confirmed constraint blocks cardio plans but allows strength-only plans.
      await store.saveProfile(UserProfile(limitation: '不能做有氧'));
      expect(
        await checkWorkoutStartCardioConflict(mixedPlan, store),
        WorkoutStartCardioConflict.containsCardio,
      );
      await store.saveProfile(UserProfile(limitation: '暂无'));
      await store.saveMemory(avoidCardioConstraint);
      expect(
        await checkWorkoutStartCardioConflict(mixedPlan, store),
        WorkoutStartCardioConflict.containsCardio,
      );
      expect(
        await checkWorkoutStartCardioConflict(onlyCardioPlan, store),
        WorkoutStartCardioConflict.onlyCardio,
      );
      expect(
        await checkWorkoutStartCardioConflict(strengthPlan, store),
        WorkoutStartCardioConflict.none,
      );
    });

    testWidgets(
      'CoursePacksScreen blocks starter/custom cardio quick-start, redirects to editable PlanScreen, and PlanScreen rechecks start',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        await store.saveMemory(avoidCardioConstraint);
        await store.saveCoursePack(mixedPack);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: CoursePacksScreen(store: store),
          ),
        );
        await tester.pumpAndSettle();

        // Starter pack "下肢力量 + 有氧" cannot start directly.
        await tester.scrollUntilVisible(
          find.text('下肢力量 + 有氧'),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        final starterRow = find
            .ancestor(
              of: find.text('下肢力量 + 有氧'),
              matching: find.byType(InkWell),
            )
            .first;
        final starterStart = find.descendant(
          of: starterRow,
          matching: find.text('开练'),
        );
        await tester.ensureVisible(starterStart);
        await tester.pumpAndSettle();
        await tester.tap(starterStart);
        await tester.pumpAndSettle();
        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.textContaining(workoutStartCardioConflictNotice), findsOneWidget);
        expect(find.textContaining('个人说明'), findsNothing);
        await tester.tap(find.text('知道了'));
        await tester.pumpAndSettle();

        // Custom pack with cardio blocks quick-start without mutating or counting usage.
        await tester.scrollUntilVisible(
          find.text('旧下肢有氧'),
          -150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        final customRow = find
            .ancestor(of: find.text('旧下肢有氧'), matching: find.byType(InkWell))
            .first;
        final customStart = find.descendant(
          of: customRow,
          matching: find.text('开练'),
        );
        await tester.ensureVisible(customStart);
        await tester.pumpAndSettle();
        await tester.tap(customStart);
        await tester.pumpAndSettle();
        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.textContaining(workoutStartCardioConflictNotice), findsOneWidget);
        expect(find.textContaining('个人说明'), findsNothing);
        var storedPack = (await store.loadCoursePacks()).single;
        expect(storedPack.usageCount, 0);
        expect(storedPack.exercises, hasLength(2));

        // User chooses to adjust in PlanScreen; starting before cancelling cardio is blocked.
        await tester.tap(find.text('去调整计划'));
        await tester.pumpAndSettle();
        expect(find.byType(PlanScreen), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('plan_slide_start_button')));
        await tester.pumpAndSettle();
        expect(find.byType(WorkoutScreen), findsNothing);
        expect(
          find.text('$workoutStartCardioConflictNotice请先取消有氧再开始训练。'),
          findsOneWidget,
        );
        expect(find.textContaining('个人说明'), findsNothing);

        // Cancel cardio on PlanScreen, then start succeeds without modifying original pack.
        await tester.scrollUntilVisible(
          find.text('取消有氧'),
          150,
          scrollable: find.descendant(
            of: find.byType(PlanScreen),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('取消有氧'));
        await tester.pumpAndSettle();
        expect(find.text('旧下肢有氧'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('plan_slide_start_button')));
        await tester.pumpAndSettle();
        expect(find.byType(WorkoutScreen), findsOneWidget);

        storedPack = (await store.loadCoursePacks()).single;
        expect(storedPack.usageCount, 0);
        expect(storedPack.exercises, hasLength(2));
      },
    );

    testWidgets(
      'HomeScreen blocks cardio pack direct start for confirmed constraint while keeping view/edit and preference flow',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        await store.saveMemory(avoidCardioConstraint);
        await store.saveCoursePack(mixedPack);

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

        final startFinder = find.byKey(const ValueKey('home_pack_start_0'));
        await tester.scrollUntilVisible(
          startFinder,
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(startFinder);
        await tester.pumpAndSettle();

        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.textContaining(workoutStartCardioConflictNotice), findsOneWidget);
        expect(find.textContaining('个人说明'), findsNothing);
        expect((await store.loadCoursePacks()).single.usageCount, 0);
        await tester.tap(find.text('知道了'));
        await tester.pumpAndSettle();

        // Viewing/editing the pack remains available.
        final openFinder = find.byKey(const ValueKey('home_pack_open_0'));
        await tester.ensureVisible(openFinder);
        await tester.pumpAndSettle();
        await tester.tap(openFinder);
        await tester.pumpAndSettle();
        expect(find.byType(PlanScreen), findsOneWidget);

        // Switching to a pure preference restores direct start.
        SharedPreferences.setMockInitialValues({});
        final prefStore = FitRelayStore();
        await prefStore.saveMemory(avoidCardioPreference);
        await prefStore.saveCoursePack(mixedPack);

        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('home_pref_app'),
            theme: AppTheme.light,
            home: HomeScreen(
              key: const ValueKey('home_pref_only'),
              date: DateTime(2026, 12, 22),
              environmentService: _DummyEnvironment(),
              autoCheckUpdate: false,
              store: prefStore,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('home_pack_start_0')),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('home_pack_start_0')));
        await tester.pumpAndSettle();

        expect(find.byType(WorkoutScreen), findsOneWidget);
        expect((await prefStore.loadCoursePacks()).single.usageCount, 1);
      },
    );

    testWidgets(
      'PlanScreen prompts to add other exercises first when starting an all-cardio plan under constraint',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        await store.saveMemory(avoidCardioConstraint);
        const plan = WorkoutPlan(
          id: 'all_cardio_plan',
          title: '纯有氧课表',
          goalSummary: '测试',
          coachMessage: '稳态有氧',
          estimatedMinutes: 15,
          source: 'course_pack',
          exercises: [cardioEx],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: PlanScreen(plan: plan, store: store),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('plan_slide_start_button')));
        await tester.pumpAndSettle();
        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.textContaining(workoutStartCardioConflictNotice), findsOneWidget);
        expect(find.textContaining('请先添加其他动作'), findsOneWidget);
        expect(find.textContaining('个人说明'), findsNothing);
      },
    );

    testWidgets(
      'CoursePacksScreen more menu direct-start enters WorkoutScreen for strength pack and prompts to adjust for restricted cardio pack',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        const strengthPack = WorkoutCoursePack(
          id: 'pure_strength_pack',
          name: '纯力量包',
          createdAtMs: 2000,
          updatedAtMs: 2000,
          exercises: [strengthEx],
        );
        final store = FitRelayStore();
        await store.saveMemory(avoidCardioConstraint);
        await store.saveCoursePack(mixedPack);
        await store.saveCoursePack(strengthPack);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: CoursePacksScreen(store: store),
          ),
        );
        await tester.pumpAndSettle();

        // Restricted cardio pack via more menu -> direct start prompts to adjust.
        final cardioMore = find.byTooltip('更多操作 旧下肢有氧');
        await tester.ensureVisible(cardioMore);
        await tester.pumpAndSettle();
        await tester.tap(cardioMore);
        await tester.pumpAndSettle();
        await tester.tap(find.text('直接开练'));
        await tester.pumpAndSettle();

        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.text('先调整训练计划'), findsOneWidget);
        expect(
          find.textContaining(workoutStartCardioConflictNotice),
          findsOneWidget,
        );
        expect(find.textContaining('个人说明'), findsNothing);
        var packs = await store.loadCoursePacks();
        expect(packs.firstWhere((p) => p.id == mixedPack.id).usageCount, 0);

        await tester.tap(find.text('去调整计划'));
        await tester.pumpAndSettle();
        expect(find.byType(PlanScreen), findsOneWidget);

        Navigator.of(tester.element(find.byType(PlanScreen))).pop();
        await tester.pumpAndSettle();
        expect(find.byType(CoursePacksScreen), findsOneWidget);

        // Pure strength pack via more menu -> direct start enters WorkoutScreen.
        final strengthMore = find.byTooltip('更多操作 纯力量包');
        await tester.ensureVisible(strengthMore);
        await tester.pumpAndSettle();
        await tester.tap(strengthMore);
        await tester.pumpAndSettle();
        await tester.tap(find.text('直接开练'));
        await tester.pumpAndSettle();

        expect(find.byType(WorkoutScreen), findsOneWidget);
        packs = await store.loadCoursePacks();
        expect(packs.firstWhere((p) => p.id == strengthPack.id).usageCount, 1);
      },
    );

    testWidgets(
      'openCoursePackPlan aborts workout start when route loses foreground, account switches, or screen unmounts',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // 1. Route genuinely covered by another route before conflict check completes.
        final bgStore = _DelayedCheckStore();
        await bgStore.saveCoursePack(mixedPack);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: CoursePacksScreen(store: bgStore),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('更多操作 旧下肢有氧'));
        await tester.pumpAndSettle();
        bgStore.gate = Completer<void>();
        await tester.tap(find.text('直接开练'));
        await tester.pump();

        Navigator.of(tester.element(find.byType(CoursePacksScreen))).push<void>(
          MaterialPageRoute(builder: (_) => const Scaffold(body: Text('覆盖页面'))),
        );
        await tester.pumpAndSettle();
        bgStore.gate!.complete();
        bgStore.gate = null;
        await tester.pumpAndSettle();

        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.text('覆盖页面'), findsOneWidget);
        expect((await bgStore.loadCoursePacks()).single.usageCount, 0);

        // 2. Account switch while conflict check is pending.
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final switchStore = _DelayedCheckStore();
        // Seed account B with the same pack id so a leaked write mutates B.
        await AccountPreferences.activateForLogin(
          prefs,
          origin: 'https://fit.example.com',
          apiKey: 'switched-account-key',
        );
        await switchStore.saveCoursePack(mixedPack.copyWith(name: 'B账号旧课表'));
        await AccountPreferences.activateForLogin(
          prefs,
          origin: 'https://fit.example.com',
          apiKey: 'account-a-key',
        );
        await switchStore.saveCoursePack(mixedPack);
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('switch_app'),
            theme: AppTheme.light,
            home: CoursePacksScreen(store: switchStore),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('更多操作 旧下肢有氧'));
        await tester.pumpAndSettle();
        switchStore.gate = Completer<void>();
        await tester.tap(find.text('直接开练'));
        await tester.pump();

        await AccountPreferences.activateForLogin(
          prefs,
          origin: 'https://fit.example.com',
          apiKey: 'switched-account-key',
        );
        switchStore.gate!.complete();
        switchStore.gate = null;
        await tester.pumpAndSettle();

        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.byType(CoursePacksScreen), findsOneWidget);
        final accountBPacks = await switchStore.loadCoursePacks();
        expect(accountBPacks, hasLength(1));
        expect(accountBPacks.single.id, mixedPack.id);
        expect(accountBPacks.single.name, 'B账号旧课表');
        expect(accountBPacks.single.usageCount, 0);
        expect(accountBPacks.single.lastUsedAtMs, isNull);
        expect(await switchStore.loadActiveSession(), isNull);
        expect(await switchStore.loadTodayCachedPlan(), isNull);

        // 3. Screen unmounted while conflict check is pending.
        SharedPreferences.setMockInitialValues({});
        final unmountStore = _DelayedCheckStore();
        await unmountStore.saveCoursePack(mixedPack);
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('unmount_app'),
            theme: AppTheme.light,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => CoursePacksScreen(store: unmountStore),
                      ),
                    ),
                    child: const Text('进入课程包'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('进入课程包'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('更多操作 旧下肢有氧'));
        await tester.pumpAndSettle();
        unmountStore.gate = Completer<void>();
        await tester.tap(find.text('直接开练'));
        await tester.pump();

        Navigator.of(tester.element(find.byType(CoursePacksScreen))).pop();
        await tester.pumpAndSettle();
        unmountStore.gate!.complete();
        unmountStore.gate = null;
        await tester.pumpAndSettle();

        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.text('进入课程包'), findsOneWidget);
        expect((await unmountStore.loadCoursePacks()).single.usageCount, 0);
      },
    );
  });
}

class _DelayedCheckStore extends FitRelayStore {
  Completer<void>? gate;

  @override
  Future<UserProfile> loadProfile() async {
    final activeGate = gate;
    if (activeGate != null) await activeGate.future;
    return super.loadProfile();
  }

  @override
  Future<List<CoachMemory>> loadMemories() async {
    final activeGate = gate;
    if (activeGate != null) await activeGate.future;
    return super.loadMemories();
  }

  @override
  Future<List<CoachMemory>> confirmedMemories() async {
    final activeGate = gate;
    if (activeGate != null) await activeGate.future;
    return super.confirmedMemories();
  }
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
