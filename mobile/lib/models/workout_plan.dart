import 'exercise_catalog.dart';

const int defaultStrengthSets = 4;
const int defaultStrengthReps = 12;

class WorkoutExercise {
  const WorkoutExercise({
    required this.slug,
    required this.name,
    required this.sets,
    required this.repsMin,
    required this.repsMax,
    required this.restSeconds,
    required this.loadKg,
    required this.cue,
    this.itemId,
    this.blockType = 'strength',
    this.targetDurationSeconds,
    this.targetRir = 3,
    this.loadBasis = 'explore',
    this.alternativeSlugs = const [],
  });

  final String slug;
  final String name;
  final int sets;
  final int repsMin;
  final int repsMax;
  final int restSeconds;
  final double loadKg;
  final String cue;
  final String? itemId;
  final String blockType;
  final int? targetDurationSeconds;
  final int targetRir;
  final String loadBasis;
  final List<String> alternativeSlugs;

  bool get isCardio => blockType == 'cardio' || isCardioExercise(slug);

  int get cardioMinutes {
    if (!isCardio) return 0;
    if (targetDurationSeconds != null && targetDurationSeconds! > 0) {
      return (targetDurationSeconds! / 60).round().clamp(1, 180);
    }
    return repsMax.clamp(1, 180);
  }

  String get repsLabel =>
      repsMin == repsMax ? '$repsMin 次' : '$repsMin–$repsMax 次';

  int get initialReps => isCardio
      ? cardioMinutes
      : (repsMin == repsMax
            ? repsMin
            : (repsMin <= defaultStrengthReps && repsMax >= defaultStrengthReps
                  ? defaultStrengthReps
                  : repsMin));

  WorkoutExercise copyWith({
    String? slug,
    String? name,
    int? sets,
    int? repsMin,
    int? repsMax,
    int? restSeconds,
    double? loadKg,
    String? cue,
    String? itemId,
    String? blockType,
    int? targetDurationSeconds,
    int? targetRir,
    String? loadBasis,
    List<String>? alternativeSlugs,
  }) => WorkoutExercise(
    slug: slug ?? this.slug,
    name: name ?? this.name,
    sets: sets ?? this.sets,
    repsMin: repsMin ?? this.repsMin,
    repsMax: repsMax ?? this.repsMax,
    restSeconds: restSeconds ?? this.restSeconds,
    loadKg: loadKg ?? this.loadKg,
    cue: cue ?? this.cue,
    itemId: itemId ?? this.itemId,
    blockType: blockType ?? this.blockType,
    targetDurationSeconds: targetDurationSeconds ?? this.targetDurationSeconds,
    targetRir: targetRir ?? this.targetRir,
    loadBasis: loadBasis ?? this.loadBasis,
    alternativeSlugs: alternativeSlugs ?? this.alternativeSlugs,
  );

  Map<String, dynamic> toJson() => {
    if (itemId != null) 'item_id': itemId,
    'exercise_slug': slug,
    'name': name,
    'block_type': blockType,
    'sets': sets,
    'reps_min': repsMin,
    'reps_max': repsMax,
    if (targetDurationSeconds != null)
      'target_duration_seconds': targetDurationSeconds,
    'target_rir': targetRir,
    'rest_seconds': restSeconds,
    if (loadKg > 0) 'suggested_load_kg': loadKg,
    'load_basis': loadBasis,
    'cue': cue,
    if (alternativeSlugs.isNotEmpty) 'alternative_slugs': alternativeSlugs,
  };

  factory WorkoutExercise.fromJson(Map<String, dynamic> json) {
    final slug = json['exercise_slug'] as String;
    final targetDuration = (json['target_duration_seconds'] as num?)?.toInt();
    final blockType =
        (json['block_type'] as String?) ??
        (isCardioExercise(slug) ? 'cardio' : 'strength');
    final repsMinDefault =
        blockType == 'cardio' && targetDuration != null && targetDuration >= 60
        ? (targetDuration / 60).round()
        : defaultStrengthReps;
    final repsMaxDefault =
        blockType == 'cardio' && targetDuration != null && targetDuration >= 60
        ? (targetDuration / 60).round()
        : defaultStrengthReps;
    return WorkoutExercise(
      slug: slug,
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? (json['name'] as String).trim()
          : exerciseNameForSlug(slug),
      sets:
          (json['sets'] as num?)?.toInt() ??
          (blockType == 'cardio' ? 1 : defaultStrengthSets),
      repsMin: (json['reps_min'] as num?)?.toInt() ?? repsMinDefault,
      repsMax: (json['reps_max'] as num?)?.toInt() ?? repsMaxDefault,
      restSeconds: (json['rest_seconds'] as num?)?.toInt() ??
          (blockType == 'cardio' ? 0 : 90),
      loadKg: (json['suggested_load_kg'] as num?)?.toDouble() ?? 0,
      cue: json['cue'] as String? ?? '',
      itemId: json['item_id']?.toString(),
      blockType: blockType,
      targetDurationSeconds: targetDuration,
      targetRir: (json['target_rir'] as num?)?.toInt() ?? 3,
      loadBasis: (json['load_basis'] as String?) ?? 'explore',
      alternativeSlugs:
          (json['alternative_slugs'] as List<dynamic>?)
              ?.map((item) => item.toString())
              .toList() ??
          const [],
    );
  }
}

