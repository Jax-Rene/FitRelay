import 'exercise_catalog.dart';

const int defaultStrengthSets = 4;
const int defaultStrengthReps = 12;

/// Keep the exact imported duration selectable alongside the common choices.
List<int> restDurationOptions(int current) => <int>{
  0,
  15,
  30,
  45,
  60,
  75,
  90,
  120,
  150,
  180,
  current.clamp(0, 600),
}.toList()..sort();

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
    this.cueIsCourseNote = false,
    this.itemId,
    this.blockType = 'strength',
    this.targetDurationSeconds,
    this.targetRir = 3,
    this.loadBasis = 'explore',
    this.customMuscle,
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
  final bool cueIsCourseNote;
  final String? itemId;
  final String blockType;
  final int? targetDurationSeconds;
  final int targetRir;
  final String loadBasis;
  final String? customMuscle;

  final List<String> alternativeSlugs;

  String get primaryMuscle {
    if (isCardio) return '有氧';
    if (slug.startsWith('custom_') &&
        exerciseMuscleOrder.contains(customMuscle)) {
      return customMuscle!;
    }
    return muscleForExercise(slug);
  }

  bool get isCardio => blockType == 'cardio' || isCardioExercise(slug);

  bool get isTimed => isCardio || (targetDurationSeconds ?? 0) > 0;

  /// Only surface cue text in plan/workout views when it came from an imported course note.
  String get courseNote => cueIsCourseNote ? cue.trim() : '';

  /// Preserve second-based targets even when older plans keep a minutes field.
  int timedSeconds(int minutes) {
    final exact = targetDurationSeconds;
    if (exact != null && exact > 0 && minutes == initialReps) {
      return exact.clamp(1, 10800);
    }
    return minutes.clamp(1, 180) * 60;
  }

  int get cardioMinutes {
    if (!isCardio) return 0;
    if (targetDurationSeconds != null && targetDurationSeconds! > 0) {
      return (targetDurationSeconds! / 60).round().clamp(1, 180);
    }
    return repsMax.clamp(1, 180);
  }

  String get repsLabel =>
      repsMin == repsMax ? '$repsMin 次' : '$repsMin–$repsMax 次';

  int get initialReps => isTimed
      ? (isCardio
            ? cardioMinutes
            : (targetDurationSeconds! / 60).round().clamp(1, 180))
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
    bool? cueIsCourseNote,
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
    cueIsCourseNote:
        cueIsCourseNote ??
        ((slug == null || slug == this.slug) && cue == null
            ? this.cueIsCourseNote
            : false),
    itemId: itemId ?? this.itemId,
    blockType: blockType ?? this.blockType,
    targetDurationSeconds: targetDurationSeconds ?? this.targetDurationSeconds,
    targetRir: targetRir ?? this.targetRir,
    loadBasis: loadBasis ?? this.loadBasis,
    customMuscle: slug == null || slug == this.slug ? customMuscle : null,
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
    if (customMuscle != null) 'custom_muscle': customMuscle,
    'cue': cue,
    if (cueIsCourseNote) 'cue_is_course_note': true,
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
      restSeconds:
          (json['rest_seconds'] as num?)?.toInt() ??
          (blockType == 'cardio' ? 0 : 90),
      loadKg: (json['suggested_load_kg'] as num?)?.toDouble() ?? 0,
      cue: json['cue'] as String? ?? '',
      cueIsCourseNote: json['cue_is_course_note'] == true,
      itemId: json['item_id']?.toString(),
      blockType: blockType,
      targetDurationSeconds: targetDuration,
      targetRir: (json['target_rir'] as num?)?.toInt() ?? 3,
      loadBasis: (json['load_basis'] as String?) ?? 'explore',
      customMuscle: json['custom_muscle'] is String
          ? json['custom_muscle'] as String
          : null,
      alternativeSlugs:
          (json['alternative_slugs'] as List<dynamic>?)
              ?.map((item) => item.toString())
              .toList() ??
          const [],
    );
  }
}

const Set<String> _canonicalSessionFocusCodes = {
  'chest',
  'back',
  'legs',
  'shoulders',
  'arms',
  'biceps',
  'triceps',
  'core',
  'cardio',
};

