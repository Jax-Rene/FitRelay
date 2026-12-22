import '../models/coach_chat.dart';
import '../models/coach_memory.dart';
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

abstract interface class CoachRemoteSync {
  Future<({List<CoachChatMessage> messages, List<CoachMemory> memories})>
  fetchCoachChat({int limit = 60});

  Future<KimoChatTurnResult> sendCoachChat({
    required String message,
    required String clientMessageId,
    Map<String, dynamic>? context,
    List<CoachMemory> clientMemories = const [],
  });

  Future<void> clearCoachChat();

  Future<List<CoachMemory>> fetchCoachMemories();

  Future<CoachMemory> upsertCoachMemory(CoachMemory memory);

  Future<void> deleteCoachMemory(String id);
}
