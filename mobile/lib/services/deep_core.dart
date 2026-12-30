import '../models/exercise_catalog.dart';
import '../models/workout_plan.dart';
import 'checkin_parser.dart';

TrainingStyle? trainingStyleFor(ParsedCheckIn? checkIn) {
  if (checkIn == null) return null;
  if (checkIn.wantsPilates) return TrainingStyle.matPilates;
  return checkIn.wantsDeepCore ? TrainingStyle.deepCore : null;
}

// The catalog's primary muscle alone cannot distinguish controlled mat work
// from weighted crunches, or pelvic stability from a machine leg workout.
const _matCues = {
  'ex_pelvic_tilt': '吸气让肋骨向两侧展开，呼气轻收下腹，缓慢前后滚动骨盆。',
  'ex_dead_bug': '呼气慢伸对侧手脚，吸气收回。腰部若拱起，缩小幅度。',
  'ex_pelvic_tilt_into_bridge': '呼气从尾骨开始慢慢卷起，吸气停留，再逐节落下。',
  'ex_side_lying_hip_adduction_male': '保持两侧髋骨上下对齐，呼气轻抬下侧腿，半程换边。',
  'ex_side_bridge_v_2': '前臂撑地，呼气轻抬髋，保持呼吸。可屈膝支撑，半程换边。',
  'ex_spine_twist': '坐骨均匀着地，吸气延展，呼气小幅转动胸廓，左右交替。',
  'ex_glute_bridge_march': '保持骨盆水平，呼气时交替抬脚。身体晃动就减小幅度。',
};

List<String> deepCoreCandidates({
  required Set<String> blockedTags,
  required Set<String> avoidedMuscles,
  required Set<String> excluded,
  bool gentle = false,
}) {
  if (avoidedMuscles.contains('核心')) return const [];
  final omit = {
    ...excluded,
    if (gentle ||
        blockedTags.contains('shoulder_overhead') ||
        avoidedMuscles.contains('肩部'))
      'ex_side_bridge_v_2',
    if (blockedTags.contains('shoulder_overhead')) 'ex_dead_bug',
    if (blockedTags.contains('lower_back_load') ||
        avoidedMuscles.contains('背部'))
      'ex_spine_twist',
    if (gentle ||
        blockedTags.contains('lower_back_load') ||
        blockedTags.contains('knee_stress'))
      'ex_glute_bridge_march',
    if (blockedTags.contains('knee_stress')) 'ex_pelvic_tilt_into_bridge',
  };
  return [
    for (final slug in _matCues.keys)
      if (!omit.contains(slug) &&
          isHomeBodyweightExerciseSlug(slug) &&
          !avoidedMuscles.contains(muscleForExercise(slug)) &&
          blockedTags.intersection(riskTagsForSlug(slug)).isEmpty)
        slug,
  ];
}

bool hasCoreMovement(Iterable<String> slugs) =>
    slugs.any((slug) => muscleForExercise(slug) == '核心');

bool matchesDeepCorePlan(WorkoutPlan plan, List<String> candidates) {
  final slugs = plan.exercises.map((e) => e.slug).toSet();
  if (plan.sessionType != 'mixed' ||
      !hasCoreMovement(slugs) ||
      slugs.length != plan.exercises.length ||
      slugs.length < candidates.length.clamp(1, 3)) {
    return false;
  }
  return plan.exercises.every(
    (ex) =>
        candidates.contains(ex.slug) &&
        ex.alternativeSlugs.every(candidates.contains) &&
        ex.blockType == 'core' &&
        ex.cue.trim().isNotEmpty &&
        ex.loadKg == 0 &&
        ex.sets >= 1 &&
        ex.sets <= 3 &&
        ex.restSeconds >= 15 &&
        ex.restSeconds <= 30 &&
        (ex.targetDurationSeconds ?? 0) >= 30 &&
        ex.targetDurationSeconds! <= 75,
  );
}

WorkoutExercise? deepCoreSwap(WorkoutExercise current, String slug) {
  final cue = _matCues[slug];
  if (cue == null) return null;
  return current.copyWith(
    slug: slug,
    name: exerciseNameForSlug(slug),
    cue: cue,
    blockType: 'core',
    loadKg: 0,
    loadBasis: 'explore',
    alternativeSlugs: const [],
    sets: current.sets.clamp(1, 3),
    targetDurationSeconds: (current.targetDurationSeconds ?? 45).clamp(30, 75),
    restSeconds: current.restSeconds.clamp(15, 30),
  );
}

WorkoutPlan localDeepCorePlan({
  required TrainingStyle style,
  required List<String> candidates,
  required int minutes,
  required bool gentle,
  String? notice,
}) {
  final id = DateTime.now().microsecondsSinceEpoch;
  final exercises = <WorkoutExercise>[];
  if (hasCoreMovement(candidates)) {
    // Keep a short session varied. Allocate actual work + rest, never fill a
    // long time budget by appending unrelated lifts or automatic cardio.
    final count = (minutes <= 10 ? 4 : 6).clamp(1, candidates.length);
    final budget = minutes * 60 ~/ count;
    final sets = budget < 80
        ? 1
        : gentle || budget < 175
        ? 2
        : 3;
    const rest = 20;
    final seconds = ((budget - (sets - 1) * rest) ~/ (5 * sets) * 5).clamp(
      30,
      gentle ? 45 : 60,
    );
    for (final slug in candidates.take(count)) {
      exercises.add(
        WorkoutExercise(
          itemId: 'mat_${id}_${exercises.length}',
          slug: slug,
          name: exerciseNameForSlug(slug),
          blockType: 'core',
          sets: sets,
          repsMin: 1,
          repsMax: 1,
          targetDurationSeconds: seconds,
          restSeconds: rest,
          loadKg: 0,
          cue: _matCues[slug]!,
        ),
      );
    }
  }
  return WorkoutPlan(
    id: 'local_$id',
    title: style.title,
    trainingStyle: style,
    sessionType: 'mixed',
    goalSummary: '通过呼吸、骨盆控制和四肢移动练习躯干稳定。',
    coachMessage: exercises.isEmpty
        ? '当前限制下没有匹配的深层核心动作，请先核对本次避开的部位和已屏蔽动作。'
        : '先仰卧做几次自然呼吸，感受肋骨向两侧展开。呼气时轻收下腹，动作放慢，保持呼吸。',
    intensityGuidance: '以呼吸顺畅、动作可控为准，出现疼痛就停止。',
    estimatedMinutes: estimatePlanMinutes(exercises),
    exercises: exercises,
    source: 'local_fallback',
    fallbackNotice: notice,
    sessionMaxMinutes: minutes,
  );
}