const Map<String, String> _sessionFocusAliases = {
  'chest': 'chest',
  '胸': 'chest',
  '胸部': 'chest',
  '胸肌': 'chest',
  'back': 'back',
  '背': 'back',
  '背部': 'back',
  '背肌': 'back',
  'legs': 'legs',
  'lower_body': 'legs',
  '腿': 'legs',
  '腿部': 'legs',
  '下肢': 'legs',
  'shoulders': 'shoulders',
  '肩': 'shoulders',
  '肩部': 'shoulders',
  '肩膀': 'shoulders',
  'arms': 'arms',
  '手臂': 'arms',
  'biceps': 'biceps',
  '二头': 'biceps',
  'triceps': 'triceps',
  '三头': 'triceps',
  'core': 'core',
  '核心': 'core',
  '腹': 'core',
  '腹部': 'core',
  '腹肌': 'core',
  'cardio': 'cardio',
  '有氧': 'cardio',
};

const Set<String> _canonicalSessionRiskTags = {
  'lower_back_load',
  'knee_stress',
  'shoulder_overhead',
  'wrist_load',
};

/// Normalizes explicit avoided focus inputs into canonical focus codes so raw
/// user text is never persisted in local plan context.
List<String> normalizeSessionAvoidedFocus(Iterable<String> rawCodes) {
  final normalized = <String>[];
  final seen = <String>{};
  for (final raw in rawCodes) {
    final key = raw.trim().toLowerCase();
    final canonical = _sessionFocusAliases[key];
    if (canonical != null &&
        _canonicalSessionFocusCodes.contains(canonical) &&
        seen.add(canonical)) {
      normalized.add(canonical);
    }
  }
  return normalized;
}

/// Normalizes temporary discomfort areas or risk tags into canonical risk tags.
List<String> normalizeSessionBlockedRiskTags(Iterable<String> rawAreasOrTags) {
  final tags = normalizeAreaToRiskTags(rawAreasOrTags);
  return [
    for (final tag in tags)
      if (_canonicalSessionRiskTags.contains(tag)) tag,
  ];
}

/// Normalizes an optional session minute cap into a valid positive range.
int? normalizeSessionMaxMinutes(num? rawMinutes) {
  if (rawMinutes == null || !rawMinutes.isFinite) return null;
  final value = rawMinutes.round();
  if (value <= 0) return null;
  return value.clamp(5, 180);
}

/// A specific request stays with this session, not the user's permanent profile.
enum TrainingStyle {
  matPilates('mat_pilates', '垫上普拉提 · 深层核心'),
  deepCore('deep_core', '深层核心稳定训练');

