import 'dart:convert';

import '../services/account_preferences.dart';
import 'set_timer.dart';
import 'workout_plan.dart';

enum SetEffort {
  easy('easy', '轻松'),
  good('good', '合适'),
  heavy('heavy', '偏重');

  const SetEffort(this.code, this.label);

  final String code;
  final String label;

  static SetEffort? fromCode(String? code) {
    if (code == null || code.isEmpty) return null;
    for (final value in SetEffort.values) {
      if (value.code == code) return value;
    }
    return null;
  }
}

class CompletedSetLog {
  const CompletedSetLog({
    required this.exerciseSlug,
    required this.exerciseName,
    required this.setIndex,
    required this.loadKg,
    required this.reps,
    required this.completedAtMs,
    this.durationSeconds,
    this.effort,
    this.note,
  });

  final String exerciseSlug;
  final String exerciseName;
  final int setIndex;
  final double loadKg;
  final int reps;
  final int? durationSeconds;
  final SetEffort? effort;
  final int completedAtMs;
  final String? note;

  Map<String, dynamic> toJson() => {
    'exercise_slug': exerciseSlug,
    'exercise_name': exerciseName,
    'set_index': setIndex,
    'load_kg': loadKg,
    'reps': reps,
    if (durationSeconds != null && durationSeconds! > 0)
      'duration_seconds': durationSeconds,
    if (effort != null) 'effort': effort!.code,
    'completed_at_ms': completedAtMs,
    if (note != null && note!.isNotEmpty) 'note': note,
  };

