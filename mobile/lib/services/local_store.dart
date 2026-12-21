import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/coach_memory.dart';
import '../models/exercise_catalog.dart';
import '../models/exercise_preferences.dart';
import '../models/training_intent.dart';
import '../models/user_profile.dart';
import '../models/workout_record.dart';

class FitRelayStore {
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);
  static const _memoriesKey = 'coach_memories_v1';
  static const _lastIntentKey = 'last_training_intent_v1';
  static const _activeSessionKey = 'active_workout_session_v1';
  static const _capabilitiesKey = 'exercise_capabilities_v1';
  static const _muscleStatesKey = 'muscle_states_v1';
  static const _recordsKey = 'workout_records_v1';
  static const _exercisePrefsKey = 'exercise_preferences_v1';

  final WorkoutHistoryStore _historyStore = WorkoutHistoryStore();

  Future<UserProfile> loadProfile() async {
    final prefs = await SharedPreferences.getInstance();
    final birthdayMs = prefs.getInt('profile_birthday_ms');
    final note = prefs.getString('profile_note')?.trim();
    return UserProfile(
      sex: prefs.getString('profile_sex') ?? '男',
      birthday: birthdayMs != null
          ? DateTime.fromMillisecondsSinceEpoch(birthdayMs)
          : DateTime(1995, 7, 12),
      heightCm: prefs.getInt('profile_height_cm') ?? 175,
      weightKg: prefs.getInt('profile_weight_kg') ?? 70,
      experience: prefs.getString('profile_experience') ?? '练过一阵',
      limitation: prefs.getString('profile_limitation') ?? '暂无',
      defaultEnvironment: prefs.getString('profile_environment') ?? '商业健身房',
      coachingTone: prefs.getString('profile_coaching_tone') ?? '温和具体',
      spokenIntroduction: (note == null || note.isEmpty) ? null : note,
    );
  }

  Future<void> saveProfile(UserProfile profile) async {
    final prefs = await SharedPreferences.getInstance();
    await Future.wait([
      prefs.setString('profile_sex', profile.sex),
      prefs.setInt(
        'profile_birthday_ms',
        profile.birthday.millisecondsSinceEpoch,
      ),
      prefs.setInt('profile_height_cm', profile.heightCm),
      prefs.setInt('profile_weight_kg', profile.weightKg),
      prefs.setString('profile_experience', profile.experience),
      prefs.setString('profile_limitation', profile.limitation),
      prefs.setString('profile_environment', profile.defaultEnvironment),
      prefs.setString('profile_coaching_tone', profile.coachingTone),
      prefs.setString('profile_note', profile.spokenIntroduction ?? ''),
    ]);
  }

  Future<List<CoachMemory>> loadMemories() async {
    final prefs = await SharedPreferences.getInstance();
    final result = <CoachMemory>[];
    for (final raw in prefs.getStringList(_memoriesKey) ?? const []) {
      try {
        result.add(
          CoachMemory.fromJson(jsonDecode(raw) as Map<String, dynamic>),
        );
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    result.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return result;
  }

  Future<List<CoachMemory>> confirmedMemories() async {
    final all = await loadMemories();
    return all.where((item) => item.status == 'confirmed').toList();
  }

  Future<void> saveMemory(CoachMemory memory) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await loadMemories();
    final updated = [
      memory,
      ...current.where((item) => item.id != memory.id),
    ].map((item) => jsonEncode(item.toJson())).toList();
    await prefs.setStringList(_memoriesKey, updated);
  }

  Future<void> deleteMemory(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final current = await loadMemories();
    final updated = current
        .where((item) => item.id != id)
        .map((item) => jsonEncode(item.toJson()))
        .toList();
    await prefs.setStringList(_memoriesKey, updated);
  }

  Future<void> seedInitialMemoriesFromProfile(UserProfile profile) async {
    final existing = await loadMemories();
    final now = DateTime.now().millisecondsSinceEpoch;
    bool hasContent(String content) =>
        existing.any((m) => m.content.trim() == content.trim());

    if (profile.limitation.isNotEmpty && profile.limitation != '暂无') {
      final content = '避开容易加重${profile.limitation}负担的动作';
      if (!hasContent(content)) {
        await saveMemory(
          CoachMemory(
            id: 'mem_limit_$now',
            type: MemoryType.constraint,
            content: content,
            source: 'onboarding',
            confidence: 0.95,
            status: 'confirmed',
            createdAtMs: now,
            updatedAtMs: now,
          ),
        );
      }
    }

    final note = profile.spokenIntroduction?.trim() ?? '';
    if (note.isNotEmpty && !hasContent(note)) {
      await saveMemory(
        CoachMemory(
          id: 'mem_note_${now + 1}',
          type: MemoryType.preference,
          content: note,
          source: 'onboarding',
          confidence: 0.85,
          status: 'confirmed',
          createdAtMs: now,
          updatedAtMs: now,
        ),
      );
    }
  }

  Future<TrainingIntent?> loadLastIntent() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_lastIntentKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return TrainingIntent.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<void> saveLastIntent(TrainingIntent intent) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastIntentKey, jsonEncode(intent.toJson()));
  }

  Future<ActiveWorkoutSession?> loadActiveSession() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_activeSessionKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return ActiveWorkoutSession.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<void> saveActiveSession(ActiveWorkoutSession session) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_activeSessionKey, jsonEncode(session.toJson()));
  }

  Future<void> clearActiveSession() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_activeSessionKey);
    revision.value++;
  }

  Future<List<WorkoutRecord>> loadRecords() async {
    await _historyStore.migrateLegacyRecord();
    return _historyStore.load();
  }

  Future<void> updateRecordSummary({
    required String recordId,
    required String headline,
    required String factualMessage,
  }) async {
    final records = await _historyStore.load();
    final index = records.indexWhere((r) => r.id == recordId);
    if (index < 0) return;
    final updated = records[index].copyWith(
      headline: headline,
      factualMessage: factualMessage,
    );
    await _historyStore.save(updated);
    revision.value++;
  }

  Future<Map<String, ExerciseCapability>> loadCapabilities() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_capabilitiesKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final result = <String, ExerciseCapability>{};
      for (final entry in decoded.entries) {
        if (entry.value is Map<String, dynamic>) {
          result[entry.key] = ExerciseCapability.fromJson(
            entry.value as Map<String, dynamic>,
          );
        }
      }
      return result;
    } on FormatException {
      return {};
    } on TypeError {
      return {};
    }
  }

  Future<List<MuscleState>> loadMuscleStates() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_muscleStatesKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(MuscleState.fromJson)
          .toList();
    } on FormatException {
      return const [];
    } on TypeError {
      return const [];
    }
  }

  Future<ExercisePreferences> loadExercisePreferences({
    List<WorkoutRecord>? records,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final allRecords = records ?? await loadRecords();
    final completedCounts = _deriveCompletedWorkoutCounts(allRecords);
    final raw = prefs.getString(_exercisePrefsKey);
    if (raw == null || raw.isEmpty) {
      return ExercisePreferences(completedWorkoutCounts: completedCounts);
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return ExercisePreferences.fromJson(
        decoded,
        completedWorkoutCounts: completedCounts,
      );
    } on FormatException {
      return ExercisePreferences(completedWorkoutCounts: completedCounts);
    } on TypeError {
      return ExercisePreferences(completedWorkoutCounts: completedCounts);
    }
  }

  Future<void> _saveExercisePreferences(ExercisePreferences next) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_exercisePrefsKey, jsonEncode(next.toJson()));
    revision.value++;
  }

  Future<ExercisePreferences> toggleFrequentExercise(String slug) async {
    final current = await loadExercisePreferences();
    final pinned = {...current.pinnedFrequentSlugs};
    final unmarked = {...current.unmarkedFrequentSlugs};
    final disliked = {...current.dislikedSlugs};

    if (current.isFrequent(slug)) {
      pinned.remove(slug);
      if (current.usageCount(slug) > 0) {
        unmarked.add(slug);
      }
    } else {
      disliked.remove(slug);
      unmarked.remove(slug);
      pinned.add(slug);
    }

    final next = current.copyWith(
      dislikedSlugs: disliked,
      pinnedFrequentSlugs: pinned,
      unmarkedFrequentSlugs: unmarked,
    );
    await _saveExercisePreferences(next);
    return next;
  }

  Future<ExercisePreferences> toggleDislikedExercise(String slug) async {
    final current = await loadExercisePreferences();
    return setDislikedExercise(slug, !current.isDisliked(slug));
  }

  Future<ExercisePreferences> setDislikedExercise(
    String slug,
    bool disliked,
  ) async {
    final current = await loadExercisePreferences();
    final nextDisliked = {...current.dislikedSlugs};
    final pinned = {...current.pinnedFrequentSlugs};
    if (disliked) {
      nextDisliked.add(slug);
      pinned.remove(slug);
    } else {
      nextDisliked.remove(slug);
    }
    final next = current.copyWith(
      dislikedSlugs: nextDisliked,
      pinnedFrequentSlugs: pinned,
    );
    await _saveExercisePreferences(next);
    return next;
  }

  Future<ExercisePreferences> recordExerciseChoice(String slug) async {
    if (slug.trim().isEmpty) return loadExercisePreferences();
    final current = await loadExercisePreferences();
    final manualCounts = {...current.manualChoiceCounts};
    manualCounts[slug] = (manualCounts[slug] ?? 0) + 1;
    final disliked = {...current.dislikedSlugs}..remove(slug);
    final unmarked = {...current.unmarkedFrequentSlugs}..remove(slug);
    final next = current.copyWith(
      dislikedSlugs: disliked,
      unmarkedFrequentSlugs: unmarked,
      manualChoiceCounts: manualCounts,
    );
    await _saveExercisePreferences(next);
    return next;
  }

  static Map<String, int> _deriveCompletedWorkoutCounts(
    List<WorkoutRecord> records,
  ) {
    final counts = <String, int>{};
    for (final record in records) {
      final sessionSlugs = <String>{
        for (final entry in record.completedSetsByExercise.entries)
          if (entry.value > 0 && entry.key.trim().isNotEmpty) entry.key,
        for (final log in record.setLogs)
          if (log.exerciseSlug.trim().isNotEmpty) log.exerciseSlug,
      };
      for (final slug in sessionSlugs) {
        counts[slug] = (counts[slug] ?? 0) + 1;
      }
    }
    return counts;
  }

  Future<void> saveWorkoutAndDeriveStats(WorkoutRecord record) async {
    if (record.completedSets <= 0 || record.durationSeconds <= 0) return;
    await _historyStore.save(record);

    final prefs = await SharedPreferences.getInstance();
    final capabilities = await loadCapabilities();

    // Group set logs by exercise slug to compute latest capability.
    final bySlug = <String, List<CompletedSetLog>>{};
    for (final log in record.setLogs) {
      bySlug.putIfAbsent(log.exerciseSlug, () => []).add(log);
    }
    for (final entry in bySlug.entries) {
      final slug = entry.key;
      final logs = entry.value;
      if (logs.isEmpty) continue;
      final bestLog = logs.reduce(
        (a, b) => a.loadKg > b.loadKg
            ? a
            : (a.loadKg == b.loadKg && a.reps > b.reps ? a : b),
      );
      final efforts = logs.map((l) => l.effort).whereType<SetEffort>().toList();
      final typicalEffort = _dominantEffort(efforts);
      final previous = capabilities[slug];
      final easyCount = typicalEffort == SetEffort.easy
          ? (previous?.consecutiveEasyCount ?? 0) + 1
          : 0;
      final confidence = ((previous?.confidence ?? 0.4) + 0.15).clamp(0.4, 0.95);
      capabilities[slug] = ExerciseCapability(
        exerciseSlug: slug,
        lastLoadKg: bestLog.loadKg,
        lastReps: bestLog.reps,
        typicalEffort: typicalEffort ?? previous?.typicalEffort,
        consecutiveEasyCount: easyCount,
        confidence: confidence,
        lastPerformedAtMs: record.completedAt.millisecondsSinceEpoch,
      );
    }
    await prefs.setString(
      _capabilitiesKey,
      jsonEncode(capabilities.map((k, v) => MapEntry(k, v.toJson()))),
    );

    // Recompute MuscleState across recent 14d / 30d records.
    final allRecords = await _historyStore.load();
    final muscleStates = _computeMuscleStates(allRecords, record.completedAt);
    await prefs.setString(
      _muscleStatesKey,
      jsonEncode(muscleStates.map((s) => s.toJson()).toList()),
    );

    // Clear unmark flags for exercises the user actually performed so real training updates frequent list.
    final performedSlugs = <String>{
      for (final entry in record.completedSetsByExercise.entries)
        if (entry.value > 0 && entry.key.trim().isNotEmpty) entry.key,
      for (final log in record.setLogs)
        if (log.exerciseSlug.trim().isNotEmpty) log.exerciseSlug,
    };
    if (performedSlugs.isNotEmpty) {
      final currentPrefs = await loadExercisePreferences(records: allRecords);
      final nextUnmarked = {...currentPrefs.unmarkedFrequentSlugs}
        ..removeAll(performedSlugs);
      if (nextUnmarked.length != currentPrefs.unmarkedFrequentSlugs.length) {
        final nextPrefs = currentPrefs.copyWith(
          unmarkedFrequentSlugs: nextUnmarked,
        );
        await prefs.setString(_exercisePrefsKey, jsonEncode(nextPrefs.toJson()));
      }
    }
    revision.value++;
  }

  Future<void> deleteRecord(String recordId) async {
    await _historyStore.delete(recordId);
    final prefs = await SharedPreferences.getInstance();
    final allRecords = await _historyStore.load();

    final capabilities = _deriveCapabilities(allRecords);
    if (capabilities.isEmpty) {
      await prefs.remove(_capabilitiesKey);
    } else {
      await prefs.setString(
        _capabilitiesKey,
        jsonEncode(capabilities.map((k, v) => MapEntry(k, v.toJson()))),
      );
    }

    if (allRecords.isEmpty) {
      await prefs.remove(_muscleStatesKey);
    } else {
      final muscleStates = _computeMuscleStates(allRecords, DateTime.now());
      await prefs.setString(
        _muscleStatesKey,
        jsonEncode(muscleStates.map((s) => s.toJson()).toList()),
      );
    }
    revision.value++;
  }

  static Map<String, ExerciseCapability> _deriveCapabilities(
    List<WorkoutRecord> records,
  ) {
    final sorted = [...records]
      ..sort((a, b) => a.completedAt.compareTo(b.completedAt));
    final capabilities = <String, ExerciseCapability>{};
    for (final record in sorted) {
      final bySlug = <String, List<CompletedSetLog>>{};
      for (final log in record.setLogs) {
        bySlug.putIfAbsent(log.exerciseSlug, () => []).add(log);
      }
      for (final entry in bySlug.entries) {
        final slug = entry.key;
        final logs = entry.value;
        if (logs.isEmpty) continue;
        final bestLog = logs.reduce(
          (a, b) => a.loadKg > b.loadKg
              ? a
              : (a.loadKg == b.loadKg && a.reps > b.reps ? a : b),
        );
        final efforts =
            logs.map((l) => l.effort).whereType<SetEffort>().toList();
        final typicalEffort = _dominantEffort(efforts);
        final previous = capabilities[slug];
        final easyCount = typicalEffort == SetEffort.easy
            ? (previous?.consecutiveEasyCount ?? 0) + 1
            : 0;
        final confidence =
            ((previous?.confidence ?? 0.4) + 0.15).clamp(0.4, 0.95);
        capabilities[slug] = ExerciseCapability(
          exerciseSlug: slug,
          lastLoadKg: bestLog.loadKg,
          lastReps: bestLog.reps,
          typicalEffort: typicalEffort ?? previous?.typicalEffort,
          consecutiveEasyCount: easyCount,
          confidence: confidence,
          lastPerformedAtMs: record.completedAt.millisecondsSinceEpoch,
        );
      }
    }
    return capabilities;
  }

  static List<Map<String, String>> buildComparableHistory(
    List<CompletedSetLog> currentLogs,
    Map<String, ExerciseCapability> previousCapabilities,
  ) {
    if (currentLogs.isEmpty || previousCapabilities.isEmpty) return const [];
    final bySlug = <String, List<CompletedSetLog>>{};
    for (final log in currentLogs) {
      bySlug.putIfAbsent(log.exerciseSlug, () => []).add(log);
    }
    final facts = <Map<String, String>>[];
    for (final entry in bySlug.entries) {
      final previous = previousCapabilities[entry.key];
      if (previous == null || previous.lastLoadKg <= 0) continue;
      final logs = entry.value;
      final best = logs.reduce(
        (a, b) => a.loadKg > b.loadKg
            ? a
            : (a.loadKg == b.loadKg && a.reps > b.reps ? a : b),
      );
      final name = best.exerciseName.isNotEmpty
          ? best.exerciseName
          : exerciseNameForSlug(entry.key);
      if (best.loadKg == previous.lastLoadKg &&
          best.reps > previous.lastReps &&
          previous.lastReps > 0) {
        final diff = best.reps - previous.lastReps;
        facts.add({
          'exercise_slug': entry.key,
          'fact':
              '$name在相同 ${best.loadKg.toStringAsFixed(best.loadKg % 1 == 0 ? 0 : 1)} kg 下比上次多完成 $diff 次。',
        });
      } else if (best.loadKg > previous.lastLoadKg) {
        final prevStr = previous.lastLoadKg % 1 == 0
            ? previous.lastLoadKg.toStringAsFixed(0)
            : previous.lastLoadKg.toStringAsFixed(1);
        final currStr = best.loadKg % 1 == 0
            ? best.loadKg.toStringAsFixed(0)
            : best.loadKg.toStringAsFixed(1);
        facts.add({
          'exercise_slug': entry.key,
          'fact': '$name从上次 $prevStr kg 提升到 $currStr kg。',
        });
      }
      if (facts.length >= 3) break;
    }
    return facts;
  }

  Future<String> exportAllAsJson() async {
    final profile = await loadProfile();
    final memories = await loadMemories();
    final lastIntent = await loadLastIntent();
    final capabilities = await loadCapabilities();
    final muscleStates = await loadMuscleStates();
    final records = await loadRecords();
    final exercisePrefs = await loadExercisePreferences(records: records);
    final payload = {
      'schema_version': 2,
      'exported_at': DateTime.now().toIso8601String(),
      'profile': profile.toJson(),
      'memories': memories.map((m) => m.toJson()).toList(),
      'last_intent': lastIntent?.toJson(),
      'exercise_capabilities': capabilities.map((k, v) => MapEntry(k, v.toJson())),
      'exercise_preferences': exercisePrefs.toJson(),
      'muscle_states': muscleStates.map((s) => s.toJson()).toList(),
      'workout_records': records.map((r) => r.toJson()).toList(),
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  Future<void> clearAllData({bool keepLogin = true}) async {
    final prefs = await SharedPreferences.getInstance();
    final wasLoggedIn = prefs.getBool('local_session_active') ?? false;
    final token = prefs.getString('access_token');
    final origin = prefs.getString('access_token_origin');
    await prefs.remove(_memoriesKey);
    await prefs.remove(_lastIntentKey);
    await prefs.remove(_activeSessionKey);
    await prefs.remove(_capabilitiesKey);
    await prefs.remove(_muscleStatesKey);
    await prefs.remove(_recordsKey);
    await prefs.remove(_exercisePrefsKey);
    await prefs.remove('last_completed_sets');
    await prefs.remove('last_duration_seconds');
    await prefs.remove('last_completed_at_ms');
    if (!keepLogin) {
      await prefs.clear();
      if (token != null) await prefs.setString('access_token', token);
      if (origin != null) await prefs.setString('access_token_origin', origin);
    } else if (wasLoggedIn) {
      await prefs.setBool('local_session_active', true);
    }
    revision.value++;
  }

  static SetEffort? _dominantEffort(List<SetEffort> efforts) {
    if (efforts.isEmpty) return null;
    if (efforts.contains(SetEffort.heavy)) return SetEffort.heavy;
    final easyCount = efforts.where((e) => e == SetEffort.easy).length;
    final goodCount = efforts.where((e) => e == SetEffort.good).length;
    if (easyCount > goodCount) return SetEffort.easy;
    return SetEffort.good;
  }

  static List<MuscleState> _computeMuscleStates(
    List<WorkoutRecord> records,
    DateTime now,
  ) {
    final lastTrained = <String, int>{};
    final sets14d = <String, double>{};
    final sets30d = <String, double>{};

    for (final record in records) {
      final daysAgo = now.difference(record.completedAt).inDays;
      final ms = record.completedAt.millisecondsSinceEpoch;
      for (final entry in record.completedSetsByExercise.entries) {
        if (entry.value <= 0) continue;
        final muscle = muscleForExercise(entry.key);
        if (muscle == '有氧' || muscle == '全身') continue;
        final prev = lastTrained[muscle];
        if (prev == null || ms > prev) lastTrained[muscle] = ms;
        if (daysAgo <= 30) {
          sets30d.update(
            muscle,
            (v) => v + entry.value,
            ifAbsent: () => entry.value.toDouble(),
          );
        }
        if (daysAgo <= 14) {
          sets14d.update(
            muscle,
            (v) => v + entry.value,
            ifAbsent: () => entry.value.toDouble(),
          );
        }
      }
    }

    const coreMuscles = ['胸部', '背部', '腿部', '肩部', '二头', '三头', '核心'];
    return coreMuscles.map((muscle) {
      final lastMs = lastTrained[muscle];
      final days = lastMs == null
          ? 30
          : now
                .difference(DateTime.fromMillisecondsSinceEpoch(lastMs))
                .inDays
                .clamp(0, 90);
      final s14 = sets14d[muscle] ?? 0;
      final s30 = sets30d[muscle] ?? 0;
      final priority = (days * 3.0 + (12.0 - s14).clamp(0, 12) * 3.5).clamp(
        10.0,
        100.0,
      );
      return MuscleState(
        muscleGroup: muscle,
        lastTrainedAtMs: lastMs,
        effectiveSets14d: s14,
        effectiveSets30d: s30,
        priorityScore: double.parse(priority.toStringAsFixed(1)),
      );
    }).toList();
  }
}
