import 'package:flutter_test/flutter_test.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/checkin_parser.dart';
import 'package:suilian_ai/services/local_planner.dart';

void main() {
  const planner = LocalWorkoutPlanner();

  test(
    'CheckInParser extracts minutes, energy, avoided focus, and red flags',
    () {
      final normal = CheckInParser.parse('半小时，有点累，不想练腿');
      expect(normal.availableMinutes, 30);
      expect(normal.energyLevel, 3);
      expect(normal.avoidedFocus, contains('legs'));
      expect(normal.isHighRisk, isFalse);

      final highRisk = CheckInParser.parse('今天胸痛并且呼吸困难，只有20分钟');
      expect(highRisk.isHighRisk, isTrue);
      expect(highRisk.highRiskReason, 'chest_pain');
    },
  );

  test(
    'LocalWorkoutPlanner respects detraining, avoided muscles, and explore loads',
    () async {
      final checkin = CheckInParser.parse('一周没练，今天25分钟，不想练腿');
      final result = await planner.generate(
        WorkoutPlanningContext(
          profile: UserProfile(),
          parsedCheckIn: checkin,
          daysSinceLastWorkout: 10,
          memories: const [],
          capabilities: const {},
          muscleStates: const [],
        ),
      );
      expect(result, isA<WorkoutPlanResult>());
      final plan = (result as WorkoutPlanResult).plan;
      expect(plan.estimatedMinutes, lessThanOrEqualTo(25));
      expect(
        plan.exercises.every((ex) => muscleForExercise(ex.slug) != '腿部'),
        isTrue,
      );
      // New exercises without history should NOT assign arbitrary exact weights.
      expect(plan.exercises.every((ex) => ex.loadBasis == 'explore'), isTrue);
      expect(plan.exercises.every((ex) => ex.loadKg == 0), isTrue);
    },
  );

  test(
    'LocalWorkoutPlanner progresses weight after 2 easy sessions and lowers on heavy',
    () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final easyCap = ExerciseCapability(
        exerciseSlug: 'machine_chest_press',
        lastLoadKg: 30,
        lastReps: 12,
        typicalEffort: SetEffort.easy,
        consecutiveEasyCount: 2,
        confidence: 0.85,
        lastPerformedAtMs: now,
      );
      final heavyCap = ExerciseCapability(
        exerciseSlug: 'lat_pulldown',
        lastLoadKg: 40,
        lastReps: 8,
        typicalEffort: SetEffort.heavy,
        consecutiveEasyCount: 0,
        confidence: 0.85,
        lastPerformedAtMs: now,
      );
      final result = await planner.generate(
        WorkoutPlanningContext(
          profile: UserProfile(),
          parsedCheckIn: CheckInParser.parse('今天 60 分钟，想练胸和背'),
          daysSinceLastWorkout: 2,
          memories: const [
            CoachMemory(
              id: 'm1',
              type: MemoryType.constraint,
              content: '腰部劳损避免高负重俯身',
              source: 'user',
              confidence: 1.0,
              status: 'confirmed',
              createdAtMs: 1,
              updatedAtMs: 1,
            ),
          ],
          capabilities: {
            'machine_chest_press': easyCap,
            'lat_pulldown': heavyCap,
          },
          muscleStates: const [],
        ),
      );
      final plan = (result as WorkoutPlanResult).plan;
      final chest = plan.exercises.firstWhere(
        (e) => e.slug == 'machine_chest_press',
      );
      final back = plan.exercises.firstWhere((e) => e.slug == 'lat_pulldown');
      expect(chest.loadKg, 32.5);
      expect(back.loadKg, 37.5);
    },
  );

  test('LocalWorkoutPlanner shorten preserves completed exercises', () async {
    final plan = WorkoutPlan(
      id: 'p1',
      title: '全身',
      goalSummary: '测试',
      coachMessage: '稳定',
      estimatedMinutes: 60,
      source: 'local_fallback',
      exercises: const [
        WorkoutExercise(
          itemId: 'i1',
          slug: 'leg_press',
          name: '腿举',
          sets: 3,
          repsMin: 10,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 60,
          cue: '',
        ),
        WorkoutExercise(
          itemId: 'i2',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 3,
          repsMin: 10,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 30,
          cue: '',
        ),
        WorkoutExercise(
          itemId: 'i3',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 3,
          repsMin: 10,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        ),
      ],
    );

    final shortened = await planner.adjust(
      plan,
      const WorkoutAdjustmentRequest(type: 'shorten', remainingMinutes: 12),
      completedExerciseIndices: {0},
    );
    expect(shortened.exercises.first.slug, 'leg_press');
    expect(shortened.exercises.first.sets, 3);
    expect(shortened.exercises.length, lessThan(plan.exercises.length));
  });

  test(
    'LocalWorkoutPlanner shorten preserves already-short plan within explicit cap',
    () async {
      final shortPlan = WorkoutPlan(
        id: 'p_short',
        title: '高效短时训练',
        goalSummary: '测试',
        coachMessage: '动作控制放在第一位。',
        estimatedMinutes: 15,
        source: 'local_fallback',
        exercises: const [
          WorkoutExercise(
            itemId: 'i1',
            slug: 'leg_press',
            name: '腿举',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 60,
            loadKg: 60,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'i2',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 60,
            loadKg: 30,
            cue: '',
          ),
        ],
      );

      final direct = await planner.adjust(
        shortPlan,
        const WorkoutAdjustmentRequest(type: 'shorten', remainingMinutes: 25),
      );
      expect(direct.exercises.length, 2);
      expect(direct.exercises.map((e) => e.sets).toList(), [3, 3]);
      expect(direct.estimatedMinutes, 15);
      expect(direct.title, shortPlan.title);
      expect(direct.coachMessage, contains('15 分钟'));
      expect(direct.coachMessage, contains('25 分钟'));
      expect(direct.coachMessage, isNot(contains('已完成')));

      final freeText = await planner.adjust(
        shortPlan,
        const WorkoutAdjustmentRequest(type: 'free_text', rawText: '只剩 25 分钟'),
      );
      expect(freeText.exercises.length, 2);
      expect(freeText.exercises.map((e) => e.sets).toList(), [3, 3]);
      expect(freeText.estimatedMinutes, 15);
      expect(freeText.title, shortPlan.title);
      expect(freeText.coachMessage, isNot(contains('已完成')));
    },
  );

  test(
    'LocalWorkoutPlanner shorten trims 15-minute plan to 10 minutes accurately',
    () async {
      final shortPlan = WorkoutPlan(
        id: 'p_15m',
        title: '高效短时训练',
        goalSummary: '测试',
        coachMessage: '稳定',
        estimatedMinutes: 15,
        source: 'local_fallback',
        exercises: const [
          WorkoutExercise(
            itemId: 'i1',
            slug: 'leg_press',
            name: '腿举',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 60,
            loadKg: 60,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'i2',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 60,
            loadKg: 30,
            cue: '',
          ),
        ],
      );

      final shortened = await planner.adjust(
        shortPlan,
        const WorkoutAdjustmentRequest(type: 'shorten', remainingMinutes: 10),
      );
      expect(shortened.estimatedMinutes, lessThanOrEqualTo(10));
      expect(shortened.title, '缩短版训练');
      expect(
        shortened.coachMessage,
        contains('${shortened.estimatedMinutes} 分钟'),
      );
      expect(shortened.coachMessage, isNot(contains('已完成')));
    },
  );

  test(
    'LocalWorkoutPlanner shorten keeps non-zero completed exercise indices intact',
    () async {
      final plan = WorkoutPlan(
        id: 'p_mid_done',
        title: '全身',
        goalSummary: '测试',
        coachMessage: '稳定',
        estimatedMinutes: 26,
        source: 'local_fallback',
        exercises: const [
          WorkoutExercise(
            itemId: 'i1',
            slug: 'leg_press',
            name: '腿举',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 60,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'i2',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 30,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'i3',
            slug: 'lat_pulldown',
            name: '高位下拉',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '',
          ),
        ],
      );

      final shortened = await planner.adjust(
        plan,
        const WorkoutAdjustmentRequest(type: 'shorten', remainingMinutes: 12),
        completedExerciseIndices: {1},
      );
      expect(shortened.exercises.length, 2);
      expect(shortened.exercises[1].slug, 'machine_chest_press');
      expect(shortened.exercises[1].sets, 3);
      expect(
        estimatePlanMinutes([shortened.exercises[0]]),
        lessThanOrEqualTo(12),
      );
      expect(shortened.coachMessage, contains('已完成'));
    },
  );

  test(
    'LocalWorkoutPlanner shorten reports accurately when minimal plan cannot shrink further',
    () async {
      final minimal = WorkoutPlan(
        id: 'p_min',
        title: '精简训练',
        goalSummary: '测试',
        coachMessage: '稳定',
        estimatedMinutes: 7,
        source: 'local_fallback',
        exercises: const [
          WorkoutExercise(
            itemId: 'i1',
            slug: 'leg_press',
            name: '腿举',
            sets: 1,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 240,
            loadKg: 60,
            cue: '',
          ),
        ],
      );

      final result = await planner.adjust(
        minimal,
        const WorkoutAdjustmentRequest(type: 'shorten', remainingMinutes: 5),
      );
      expect(result.exercises.length, 1);
      expect(result.exercises.first.sets, 1);
      expect(result.estimatedMinutes, 7);
      expect(result.title, minimal.title);
      expect(result.coachMessage, contains('7 分钟'));
      expect(result.coachMessage, contains('无法继续缩短'));
      expect(result.coachMessage, isNot(contains('已完成')));
    },
  );
}