class WorkoutPlan {
  const WorkoutPlan({
    required this.id,
    required this.title,
    required this.goalSummary,
    required this.coachMessage,
    required this.estimatedMinutes,
    required this.source,
    required this.exercises,
    this.sessionType = 'full_body',
    this.intensityGuidance = '',
    this.fallbackNotice,
  });

  final String id;
  final String title;
  final String goalSummary;
  final String coachMessage;
  final int estimatedMinutes;
  final String source;
  final List<WorkoutExercise> exercises;
  final String sessionType;
  final String intensityGuidance;
  final String? fallbackNotice;

  WorkoutPlan copyWith({
    String? id,
    String? title,
    String? goalSummary,
    String? coachMessage,
    int? estimatedMinutes,
    String? source,
    List<WorkoutExercise>? exercises,
    String? sessionType,
    String? intensityGuidance,
    String? fallbackNotice,
  }) => WorkoutPlan(
    id: id ?? this.id,
    title: title ?? this.title,
    goalSummary: goalSummary ?? this.goalSummary,
    coachMessage: coachMessage ?? this.coachMessage,
    estimatedMinutes: estimatedMinutes ?? this.estimatedMinutes,
    source: source ?? this.source,
    exercises: exercises ?? this.exercises,
    sessionType: sessionType ?? this.sessionType,
    intensityGuidance: intensityGuidance ?? this.intensityGuidance,
    fallbackNotice: fallbackNotice ?? this.fallbackNotice,
  );

  Map<String, dynamic> toJson() => {
    'plan_id': id,
    'title': title,
    'session_type': sessionType,
    'goal_summary': goalSummary,
    'coach_message': coachMessage,
    'estimated_minutes': estimatedMinutes,
    'intensity_guidance': intensityGuidance,
    'source': source,
    if (fallbackNotice != null) 'fallback_notice': fallbackNotice,
    'exercises': exercises.map((item) => item.toJson()).toList(),
  };

  factory WorkoutPlan.fromJson(Map<String, dynamic> json) => WorkoutPlan(
    id: (json['plan_id'] as String?) ?? 'plan_local',
    title: (json['title'] as String?) ?? '今日训练',
    sessionType: (json['session_type'] as String?) ?? 'full_body',
    goalSummary: (json['goal_summary'] as String?) ?? '',
    coachMessage: (json['coach_message'] as String?) ?? '',
    estimatedMinutes: (json['estimated_minutes'] as num?)?.toInt() ?? 40,
    intensityGuidance: (json['intensity_guidance'] as String?) ?? '',
    source: (json['source'] as String?) ?? 'local_fallback',
    fallbackNotice: json['fallback_notice'] as String?,
    exercises: ((json['exercises'] as List<dynamic>?) ?? const [])
        .map((item) => WorkoutExercise.fromJson(item as Map<String, dynamic>))
        .toList(),
  );

  factory WorkoutPlan.fromEnvelope(Map<String, dynamic> json) {
    final plan = json['plan'] as Map<String, dynamic>;
    return WorkoutPlan(
      id: plan['plan_id'] as String,
      title: plan['title'] as String,
      sessionType: (plan['session_type'] as String?) ?? 'full_body',
      goalSummary: plan['goal_summary'] as String,
      coachMessage: plan['coach_message'] as String,
      estimatedMinutes: (plan['estimated_minutes'] as num).toInt(),
      intensityGuidance: (plan['intensity_guidance'] as String?) ?? '',
      source: json['source'] as String? ?? 'remote',
      exercises: (plan['exercises'] as List<dynamic>)
          .map((item) => WorkoutExercise.fromJson(item as Map<String, dynamic>))
          .toList(),
    );
  }
}

sealed class PlanGenerationResult {
  const PlanGenerationResult();
}

class WorkoutPlanResult extends PlanGenerationResult {
  const WorkoutPlanResult(this.plan);

  final WorkoutPlan plan;
}

class StopGuidanceResult extends PlanGenerationResult {
  const StopGuidanceResult({required this.reasonCode, required this.message});

  final String reasonCode;
  final String message;
}

int estimatePlanMinutes(List<WorkoutExercise> exercises) {
  if (exercises.isEmpty) return 0;
  var totalSeconds = 0;
  for (final exercise in exercises) {
    if (exercise.isCardio) {
      totalSeconds += exercise.cardioMinutes * 60;
    } else {
      final workAndRest = exercise.sets * (45 + exercise.restSeconds);
      totalSeconds += workAndRest + 120;
    }
  }
  return (totalSeconds / 60).round().clamp(5, 180);
}

const exerciseNames = {
  'leg_press': '腿举',
  'machine_chest_press': '器械推胸',
  'lat_pulldown': '高位下拉',
  'machine_leg_curl': '坐姿腿弯举',
  'incline_treadmill_walk': '跑步机快走',
};

const exerciseAssets = {
  'leg_press': 'assets/exercises/leg_press.png',
  'machine_chest_press': 'assets/exercises/machine_chest_press.jpg',
  'lat_pulldown': 'assets/exercises/lat_pulldown.jpg',
  'machine_leg_curl': 'assets/exercises/machine_leg_curl.jpg',
  'incline_treadmill_walk': 'assets/exercises/incline_treadmill_walk.jpg',
};
