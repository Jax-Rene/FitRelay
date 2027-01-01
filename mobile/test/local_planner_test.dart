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

  test(
    'LocalWorkoutPlanner adjust keeps completed identity after dropping earlier blocked exercise and recalculates totals',
    () async {
      final allSlugs = {
        ...exerciseNames.keys,
        ...exerciseCatalog.map((e) => e.slug),
      };
      // Dislike every non-knee exercise except the two safe moves in the plan so
      // the blocked knee exercise at index 0 must be dropped rather than replaced.
      final kept = {
        'machine_chest_press',
        'lat_pulldown',
      }.map(exerciseSourceId).toSet();
      final disliked = allSlugs
          .where(
            (s) =>
                !riskTagsForSlug(s).contains('knee_stress') &&
                !kept.contains(exerciseSourceId(s)),
          )
          .toSet();
      const plan = WorkoutPlan(
        id: 'p_shift_done',
        title: '全身',
        goalSummary: '测试',
        coachMessage: '稳定',
        estimatedMinutes: 35,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            itemId: 'i1',
            slug: 'ex_lever_seated_leg_curl',
            name: '坐姿腿弯举',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 75,
            loadKg: 25,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'i2',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'i3',
            slug: 'lat_pulldown',
            name: '高位下拉',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 35,
            cue: '',
          ),
        ],
      );

      final adjusted = await planner.adjust(
        plan,
        const WorkoutAdjustmentRequest(type: 'shorten', remainingMinutes: 8),
        completedExerciseIndices: const {1},
        constraints: const {'膝盖'},
        dislikedSlugs: disliked,
      );

      expect(adjusted.exercises.length, 2);
      expect(
        adjusted.exercises.any(
          (ex) => isExerciseBlocked(ex, blockedTags: const {'knee_stress'}),
        ),
        isFalse,
      );
      // Completed chest press shifted from index 1 to 0 and must stay intact.
      expect(adjusted.exercises[0].slug, 'machine_chest_press');
      expect(adjusted.exercises[0].sets, 4);
      expect(adjusted.exercises[0].loadKg, 40);
      // Uncompleted lat pulldown shifted to index 1 and must NOT inherit completed status.
      expect(adjusted.exercises[1].slug, 'lat_pulldown');
      expect(adjusted.exercises[1].sets, lessThan(4));
      final remainingMins = estimatePlanMinutes([adjusted.exercises[1]]);
      expect(remainingMins, lessThanOrEqualTo(8));
      expect(
        adjusted.estimatedMinutes,
        estimatePlanMinutes(adjusted.exercises),
      );
      expect(adjusted.coachMessage, contains('已完成'));
      expect(adjusted.coachMessage, contains('$remainingMins 分钟'));
    },
  );

  test(
    'LocalWorkoutPlanner adjust preserves duplicate move identity without shifting completed flag',
    () async {
      final allSlugs = {
        ...exerciseNames.keys,
        ...exerciseCatalog.map((e) => e.slug),
      };
      final disliked = allSlugs
          .where(
            (s) =>
                !riskTagsForSlug(s).contains('knee_stress') &&
                s != 'machine_chest_press',
          )
          .toSet();
      const duplicatePlan = WorkoutPlan(
        id: 'p_dup_done',
        title: '推胸日',
        goalSummary: '测试',
        coachMessage: '稳定',
        estimatedMinutes: 30,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            slug: 'ex_lever_seated_leg_curl',
            name: '坐姿腿弯举',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 75,
            loadKg: 25,
            cue: '',
          ),
          WorkoutExercise(
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '',
          ),
          WorkoutExercise(
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '',
          ),
        ],
      );

      final reduced = await planner.adjust(
        duplicatePlan,
        const WorkoutAdjustmentRequest(type: 'reduce_intensity'),
        completedExerciseIndices: const {1},
        constraints: const {'膝盖'},
        dislikedSlugs: disliked,
      );

      expect(reduced.exercises.length, 2);
      expect(reduced.exercises[0].slug, 'machine_chest_press');
      expect(reduced.exercises[0].sets, 4);
      expect(reduced.exercises[0].loadKg, 40);
      expect(reduced.exercises[1].slug, 'machine_chest_press');
      expect(reduced.exercises[1].sets, 3);
      expect(reduced.exercises[1].loadKg, 35);
      expect(reduced.estimatedMinutes, estimatePlanMinutes(reduced.exercises));

      // Duplicate moves with null itemId: replace_exercise must target the uncompleted slot.
      const dupReplacePlan = WorkoutPlan(
        id: 'p_dup_replace',
        title: '推胸日',
        goalSummary: '测试',
        coachMessage: '稳定',
        estimatedMinutes: 22,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '',
          ),
          WorkoutExercise(
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '',
          ),
        ],
      );
      final replaced = await planner.adjust(
        dupReplacePlan,
        const WorkoutAdjustmentRequest(type: 'replace_exercise'),
        completedExerciseIndices: const {0},
        constraints: const {'膝盖'},
      );
      expect(replaced.exercises.length, 2);
      expect(replaced.exercises[0].slug, 'machine_chest_press');
      expect(replaced.exercises[0].sets, 4);
      expect(replaced.exercises[1].slug, isNot('machine_chest_press'));
      expect(
        isExerciseBlocked(
          replaced.exercises[1],
          blockedTags: const {'knee_stress'},
        ),
        isFalse,
      );
      expect(
        replaced.estimatedMinutes,
        estimatePlanMinutes(replaced.exercises),
      );
    },
  );

  test(
    'LocalWorkoutPlanner adjust keeps single completed exercise when only uncompleted blocked item is dropped',
    () async {
      final nonKneeSlugs = {
        ...exerciseNames.keys,
        ...exerciseCatalog.map((e) => e.slug),
      }.where((s) => !riskTagsForSlug(s).contains('knee_stress')).toSet();
      const plan = WorkoutPlan(
        id: 'p_only_done_left',
        title: '全身',
        goalSummary: '测试',
        coachMessage: '稳定',
        estimatedMinutes: 20,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            itemId: 'i1',
            slug: 'ex_lever_seated_leg_curl',
            name: '坐姿腿弯举',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 75,
            loadKg: 25,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'i2',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '',
          ),
        ],
      );

      final result = await planner.adjust(
        plan,
        const WorkoutAdjustmentRequest(type: 'shorten', remainingMinutes: 10),
        completedExerciseIndices: const {1},
        constraints: const {'膝盖'},
        dislikedSlugs: nonKneeSlugs,
      );
      expect(result.exercises.length, 1);
      expect(result.exercises.single.slug, 'machine_chest_press');
      expect(result.exercises.single.sets, 4);
      expect(result.estimatedMinutes, estimatePlanMinutes(result.exercises));
      expect(result.coachMessage, contains('已完成'));
    },
  );

  test(
    'LocalWorkoutPlanner shorten trims excess uncompleted items before trailing completed exercise',
    () async {
      const planWithCardio = WorkoutPlan(
        id: 'p_tail_done_cardio',
        title: '全身训练',
        goalSummary: '测试乱序完成',
        coachMessage: '稳定',
        estimatedMinutes: 55,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            itemId: 'i1',
            slug: 'leg_press',
            name: '腿举',
            sets: 4,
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
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'i3',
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
          WorkoutExercise(
            itemId: 'i4',
            slug: 'lat_pulldown',
            name: '高位下拉',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 35,
            cue: '',
          ),
        ],
      );

      final shortened = await planner.adjust(
        planWithCardio,
        const WorkoutAdjustmentRequest(type: 'shorten', remainingMinutes: 10),
        completedExerciseIndices: const {3},
      );

      // Completed trailing exercise must remain intact at the end.
      expect(shortened.exercises.last.itemId, 'i4');
      expect(shortened.exercises.last.slug, 'lat_pulldown');
      expect(shortened.exercises.last.sets, 3);
      expect(shortened.exercises.last.loadKg, 35);

      // Uncompleted cardio and excess uncompleted strength before i4 are trimmed,
      // leaving at least one uncompleted exercise within the 10-minute cap.
      final remaining = shortened.exercises
          .where((e) => e.itemId != 'i4')
          .toList();
      expect(remaining.length, 1);
      expect(remaining.single.itemId, 'i1');
      expect(remaining.single.slug, 'leg_press');
      expect(shortened.exercises.any((e) => e.isCardio), isFalse);
      final remainingMinutes = estimatePlanMinutes(remaining);
      expect(remainingMinutes, lessThanOrEqualTo(10));
      expect(
        shortened.estimatedMinutes,
        estimatePlanMinutes(shortened.exercises),
      );
      expect(shortened.title, '缩短版训练');
      expect(shortened.coachMessage, contains('已完成'));
      expect(shortened.coachMessage, contains('$remainingMinutes 分钟'));

      // All-strength plan with trailing completed exercise also prunes earlier
      // uncompleted items down to fit the 10-minute budget.
      const strengthOnlyPlan = WorkoutPlan(
        id: 'p_tail_done_strength',
        title: '全身力量',
        goalSummary: '测试乱序完成',
        coachMessage: '稳定',
        estimatedMinutes: 48,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            itemId: 's1',
            slug: 'leg_press',
            name: '腿举',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 60,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 's2',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 's3',
            slug: 'machine_leg_curl',
            name: '坐姿腿弯举',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 25,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 's4',
            slug: 'lat_pulldown',
            name: '高位下拉',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 35,
            cue: '',
          ),
        ],
      );

      final shortenedStrength = await planner.adjust(
        strengthOnlyPlan,
        const WorkoutAdjustmentRequest(type: 'shorten', remainingMinutes: 10),
        completedExerciseIndices: const {3},
      );
      expect(shortenedStrength.exercises.last.itemId, 's4');
      expect(shortenedStrength.exercises.last.sets, 3);
      final remainingStrength = shortenedStrength.exercises
          .where((e) => e.itemId != 's4')
          .toList();
      expect(remainingStrength.length, 1);
      expect(remainingStrength.single.itemId, 's1');
      expect(estimatePlanMinutes(remainingStrength), lessThanOrEqualTo(10));
    },
  );
}
