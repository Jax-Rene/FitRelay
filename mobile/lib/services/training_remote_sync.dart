import '../models/course_pack.dart';
import '../models/exercise_preset.dart';

abstract interface class TrainingRemoteSync {
  Future<List<WorkoutCoursePack>> fetchCoursePacks();

  Future<WorkoutCoursePack> upsertCoursePack(WorkoutCoursePack pack);

  Future<WorkoutCoursePack?> patchCoursePack(
    String id, {
    String? name,
    bool recordUse = false,
  });

  Future<void> deleteCoursePack(String id);

  Future<Map<String, ExerciseTrainingPreset>> fetchExercisePresets();

  Future<ExerciseTrainingPreset?> upsertExercisePreset(
    String slug, {
    double? loadKg,
    int? sets,
    int? restSeconds,
    bool clearLoadKg = false,
    bool clearSets = false,
    bool clearRestSeconds = false,
    int? updatedAtMs,
  });

  Future<void> deleteExercisePreset(String slug);
}
