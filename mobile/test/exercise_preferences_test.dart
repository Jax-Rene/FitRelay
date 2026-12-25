import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/checkin_parser.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('FitRelayStore ExercisePreferences', () {
    test('derives frequent exercises from completed workouts and manual picks', () async {
      final store = FitRelayStore();
      final record = WorkoutRecord(
        id: 'rec_1',
        completedAt: DateTime(2026, 12, 20, 18),
        completedSets: 4,
        durationSeconds: 1800,
        completedSetsByExercise: const {'leg_press': 4},
        setLogs: const [],
      );
      await store.saveWorkoutAndDeriveStats(record);
      await store.recordExerciseChoice('machine_chest_press');

      final prefs = await store.loadExercisePreferences();
      expect(prefs.isFrequent('leg_press'), isTrue);
      expect(prefs.usageCount('leg_press'), 1);
      expect(prefs.isFrequent('machine_chest_press'), isTrue);
      expect(prefs.usageCount('machine_chest_press'), 1);

      // Disliking excludes from frequent list and pinning clears dislike.
      final disliked = await store.setDislikedExercise('leg_press', true);
      expect(disliked.isDisliked('leg_press'), isTrue);
      expect(disliked.isFrequent('leg_press'), isFalse);

      final repinned = await store.toggleFrequentExercise('leg_press');
      expect(repinned.isDisliked('leg_press'), isFalse);
      expect(repinned.isFrequent('leg_press'), isTrue);
    });
  });

  group('Candidate selection and LocalWorkoutPlanner', () {
    const planner = LocalWorkoutPlanner();

    test('selectCandidateExerciseSlugs excludes disliked and boosts frequent', () {
      final candidates = selectCandidateExerciseSlugs(
        avoidedAreas: const {},
        constraints: const {},
        preferences: const [],
        wantedFocus: const [],
        avoidedFocus: const [],
        frequentSlugs: const {'dumbbell_bench_press'},
        dislikedSlugs: const {'leg_press', 'machine_chest_press'},
        maxCount: 30,
      );

      expect(candidates, isNot(contains('leg_press')));
      expect(candidates, isNot(contains('machine_chest_press')));
      expect(candidates.first, 'dumbbell_bench_press');
    });

    test('LocalWorkoutPlanner defaults to 4 sets per strength machine and excludes disliked', () async {
      final result40 = await planner.generate(
        WorkoutPlanningContext(
          profile: UserProfile(),
          parsedCheckIn: CheckInParser.parse('今天 40 分钟，全身训练'),
          daysSinceLastWorkout: 3,
          memories: const [],
          capabilities: const {},
          muscleStates: const [],
          frequentSlugs: const {'dumbbell_bench_press'},
          dislikedSlugs: const {'leg_press', 'machine_chest_press', 'lat_pulldown'},
        ),
      );
      final plan40 = (result40 as WorkoutPlanResult).plan;
      final strength40 = plan40.exercises.where((e) => !e.isCardio).toList();
      expect(strength40.length, 3);
      expect(strength40.every((e) => e.sets == 4), isTrue);
      expect(
        plan40.exercises.any(
          (e) =>
              e.slug == 'leg_press' ||
              e.slug == 'machine_chest_press' ||
              e.slug == 'lat_pulldown',
        ),
        isFalse,
      );
      expect(
        strength40.any((e) => e.slug == 'dumbbell_bench_press'),
        isTrue,
      );

      final result60 = await planner.generate(
        WorkoutPlanningContext(
          profile: UserProfile(),
          parsedCheckIn: CheckInParser.parse('今天 60 分钟，全身训练'),
          daysSinceLastWorkout: 3,
          memories: const [],
          capabilities: const {},
          muscleStates: const [],
          dislikedSlugs: const {'incline_treadmill_walk'},
        ),
      );
      final plan60 = (result60 as WorkoutPlanResult).plan;
      final strength60 = plan60.exercises.where((e) => !e.isCardio).toList();
      expect(strength60.length, 4);
      expect(strength60.every((e) => e.sets == 4), isTrue);
      expect(
        plan60.exercises.any((e) => e.slug == 'incline_treadmill_walk'),
        isFalse,
      );
    });

    test('LocalWorkoutPlanner.adjust never introduces disliked exercises', () async {
      const current = WorkoutPlan(
        id: 'p1',
        title: '全身',
        goalSummary: '测试',
        coachMessage: '稳定',
        estimatedMinutes: 40,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            itemId: 'i1',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 8,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 30,
            cue: '',
          ),
        ],
      );
      final adjusted = await planner.adjust(
        current,
        const WorkoutAdjustmentRequest(
          type: 'replace_exercise',
          targetItemId: 'i1',
        ),
        dislikedSlugs: const {'dumbbell_bench_press'},
        frequentSlugs: const {'barbell_bench_press'},
      );
      expect(adjusted.exercises.single.slug, isNot('machine_chest_press'));
      expect(adjusted.exercises.single.slug, isNot('dumbbell_bench_press'));
      expect(adjusted.exercises.single.slug, 'barbell_bench_press');
    });
  });

  group('Preference UI widgets', () {
    testWidgets('ExerciseDetailScreen toggles frequent and disliked mutually exclusively', (
      tester,
    ) async {
      final store = FitRelayStore();
      final entry = exerciseCatalog.first;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: ExerciseDetailScreen(entry: entry, store: store),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('标记常做'));
      await tester.pumpAndSettle();
      expect(find.text('已标记常做'), findsOneWidget);

      await tester.tap(find.text('不喜欢'));
      await tester.pumpAndSettle();
      expect(find.text('已屏蔽 · 不再规划'), findsOneWidget);
      expect(find.text('标记常做'), findsOneWidget);

      final prefs = await store.loadExercisePreferences();
      expect(prefs.isDisliked(entry.slug), isTrue);
      expect(prefs.isFrequent(entry.slug), isFalse);
    });

    testWidgets('ExerciseLibraryScreen filters frequent and disliked exercises', (
      tester,
    ) async {
      final store = FitRelayStore();
      final freqEntry = exerciseCatalog[0];
      final disEntry = exerciseCatalog[1];
      await store.toggleFrequentExercise(freqEntry.slug);
      await store.setDislikedExercise(disEntry.slug, true);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: ExerciseLibraryScreen(store: store),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.widgetWithText(FilterChip, '常做 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('找到 1 个动作'), findsOneWidget);
      expect(find.text(freqEntry.name), findsOneWidget);

      await tester.tap(find.widgetWithText(FilterChip, '不喜欢 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('找到 1 个动作'), findsOneWidget);
      expect(find.text(disEntry.name), findsOneWidget);
    });

    testWidgets('PlanScreen menu marks exercise disliked and replaces it', (
      tester,
    ) async {
      final store = FitRelayStore();
      const plan = WorkoutPlan(
        id: 'p_test',
        title: '今日全身',
        goalSummary: '测试计划',
        coachMessage: '稳定发力',
        estimatedMinutes: 40,
        source: 'ai',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'leg_press',
            name: '腿举',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 60,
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

      await tester.tap(find.byTooltip('调整腿举'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('不喜欢此动作'));
      await tester.pumpAndSettle();

      final prefs = await store.loadExercisePreferences();
      expect(prefs.isDisliked('leg_press'), isTrue);
      expect(find.textContaining('已屏蔽 腿举'), findsOneWidget);
    });
  });
}
