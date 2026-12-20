import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('saves workout logs, derives capabilities, muscle states, and comparable history', () async {
    final store = FitRelayStore();
    final day1 = DateTime(2026, 7, 10, 19);
    await store.saveWorkoutAndDeriveStats(
      WorkoutRecord(
        id: 'w1',
        completedAt: day1,
        durationSeconds: 1800,
        completedSets: 3,
        completedSetsByExercise: const {'lat_pulldown': 3},
        setLogs: [
          CompletedSetLog(
            exerciseSlug: 'lat_pulldown',
            exerciseName: '高位下拉',
            setIndex: 1,
            loadKg: 40,
            reps: 10,
            effort: SetEffort.easy,
            completedAtMs: day1.millisecondsSinceEpoch,
          ),
        ],
      ),
    );

    final caps = await store.loadCapabilities();
    expect(caps['lat_pulldown']?.lastLoadKg, 40);
    expect(caps['lat_pulldown']?.lastReps, 10);
    expect(caps['lat_pulldown']?.consecutiveEasyCount, 1);

    final states = await store.loadMuscleStates();
    final back = states.firstWhere((s) => s.muscleGroup == '背部');
    expect(back.effectiveSets14d, 3);

    final facts = FitRelayStore.buildComparableHistory(
      [
        CompletedSetLog(
          exerciseSlug: 'lat_pulldown',
          exerciseName: '高位下拉',
          setIndex: 1,
          loadKg: 40,
          reps: 13,
          effort: SetEffort.good,
          completedAtMs: day1.millisecondsSinceEpoch + 86400000,
        ),
      ],
      caps,
    );
    expect(facts, hasLength(1));
    expect(facts.single['fact'], contains('多完成 3 次'));
  });

  test('persists active session, memories, profile, and exports versioned JSON', () async {
    final store = FitRelayStore();
    await store.saveProfile(UserProfile(heightCm: 180, weightKg: 75, limitation: '腰背'));
    await store.seedInitialMemoriesFromProfile(
      UserProfile(heightCm: 180, weightKg: 75, limitation: '腰背'),
    );
    final memories = await store.loadMemories();
    expect(memories, isNotEmpty);
    expect(memories.first.type, MemoryType.constraint);

    await store.saveActiveSession(
      ActiveWorkoutSession(
        sessionId: 's1',
        plan: fallbackPlan(40),
        startedAtMs: 1000,
        currentExerciseIndex: 1,
        perExerciseSetIndex: const {0: 3, 1: 2},
        perExerciseLoadKg: const {0: 65, 1: 30},
        perExerciseReps: const {0: 12, 1: 10},
        perExerciseRestSeconds: const {0: 90, 1: 90},
        completedSetLogs: const [],
        skippedExerciseIndices: const [],
        updatedAtMs: 2000,
      ),
    );
    final loaded = await store.loadActiveSession();
    expect(loaded?.currentExerciseIndex, 1);
    expect(loaded?.perExerciseSetIndex[1], 2);

    final exported = jsonDecode(await store.exportAllAsJson()) as Map<String, dynamic>;
    expect(exported['schema_version'], 2);
    expect((exported['profile'] as Map<String, dynamic>)['height_cm'], 180);
    expect((exported['memories'] as List<dynamic>), isNotEmpty);

    await store.deleteMemory(memories.first.id);
    expect(await store.loadMemories(), isEmpty);
  });
}