  factory CompletedSetLog.fromJson(Map<String, dynamic> json) =>
      CompletedSetLog(
        exerciseSlug: (json['exercise_slug'] as String?) ?? '',
        exerciseName: (json['exercise_name'] as String?) ?? '',
        setIndex: (json['set_index'] as num?)?.toInt() ?? 1,
        loadKg: (json['load_kg'] as num?)?.toDouble() ?? 0,
        reps: (json['reps'] as num?)?.toInt() ?? 0,
        durationSeconds: _parseOptionalPositiveInt(json['duration_seconds']),
        effort: SetEffort.fromCode(json['effort'] as String?),
        completedAtMs:
            (json['completed_at_ms'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch,
        note: json['note'] as String?,
      );

  static int? _parseOptionalPositiveInt(Object? raw) {
    if (raw is int) return raw > 0 ? raw : null;
    if (raw is double &&
        raw.isFinite &&
        raw > 0 &&
        raw <= 9007199254740991.0 &&
        raw == raw.truncateToDouble()) {
      return raw.toInt();
    }
    return null;
  }
}

class ExerciseCapability {
  const ExerciseCapability({
    required this.exerciseSlug,
    required this.lastLoadKg,
    required this.lastReps,
    required this.consecutiveEasyCount,
    required this.confidence,
    required this.lastPerformedAtMs,
    this.lastSets = 0,
    this.typicalEffort,
  });

  final String exerciseSlug;
  final double lastLoadKg;
  final int lastReps;
  final int lastSets;
  final SetEffort? typicalEffort;
  final int consecutiveEasyCount;
  final double confidence;
  final int lastPerformedAtMs;

  ExerciseCapability copyWith({
    double? lastLoadKg,
    int? lastReps,
    int? lastSets,
    SetEffort? typicalEffort,
    int? consecutiveEasyCount,
    double? confidence,
    int? lastPerformedAtMs,
  }) => ExerciseCapability(
    exerciseSlug: exerciseSlug,
    lastLoadKg: lastLoadKg ?? this.lastLoadKg,
    lastReps: lastReps ?? this.lastReps,
    lastSets: lastSets ?? this.lastSets,
    typicalEffort: typicalEffort ?? this.typicalEffort,
    consecutiveEasyCount: consecutiveEasyCount ?? this.consecutiveEasyCount,
    confidence: confidence ?? this.confidence,
    lastPerformedAtMs: lastPerformedAtMs ?? this.lastPerformedAtMs,
  );

  Map<String, dynamic> toJson() => {
    'exercise_slug': exerciseSlug,
    'last_load_kg': lastLoadKg,
    'last_reps': lastReps,
    if (lastSets > 0) 'last_sets': lastSets,
    if (typicalEffort != null) 'typical_effort': typicalEffort!.code,
    'consecutive_easy_count': consecutiveEasyCount,
    'confidence': confidence,
    'last_performed_at_ms': lastPerformedAtMs,
  };

  Map<String, dynamic> toApiJson(DateTime now) {
    final days = now
        .difference(DateTime.fromMillisecondsSinceEpoch(lastPerformedAtMs))
        .inDays
        .clamp(0, 3650);
    return {
      'exercise_slug': exerciseSlug,
      if (lastLoadKg > 0) 'last_load_kg': lastLoadKg,
      if (lastReps > 0) 'last_reps': lastReps,
      if (lastSets > 0) 'last_sets': lastSets,
      if (typicalEffort != null) 'typical_effort': typicalEffort!.code,
      'days_since_last_performed': days,
      'confidence': confidence,
    };
  }

  factory ExerciseCapability.fromJson(Map<String, dynamic> json) =>
      ExerciseCapability(
        exerciseSlug: (json['exercise_slug'] as String?) ?? '',
        lastLoadKg: (json['last_load_kg'] as num?)?.toDouble() ?? 0,
        lastReps: (json['last_reps'] as num?)?.toInt() ?? 0,
        lastSets: (json['last_sets'] as num?)?.toInt() ?? 0,
        typicalEffort: SetEffort.fromCode(json['typical_effort'] as String?),
        consecutiveEasyCount:
            (json['consecutive_easy_count'] as num?)?.toInt() ?? 0,
        confidence: ((json['confidence'] as num?)?.toDouble() ?? 0.5).clamp(
          0,
          1,
        ),
        lastPerformedAtMs:
            (json['last_performed_at_ms'] as num?)?.toInt() ??
            DateTime.now().millisecondsSinceEpoch,
      );
}

class MuscleState {
  const MuscleState({
    required this.muscleGroup,
    required this.effectiveSets14d,
    required this.effectiveSets30d,
    required this.priorityScore,
    this.lastTrainedAtMs,
  });

  final String muscleGroup;
  final int? lastTrainedAtMs;
  final double effectiveSets14d;
  final double effectiveSets30d;
  final double priorityScore;

  Map<String, dynamic> toJson() => {
    'muscle_group': muscleGroup,
    if (lastTrainedAtMs != null) 'last_trained_at_ms': lastTrainedAtMs,
    'effective_sets_14d': effectiveSets14d,
    'effective_sets_30d': effectiveSets30d,
    'priority_score': priorityScore,
  };

  Map<String, dynamic> toApiJson(DateTime now) {
    final days = lastTrainedAtMs == null
        ? null
        : now
              .difference(DateTime.fromMillisecondsSinceEpoch(lastTrainedAtMs!))
              .inDays
              .clamp(0, 3650);
    return {
      'muscle_group': muscleGroup,
      'days_since_last_trained': ?days,
      'effective_sets_14d': effectiveSets14d,
      'priority_score': priorityScore,
    };
  }

  factory MuscleState.fromJson(Map<String, dynamic> json) => MuscleState(
    muscleGroup: (json['muscle_group'] as String?) ?? '',
    lastTrainedAtMs: (json['last_trained_at_ms'] as num?)?.toInt(),
    effectiveSets14d: (json['effective_sets_14d'] as num?)?.toDouble() ?? 0,
    effectiveSets30d: (json['effective_sets_30d'] as num?)?.toDouble() ?? 0,
    priorityScore: ((json['priority_score'] as num?)?.toDouble() ?? 50).clamp(
      0,
      100,
    ),
  );
}

class ActiveWorkoutSession {
  const ActiveWorkoutSession({
    required this.sessionId,
    required this.plan,
    required this.startedAtMs,
    required this.currentExerciseIndex,
    required this.perExerciseSetIndex,
    this.completedSetsBySlot,
    this.lastLogIndexBySlot,
    required this.perExerciseLoadKg,
    required this.perExerciseReps,
    required this.perExerciseRestSeconds,
    required this.completedSetLogs,
    required this.skippedExerciseIndices,
    required this.updatedAtMs,
    this.restEndsAtMs,
    this.setTimer,
    this.customCardioSlugs = const {},
  });

  final String sessionId;
  final WorkoutPlan plan;
  final int startedAtMs;
  final int currentExerciseIndex;
  final Map<int, int> perExerciseSetIndex;
  // Absent only in legacy sessions. Slugs cannot distinguish repeated exercises
  // or sets performed before replacing a movement.
  final Map<int, int>? completedSetsBySlot;
  // Local-only index of the last CompletedSetLog recorded for each slot.
  // Absent in legacy sessions.
  final Map<int, int>? lastLogIndexBySlot;
  final Map<int, double> perExerciseLoadKg;
  final Map<int, int> perExerciseReps;
  final Map<int, int> perExerciseRestSeconds;
  final List<CompletedSetLog> completedSetLogs;
  final List<int> skippedExerciseIndices;
  final int? restEndsAtMs;
  final SetTimer? setTimer;
  // Session-local metadata for logged cardio outside the bundled catalog.
  // A replaced slot can no longer provide the former exercise's type.
  final Set<String> customCardioSlugs;
  final int updatedAtMs;

  int get completedSets => completedSetLogs.length;

  ActiveWorkoutSession copyWith({
    WorkoutPlan? plan,
    int? currentExerciseIndex,
    Map<int, int>? perExerciseSetIndex,
    Map<int, int>? completedSetsBySlot,
    Map<int, int>? lastLogIndexBySlot,
    Map<int, double>? perExerciseLoadKg,
    Map<int, int>? perExerciseReps,
    Map<int, int>? perExerciseRestSeconds,
    List<CompletedSetLog>? completedSetLogs,
    List<int>? skippedExerciseIndices,
    int? restEndsAtMs,
    bool clearRestEndsAt = false,
    SetTimer? setTimer,
    bool clearSetTimer = false,
    int? updatedAtMs,
  }) => ActiveWorkoutSession(
    sessionId: sessionId,
    plan: plan ?? this.plan,
    startedAtMs: startedAtMs,
    currentExerciseIndex: currentExerciseIndex ?? this.currentExerciseIndex,
    perExerciseSetIndex: perExerciseSetIndex ?? this.perExerciseSetIndex,
    completedSetsBySlot: completedSetsBySlot ?? this.completedSetsBySlot,
    lastLogIndexBySlot: lastLogIndexBySlot ?? this.lastLogIndexBySlot,
    perExerciseLoadKg: perExerciseLoadKg ?? this.perExerciseLoadKg,
    perExerciseReps: perExerciseReps ?? this.perExerciseReps,
    perExerciseRestSeconds:
        perExerciseRestSeconds ?? this.perExerciseRestSeconds,
    completedSetLogs: completedSetLogs ?? this.completedSetLogs,
    skippedExerciseIndices:
        skippedExerciseIndices ?? this.skippedExerciseIndices,
    restEndsAtMs: clearRestEndsAt ? null : (restEndsAtMs ?? this.restEndsAtMs),
    customCardioSlugs: customCardioSlugs,
    setTimer: clearSetTimer ? null : (setTimer ?? this.setTimer),
    updatedAtMs: updatedAtMs ?? DateTime.now().millisecondsSinceEpoch,
  );

  Map<String, dynamic> toJson() => {
    'session_id': sessionId,
    'plan': plan.toJson(),
    'started_at_ms': startedAtMs,
    'current_exercise_index': currentExerciseIndex,
    'per_exercise_set_index': perExerciseSetIndex.map(
      (k, v) => MapEntry('$k', v),
    ),
    'per_exercise_load_kg': perExerciseLoadKg.map((k, v) => MapEntry('$k', v)),
    'per_exercise_reps': perExerciseReps.map((k, v) => MapEntry('$k', v)),
    'per_exercise_rest_seconds': perExerciseRestSeconds.map(
      (k, v) => MapEntry('$k', v),
    ),
    if (completedSetsBySlot != null)
      'completed_sets_by_slot': completedSetsBySlot!.map(
        (k, v) => MapEntry('$k', v),
      ),
    if (lastLogIndexBySlot != null)
      'last_log_index_by_slot': lastLogIndexBySlot!.map(
        (k, v) => MapEntry('$k', v),
      ),
    'completed_set_logs': completedSetLogs.map((log) => log.toJson()).toList(),
    'skipped_exercise_indices': skippedExerciseIndices,
    if (restEndsAtMs != null) 'rest_ends_at_ms': restEndsAtMs,
    if (setTimer != null) 'set_timer': setTimer!.toJson(),
    if (customCardioSlugs.isNotEmpty)
      'custom_cardio_slugs': customCardioSlugs.toList(),
    'updated_at_ms': updatedAtMs,
  };

  factory ActiveWorkoutSession.fromJson(Map<String, dynamic> json) {
    Map<int, int> parseIntMap(String key, {bool nonNegativeOnly = false}) {
      final raw = json[key];
      if (raw is! Map) return <int, int>{};
      final map = <int, int>{};
      for (final entry in raw.entries) {
        final k = int.tryParse(entry.key.toString());
        final rawValue = entry.value;
        final v = rawValue is num && rawValue.isFinite
            ? rawValue.toInt()
            : null;
        if (k != null &&
            v != null &&
            (!nonNegativeOnly || (k >= 0 && v >= 0))) {
          map[k] = v;
        }
      }
      return map;
    }

    Map<int, double> parseDoubleMap(String key) {
      final raw = json[key] as Map<String, dynamic>? ?? const {};
      final map = <int, double>{};
      for (final entry in raw.entries) {
        final k = int.tryParse(entry.key);
        final v = (entry.value as num?)?.toDouble();
        if (k != null && v != null) map[k] = v;
      }
      return map;
    }

    return ActiveWorkoutSession(
      sessionId: (json['session_id'] as String?) ?? 'session_recovered',
      plan: WorkoutPlan.fromJson(json['plan'] as Map<String, dynamic>),
      startedAtMs:
          (json['started_at_ms'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
      currentExerciseIndex:
          (json['current_exercise_index'] as num?)?.toInt() ?? 0,
      perExerciseSetIndex: parseIntMap('per_exercise_set_index'),
      completedSetsBySlot:
          json['completed_sets_by_slot'] is Map<String, dynamic>
          ? parseIntMap('completed_sets_by_slot')
          : null,
      lastLogIndexBySlot: json['last_log_index_by_slot'] is Map
          ? parseIntMap('last_log_index_by_slot', nonNegativeOnly: true)
          : null,
      perExerciseLoadKg: parseDoubleMap('per_exercise_load_kg'),
      perExerciseReps: parseIntMap('per_exercise_reps'),
      perExerciseRestSeconds: parseIntMap('per_exercise_rest_seconds'),
      completedSetLogs:
          ((json['completed_set_logs'] as List<dynamic>?) ?? const [])
              .map(
                (item) =>
                    CompletedSetLog.fromJson(item as Map<String, dynamic>),
              )
              .toList(),
      skippedExerciseIndices:
          ((json['skipped_exercise_indices'] as List<dynamic>?) ?? const [])
              .map((item) => (item as num).toInt())
              .toList(),
      restEndsAtMs: (json['rest_ends_at_ms'] as num?)?.toInt(),
      setTimer: SetTimer.tryParse(json['set_timer']),
      customCardioSlugs: switch (json['custom_cardio_slugs']) {
        final List<dynamic> values =>
          values.whereType<String>().where((s) => s.isNotEmpty).toSet(),
        _ => const <String>{},
      },
      updatedAtMs:
          (json['updated_at_ms'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
    );
  }
}

class WorkoutRecord {
  const WorkoutRecord({
    required this.id,
    required this.completedAt,
    required this.durationSeconds,
    required this.completedSets,
    required this.completedSetsByExercise,
    this.planTitle,
    this.cardioMinutes = 0,
    this.endedEarly = false,
    this.headline,
    this.factualMessage,
    this.moodTag,
    this.selfNote,
    this.coachComment,
    this.setLogs = const [],
  });

  final String id;
  final DateTime completedAt;
  final int durationSeconds;
  final int completedSets;
  final Map<String, int> completedSetsByExercise;
  final String? planTitle;
  final int cardioMinutes;
  final bool endedEarly;
  final String? headline;
  final String? factualMessage;
  final String? moodTag;
  final String? selfNote;
  final String? coachComment;
  final List<CompletedSetLog> setLogs;

  /// Count local calendar days, including a midnight crossed in under 24h.
  /// Comparing UTC dates made from local components avoids DST hour shifts.
  int daysSinceCompletion(DateTime now) {
    DateTime date(DateTime value) {
      final local = value.toLocal();
      return DateTime.utc(local.year, local.month, local.day);
    }

    return date(now).difference(date(completedAt)).inDays.clamp(0, 365);
  }

  WorkoutRecord copyWith({
    String? planTitle,
    int? cardioMinutes,
    bool? endedEarly,
    String? headline,
    String? factualMessage,
    String? moodTag,
    String? selfNote,
    String? coachComment,
    List<CompletedSetLog>? setLogs,
  }) => WorkoutRecord(
    id: id,
    completedAt: completedAt,
    durationSeconds: durationSeconds,
    completedSets: completedSets,
    completedSetsByExercise: completedSetsByExercise,
    planTitle: planTitle ?? this.planTitle,
    cardioMinutes: cardioMinutes ?? this.cardioMinutes,
    endedEarly: endedEarly ?? this.endedEarly,
    headline: headline ?? this.headline,
    factualMessage: factualMessage ?? this.factualMessage,
    moodTag: moodTag ?? this.moodTag,
    selfNote: selfNote ?? this.selfNote,
    coachComment: coachComment ?? this.coachComment,
    setLogs: setLogs ?? this.setLogs,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'completed_at_ms': completedAt.millisecondsSinceEpoch,
    'duration_seconds': durationSeconds,
    'completed_sets': completedSets,
    'completed_sets_by_exercise': completedSetsByExercise,
    if (planTitle != null) 'plan_title': planTitle,
    if (cardioMinutes > 0) 'cardio_minutes': cardioMinutes,
    if (endedEarly) 'ended_early': endedEarly,
    if (headline != null) 'headline': headline,
    if (factualMessage != null) 'factual_message': factualMessage,
    if (moodTag != null && moodTag!.isNotEmpty) 'mood_tag': moodTag,
    if (selfNote != null && selfNote!.isNotEmpty) 'self_note': selfNote,
    if (coachComment != null && coachComment!.isNotEmpty)
      'coach_comment': coachComment,
    if (setLogs.isNotEmpty)
      'set_logs': setLogs.map((log) => log.toJson()).toList(),
  };

  factory WorkoutRecord.fromJson(Map<String, dynamic> json) => WorkoutRecord(
    id: json['id'] as String,
    completedAt: DateTime.fromMillisecondsSinceEpoch(
      json['completed_at_ms'] as int,
    ),
    durationSeconds: json['duration_seconds'] as int,
    completedSets: json['completed_sets'] as int,
    completedSetsByExercise:
        (json['completed_sets_by_exercise'] as Map<String, dynamic>? ?? {}).map(
          (key, value) => MapEntry(key, value as int),
        ),
    planTitle: json['plan_title'] as String?,
    cardioMinutes: (json['cardio_minutes'] as num?)?.toInt() ?? 0,
    endedEarly: (json['ended_early'] as bool?) ?? false,
    headline: json['headline'] as String?,
    factualMessage: json['factual_message'] as String?,
    moodTag: json['mood_tag'] as String?,
    selfNote: json['self_note'] as String?,
    coachComment: json['coach_comment'] as String?,
    setLogs: ((json['set_logs'] as List<dynamic>?) ?? const [])
        .map((item) => CompletedSetLog.fromJson(item as Map<String, dynamic>))
        .toList(),
  );
}

class WorkoutHistoryStore {
  static const _recordsKey = 'workout_records_v1';

  Future<List<WorkoutRecord>> load({AccountPreferences? accountPrefs}) async {
    final preferences = accountPrefs ?? await AccountPreferences.resolve();
    final records = <WorkoutRecord>[];
    for (final raw in preferences.getStringList(_recordsKey) ?? const []) {
      try {
        records.add(
          WorkoutRecord.fromJson(jsonDecode(raw) as Map<String, dynamic>),
        );
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    records.sort((a, b) => b.completedAt.compareTo(a.completedAt));
    return records;
  }

  Future<void> save(
    WorkoutRecord record, {
    AccountPreferences? accountPrefs,
  }) async {
    if (record.completedSets <= 0 || record.durationSeconds <= 0) return;
    final preferences = accountPrefs ?? await AccountPreferences.resolve();
    if (!preferences.canWrite || !preferences.isStillActive()) return;
    final records = await load(accountPrefs: preferences);
    if (!preferences.isStillActive()) return;
    final updated = [
      record,
      ...records.where((item) => item.id != record.id),
    ].take(100).map((item) => jsonEncode(item.toJson())).toList();
    await preferences.setStringList(_recordsKey, updated);

    // Keep the legacy keys during the data migration so existing installs do
    // not lose their most recent workout.
    await preferences.setInt('last_completed_sets', record.completedSets);
    await preferences.setInt('last_duration_seconds', record.durationSeconds);
    await preferences.setInt(
      'last_completed_at_ms',
      record.completedAt.millisecondsSinceEpoch,
    );
  }

  Future<void> delete(String id, {AccountPreferences? accountPrefs}) async {
    final preferences = accountPrefs ?? await AccountPreferences.resolve();
    if (!preferences.canWrite || !preferences.isStillActive()) return;
    final remaining = (await load(
      accountPrefs: preferences,
    )).where((item) => item.id != id).toList();
    if (!preferences.isStillActive()) return;
    await preferences.setStringList(
      _recordsKey,
      remaining.map((item) => jsonEncode(item.toJson())).toList(),
    );
    if (remaining.isEmpty) {
      await preferences.remove('last_completed_sets');
      await preferences.remove('last_duration_seconds');
      await preferences.remove('last_completed_at_ms');
    } else {
      final latest = remaining.first;
      await preferences.setInt('last_completed_sets', latest.completedSets);
      await preferences.setInt('last_duration_seconds', latest.durationSeconds);
      await preferences.setInt(
        'last_completed_at_ms',
        latest.completedAt.millisecondsSinceEpoch,
      );
    }
  }

  Future<void> migrateLegacyRecord({AccountPreferences? accountPrefs}) async {
    final preferences = accountPrefs ?? await AccountPreferences.resolve();
    if (!preferences.canWrite || !preferences.isStillActive()) return;
    if ((preferences.getStringList(_recordsKey) ?? const []).isNotEmpty) return;
    final sets = preferences.getInt('last_completed_sets');
    final seconds = preferences.getInt('last_duration_seconds');
    final completedAt = preferences.getInt('last_completed_at_ms');
    if (sets == null || seconds == null || completedAt == null) return;
    await save(
      WorkoutRecord(
        id: 'legacy_$completedAt',
        completedAt: DateTime.fromMillisecondsSinceEpoch(completedAt),
        durationSeconds: seconds,
        completedSets: sets,
        completedSetsByExercise: const {},
      ),
      accountPrefs: preferences,
    );
  }
}
