import 'exercise_catalog.dart';
import 'workout_plan.dart';
import 'workout_record.dart';

class ExerciseTrainingPreset {
  const ExerciseTrainingPreset({
    required this.exerciseSlug,
    this.loadKg,
    this.sets,
    required this.updatedAtMs,
  });

  final String exerciseSlug;
  final double? loadKg;
  final int? sets;
  final int updatedAtMs;

  bool get hasAny => loadKg != null || sets != null;

  ExerciseTrainingPreset copyWith({
    double? loadKg,
    int? sets,
    bool clearLoadKg = false,
    bool clearSets = false,
    int? updatedAtMs,
  }) => ExerciseTrainingPreset(
    exerciseSlug: exerciseSlug,
    loadKg: clearLoadKg ? null : (loadKg ?? this.loadKg),
    sets: clearSets ? null : (sets ?? this.sets),
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
  );

  Map<String, dynamic> toJson() => {
    'exercise_slug': exerciseSlug,
    if (loadKg != null) 'load_kg': loadKg,
    if (sets != null) 'sets': sets,
    'updated_at_ms': updatedAtMs,
  };

  factory ExerciseTrainingPreset.fromJson(Map<String, dynamic> json) {
    final rawLoad = (json['load_kg'] as num?)?.toDouble();
    final rawSets = (json['sets'] as num?)?.toInt();
    return ExerciseTrainingPreset(
      exerciseSlug: (json['exercise_slug'] as String?)?.trim() ?? '',
      loadKg: rawLoad?.clamp(0.0, 500.0).toDouble(),
      sets: rawSets != null && rawSets > 0 ? rawSets.clamp(1, 8) : null,
      updatedAtMs:
          (json['updated_at_ms'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }
}

WorkoutExercise applyExercisePresetToExercise(
  WorkoutExercise exercise, {
  ExerciseTrainingPreset? preset,
  ExerciseCapability? capability,
}) {
  if (exercise.isCardio) return exercise;
  final nextSets =
      preset?.sets != null ? preset!.sets!.clamp(1, 8) : exercise.sets;
  double nextLoadKg = exercise.loadKg;
  String nextLoadBasis = exercise.loadBasis;

  if (preset?.loadKg != null) {
    if (preset!.loadKg! > 0) {
      nextLoadKg = preset.loadKg!;
      nextLoadBasis = 'user_input';
    } else {
      nextLoadKg = 0.0;
      nextLoadBasis = 'explore';
    }
  } else if (exercise.loadKg <= 0 &&
      capability != null &&
      capability.lastLoadKg > 0) {
    nextLoadKg = capability.lastLoadKg;
    nextLoadBasis = 'previous_session';
  }

  return exercise.copyWith(
    sets: nextSets,
    loadKg: nextLoadKg,
    loadBasis: nextLoadBasis,
  );
}

WorkoutPlan applyExercisePresetsToPlan(
  WorkoutPlan plan, {
  required Map<String, ExerciseTrainingPreset> presets,
  Map<String, ExerciseCapability> capabilities = const {},
  Set<String> skipSlugs = const {},
}) {
  var setsChanged = false;
  final updatedExercises = plan.exercises.map((ex) {
    if (ex.isCardio || skipSlugs.contains(ex.slug)) return ex;
    final hydrated = applyExercisePresetToExercise(
      ex,
      preset: presets[ex.slug],
      capability: capabilities[ex.slug],
    );
    if (hydrated.sets != ex.sets) {
      setsChanged = true;
    }
    return hydrated;
  }).toList();

  return plan.copyWith(
    exercises: updatedExercises,
    estimatedMinutes: setsChanged
        ? estimatePlanMinutes(updatedExercises)
        : plan.estimatedMinutes,
  );
}

WorkoutExercise buildExerciseFromCatalog(
  ExerciseCatalogEntry entry, {
  ExerciseTrainingPreset? preset,
  ExerciseCapability? capability,
  int? fallbackSets,
  String? itemId,
}) {
  if (isCardioExercise(entry.slug)) {
    return WorkoutExercise(
      itemId: itemId,
      slug: entry.slug,
      name: entry.name,
      blockType: 'cardio',
      sets: 1,
      repsMin: 15,
      repsMax: 15,
      targetDurationSeconds: 900,
      restSeconds: 0,
      loadKg: 0,
      loadBasis: 'explore',
      cue: entry.cue,
    );
  }

  final sets = (preset?.sets ?? fallbackSets ?? defaultStrengthSets).clamp(1, 8);
  double loadKg;
  String loadBasis;
  if (preset?.loadKg != null) {
    if (preset!.loadKg! > 0) {
      loadKg = preset.loadKg!;
      loadBasis = 'user_input';
    } else {
      loadKg = 0.0;
      loadBasis = 'explore';
    }
  } else if (capability != null && capability.lastLoadKg > 0) {
    loadKg = capability.lastLoadKg;
    loadBasis = 'previous_session';
  } else {
    loadKg = entry.defaultLoadKg;
    loadBasis = 'explore';
  }

  return WorkoutExercise(
    itemId: itemId,
    slug: entry.slug,
    name: entry.name,
    blockType: 'strength',
    sets: sets,
    repsMin: defaultStrengthReps,
    repsMax: defaultStrengthReps,
    restSeconds: entry.restSeconds,
    loadKg: loadKg,
    loadBasis: loadBasis,
    cue: entry.cue,
  );
}