  const TrainingStyle(this.code, this.title);
  final String code;
  final String title;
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
    this.trainingStyle,
    this.intensityGuidance = '',
    this.fallbackNotice,
    this.sessionAvoidedFocus = const [],
    this.sessionBlockedRiskTags = const [],
    this.sessionMaxMinutes,
    this.sessionAvoidRunning = false,
  });

  final String id;
  final String title;
  final String goalSummary;
  final String coachMessage;
  final int estimatedMinutes;
  final String source;
  final List<WorkoutExercise> exercises;
  final String sessionType;
  final TrainingStyle? trainingStyle;
  final String intensityGuidance;
  final String? fallbackNotice;
  // Local-only session context persisted in cache and excluded from HTTP payloads.
  final List<String> sessionAvoidedFocus;
  final List<String> sessionBlockedRiskTags;
  final int? sessionMaxMinutes;
  final bool sessionAvoidRunning;

  WorkoutPlan copyWith({
    String? id,
    String? title,
    String? goalSummary,
    String? coachMessage,
    int? estimatedMinutes,
    String? source,
    List<WorkoutExercise>? exercises,
    String? sessionType,
    TrainingStyle? trainingStyle,
    String? intensityGuidance,
    String? fallbackNotice,
    List<String>? sessionAvoidedFocus,
    List<String>? sessionBlockedRiskTags,
    int? sessionMaxMinutes,
    bool clearSessionMaxMinutes = false,
    bool? sessionAvoidRunning,
  }) => WorkoutPlan(
    id: id ?? this.id,
    title: title ?? this.title,
    goalSummary: goalSummary ?? this.goalSummary,
    coachMessage: coachMessage ?? this.coachMessage,
    estimatedMinutes: estimatedMinutes ?? this.estimatedMinutes,
    source: source ?? this.source,
    exercises: exercises ?? this.exercises,
    sessionType: sessionType ?? this.sessionType,
    trainingStyle: trainingStyle ?? this.trainingStyle,
    intensityGuidance: intensityGuidance ?? this.intensityGuidance,
    fallbackNotice: fallbackNotice ?? this.fallbackNotice,
    sessionAvoidedFocus: sessionAvoidedFocus == null
        ? this.sessionAvoidedFocus
        : normalizeSessionAvoidedFocus(sessionAvoidedFocus),
    sessionBlockedRiskTags: sessionBlockedRiskTags == null
        ? this.sessionBlockedRiskTags
        : normalizeSessionBlockedRiskTags(sessionBlockedRiskTags),
    sessionMaxMinutes: clearSessionMaxMinutes
        ? null
        : (sessionMaxMinutes == null
              ? this.sessionMaxMinutes
              : normalizeSessionMaxMinutes(sessionMaxMinutes)),
    sessionAvoidRunning: sessionAvoidRunning ?? this.sessionAvoidRunning,
  );

  Map<String, dynamic> toJson({bool includeLocal = true}) {
    final avoidedFocus = includeLocal
        ? normalizeSessionAvoidedFocus(sessionAvoidedFocus)
        : const <String>[];
    final blockedRiskTags = includeLocal
        ? normalizeSessionBlockedRiskTags(sessionBlockedRiskTags)
        : const <String>[];
    final maxMinutes = includeLocal
        ? normalizeSessionMaxMinutes(sessionMaxMinutes)
        : null;
    final avoidRunning = includeLocal && sessionAvoidRunning;
    return {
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
      if (includeLocal &&
          (avoidedFocus.isNotEmpty ||
              trainingStyle != null ||
              blockedRiskTags.isNotEmpty ||
              maxMinutes != null ||
              avoidRunning))
        'local_context': {
          'training_style': ?trainingStyle?.code,
          if (avoidedFocus.isNotEmpty) 'avoided_focus': avoidedFocus,
          if (blockedRiskTags.isNotEmpty) 'blocked_risk_tags': blockedRiskTags,
          'max_minutes': ?maxMinutes,
          if (avoidRunning) 'avoid_running': true,
        },
    };
  }

  static ({
    TrainingStyle? trainingStyle,
    List<String> avoidedFocus,
    List<String> blockedRiskTags,
    int? maxMinutes,
    bool avoidRunning,
  })
  _parseLocalContext(Object? rawContext) {
    if (rawContext is! Map) {
      return (
        trainingStyle: null,
        avoidedFocus: const [],
        blockedRiskTags: const [],
        maxMinutes: null,
        avoidRunning: false,
      );
    }
    List<String> readStrings(Object? value) {
      if (value is! List) return const [];
      return [
        for (final item in value)
          if (item is String) item,
      ];
    }

    final avoidedFocus = <String>[];
    final seenFocus = <String>{};
    for (final item in readStrings(rawContext['avoided_focus'])) {
      final code = item.trim().toLowerCase();
      if (_canonicalSessionFocusCodes.contains(code) && seenFocus.add(code)) {
        avoidedFocus.add(code);
      }
    }

    final blockedRiskTags = <String>[];
    final seenTags = <String>{};
    for (final item in readStrings(rawContext['blocked_risk_tags'])) {
      final tag = item.trim().toLowerCase();
      if (_canonicalSessionRiskTags.contains(tag) && seenTags.add(tag)) {
        blockedRiskTags.add(tag);
      }
    }

    final rawMax = rawContext['max_minutes'];
    final maxMinutes = rawMax is num
        ? normalizeSessionMaxMinutes(rawMax)
        : null;
    final avoidRunning = rawContext['avoid_running'] == true;
    return (
      trainingStyle: TrainingStyle.values
          .where((style) => style.code == rawContext['training_style'])
          .firstOrNull,
      avoidedFocus: avoidedFocus,
      blockedRiskTags: blockedRiskTags,
      maxMinutes: maxMinutes,
      avoidRunning: avoidRunning,
    );
  }

  factory WorkoutPlan.fromJson(Map<String, dynamic> json) {
    final localContext = _parseLocalContext(json['local_context']);
    return WorkoutPlan(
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
      sessionAvoidedFocus: localContext.avoidedFocus,
      trainingStyle: localContext.trainingStyle,
      sessionBlockedRiskTags: localContext.blockedRiskTags,
      sessionMaxMinutes: localContext.maxMinutes,
      sessionAvoidRunning: localContext.avoidRunning,
    );
  }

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
    if (exercise.isTimed) {
      totalSeconds +=
          exercise.timedSeconds(exercise.initialReps) * exercise.sets +
          (exercise.sets - 1).clamp(0, 8) * exercise.restSeconds;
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
