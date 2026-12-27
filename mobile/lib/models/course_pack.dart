import 'exercise_catalog.dart';
import 'exercise_preset.dart';
import 'workout_plan.dart';
import 'workout_record.dart';

class WorkoutCoursePack {
  const WorkoutCoursePack({
    required this.id,
    required this.name,
    required this.exercises,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.lastUsedAtMs,
    this.usageCount = 0,
    this.isBuiltIn = false,
  });

  final String id;
  final String name;
  final List<WorkoutExercise> exercises;
  final int createdAtMs;
  final int updatedAtMs;
  final int? lastUsedAtMs;
  final int usageCount;
  final bool isBuiltIn;

  int get estimatedMinutes => estimatePlanMinutes(exercises);

  int get strengthSets => exercises
      .where((e) => !e.isCardio)
      .fold<int>(0, (sum, e) => sum + e.sets);

  int get cardioSeconds => exercises
      .where((e) => e.isCardio)
      .fold<int>(0, (sum, e) => sum + e.timedSeconds(e.initialReps) * e.sets);
  int get cardioMinutes => (cardioSeconds / 60).round();

  List<String> get primaryMuscles {
    final seen = <String>{};
    final result = <String>[];
    for (final ex in exercises) {
      final muscle = ex.primaryMuscle;
      if (muscle == '有氧' || muscle == '全身') continue;
      if (seen.add(muscle)) {
        result.add(muscle);
        if (result.length >= 3) break;
      }
    }
    return result;
  }

  String get exercisePreview => exercises
      .map((e) => exerciseDisplayName(e.slug, fallbackName: e.name))
      .take(4)
      .join(' · ');

  WorkoutCoursePack copyWith({
    String? id,
    String? name,
    List<WorkoutExercise>? exercises,
    int? createdAtMs,
    int? updatedAtMs,
    int? lastUsedAtMs,
    bool clearLastUsedAtMs = false,
    int? usageCount,
    bool? isBuiltIn,
  }) => WorkoutCoursePack(
    id: id ?? this.id,
    name: name ?? this.name,
    exercises: exercises ?? this.exercises,
    createdAtMs: createdAtMs ?? this.createdAtMs,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    lastUsedAtMs: clearLastUsedAtMs
        ? null
        : (lastUsedAtMs ?? this.lastUsedAtMs),
    usageCount: usageCount ?? this.usageCount,
    isBuiltIn: isBuiltIn ?? this.isBuiltIn,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'exercises': exercises.map((e) => e.toJson()).toList(),
    'created_at_ms': createdAtMs,
    'updated_at_ms': updatedAtMs,
    if (lastUsedAtMs != null) 'last_used_at_ms': lastUsedAtMs,
    'usage_count': usageCount,
    if (isBuiltIn) 'is_built_in': isBuiltIn,
  };

  factory WorkoutCoursePack.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final rawExercises = (json['exercises'] as List<dynamic>?) ?? const [];
    final exercises = <WorkoutExercise>[];
    for (final raw in rawExercises) {
      if (raw is Map<String, dynamic>) {
        exercises.add(WorkoutExercise.fromJson(raw));
      }
    }
    return WorkoutCoursePack(
      id: (json['id'] as String?)?.trim().isNotEmpty == true
          ? (json['id'] as String).trim()
          : 'pack_$now',
      name: (json['name'] as String?)?.trim().isNotEmpty == true
          ? (json['name'] as String).trim()
          : '我的课程包',
      exercises: exercises,
      createdAtMs: (json['created_at_ms'] as num?)?.toInt() ?? now,
      updatedAtMs: (json['updated_at_ms'] as num?)?.toInt() ?? now,
      lastUsedAtMs: (json['last_used_at_ms'] as num?)?.toInt(),
      usageCount: (json['usage_count'] as num?)?.toInt() ?? 0,
      isBuiltIn: (json['is_built_in'] as bool?) ?? false,
    );
  }

  WorkoutPlan toWorkoutPlan({
    Map<String, ExerciseTrainingPreset> presets = const {},
    Map<String, ExerciseCapability> capabilities = const {},
  }) {
    final hydrated = <WorkoutExercise>[];
    for (var i = 0; i < exercises.length; i++) {
      final ex = exercises[i];
      if (ex.isCardio) {
        hydrated.add(ex.copyWith(itemId: 'item_${i + 1}'));
        continue;
      }
      final preset = presets[ex.slug];
      final cap = capabilities[ex.slug];
      WorkoutExercise next;
      if (isBuiltIn) {
        next = applyExercisePresetToExercise(
          ex,
          preset: preset,
          capability: cap,
        );
      } else if (preset != null && preset.updatedAtMs > updatedAtMs) {
        next = applyExercisePresetToExercise(
          ex,
          preset: preset,
          capability: cap,
        );
      } else if (ex.loadKg <= 0 && ex.loadBasis != 'user_input') {
        if (preset?.loadKg != null && preset!.loadKg! > 0) {
          next = ex.copyWith(loadKg: preset.loadKg!, loadBasis: 'user_input');
        } else if (cap != null && cap.lastLoadKg > 0) {
          next = ex.copyWith(
            loadKg: cap.lastLoadKg,
            loadBasis: 'previous_session',
          );
        } else {
          next = ex;
        }
      } else {
        next = ex;
      }
      hydrated.add(next.copyWith(itemId: 'item_${i + 1}'));
    }

    return WorkoutPlan(
      id: 'pack_${id}_${DateTime.now().millisecondsSinceEpoch}',
      title: name,
      sessionType: 'course_pack',
      goalSummary: '按课程包「$name」训练，共 ${hydrated.length} 个动作。',
      coachMessage: isBuiltIn
          ? '已载入常用训练模板，并自动匹配你的常用重量与组数。'
          : '已按课程包「$name」载入动作，可直接开练或微调。',
      estimatedMinutes: estimatePlanMinutes(hydrated),
      source: 'course_pack',
      exercises: hydrated,
    );
  }
}

WorkoutExercise _starterStrength({
  required int index,
  required String slug,
  required String fallbackName,
  required String fallbackCue,
  int restSeconds = 90,
}) {
  final entry = catalogEntryForSlug(slug);
  return WorkoutExercise(
    itemId: 'item_$index',
    slug: slug,
    name: entry?.name ?? fallbackName,
    blockType: 'strength',
    sets: defaultStrengthSets,
    repsMin: defaultStrengthReps,
    repsMax: defaultStrengthReps,
    restSeconds: entry?.restSeconds ?? restSeconds,
    loadKg: 0,
    loadBasis: 'explore',
    cue: entry?.cue ?? fallbackCue,
  );
}

List<WorkoutCoursePack> buildStarterCoursePacks() => [
  WorkoutCoursePack(
    id: 'builtin_full_body',
    name: '全身经典力量',
    createdAtMs: 0,
    updatedAtMs: 0,
    isBuiltIn: true,
    exercises: [
      _starterStrength(
        index: 1,
        slug: 'leg_press',
        fallbackName: '腿举',
        fallbackCue: '腰臀贴紧靠背，膝盖与脚尖方向一致。',
      ),
      _starterStrength(
        index: 2,
        slug: 'machine_chest_press',
        fallbackName: '器械推胸',
        fallbackCue: '肩胛稳定，不耸肩，回程保持控制。',
      ),
      _starterStrength(
        index: 3,
        slug: 'lat_pulldown',
        fallbackName: '高位下拉',
        fallbackCue: '拉向锁骨附近，避免大幅后仰。',
      ),
    ],
  ),
  WorkoutCoursePack(
    id: 'builtin_chest_push',
    name: '上肢推胸日',
    createdAtMs: 0,
    updatedAtMs: 0,
    isBuiltIn: true,
    exercises: [
      _starterStrength(
        index: 1,
        slug: 'machine_chest_press',
        fallbackName: '器械推胸',
        fallbackCue: '肩胛稳定，不耸肩，回程保持控制。',
      ),
      _starterStrength(
        index: 2,
        slug: 'incline_dumbbell_press',
        fallbackName: '上斜哑铃卧推',
        fallbackCue: '凳子不要太陡，优先感受上胸发力。',
      ),
      _starterStrength(
        index: 3,
        slug: 'pec_deck_fly',
        fallbackName: '蝴蝶机夹胸',
        fallbackCue: '用胸去合拢手臂，不要用手腕硬推。',
        restSeconds: 75,
      ),
    ],
  ),
  WorkoutCoursePack(
    id: 'builtin_back_shoulders',
    name: '背肩塑形日',
    createdAtMs: 0,
    updatedAtMs: 0,
    isBuiltIn: true,
    exercises: [
      _starterStrength(
        index: 1,
        slug: 'lat_pulldown',
        fallbackName: '高位下拉',
        fallbackCue: '拉向锁骨附近，避免大幅后仰。',
      ),
      _starterStrength(
        index: 2,
        slug: 'ex_cable_seated_row',
        fallbackName: '坐姿绳索划船',
        fallbackCue: '保持躯干稳定，用手肘带动背部发力。',
      ),
      _starterStrength(
        index: 3,
        slug: 'ex_dumbbell_lateral_raise',
        fallbackName: '哑铃侧平举',
        fallbackCue: '沉肩控制，举至与肩同高即可。',
        restSeconds: 75,
      ),
    ],
  ),
  WorkoutCoursePack(
    id: 'builtin_lower_body',
    name: '下肢力量 + 有氧',
    createdAtMs: 0,
    updatedAtMs: 0,
    isBuiltIn: true,
    exercises: [
      _starterStrength(
        index: 1,
        slug: 'leg_press',
        fallbackName: '腿举',
        fallbackCue: '腰臀贴紧靠背，膝盖与脚尖方向一致。',
      ),
      _starterStrength(
        index: 2,
        slug: 'machine_leg_curl',
        fallbackName: '坐姿腿弯举',
        fallbackCue: '控制回程，不要让配重快速弹回。',
        restSeconds: 75,
      ),
      const WorkoutExercise(
        itemId: 'item_3',
        slug: 'incline_treadmill_walk',
        name: '跑步机快走',
        blockType: 'cardio',
        sets: 1,
        repsMin: 15,
        repsMax: 15,
        targetDurationSeconds: 900,
        restSeconds: 0,
        loadKg: 0,
        loadBasis: 'explore',
        cue: '保持能够说完整句子的坡度快走强度。',
      ),
    ],
  ),
];

String suggestCoursePackName({
  String? planTitle,
  required List<WorkoutExercise> exercises,
}) {
  final trimmed = planTitle?.trim() ?? '';
  const genericTitles = {'今日训练', '训练记录', '缩短版训练', ''};
  if (trimmed.isNotEmpty && !genericTitles.contains(trimmed)) {
    return trimmed;
  }

  final muscles = <String>{};
  for (final ex in exercises) {
    final muscle = ex.primaryMuscle;
    if (muscle != '有氧' && muscle != '全身') {
      muscles.add(muscle);
    }
  }
  final ordered = muscles.toList();
  if (ordered.length == 1) {
    return switch (ordered.first) {
      '腿部' => '下肢力量',
      '胸部' => '胸部强化',
      '背部' => '背部强化',
      '肩部' => '肩部塑形',
      '核心' => '核心训练',
      _ => '${ordered.first}训练',
    };
  }
  if (ordered.length == 2) {
    final a = ordered[0].replaceAll('部', '');
    final b = ordered[1].replaceAll('部', '');
    return '$a$b训练';
  }
  if (ordered.length >= 3) {
    return '全身力量训练';
  }
  return '我的力量训练';
}

List<WorkoutExercise> deriveExercisesForCoursePack({
  List<WorkoutExercise> performedExercises = const [],
  List<CompletedSetLog> setLogs = const [],
  Map<String, int> completedSetsByExercise = const {},
  Map<String, ExerciseTrainingPreset> presets = const {},
  Map<String, ExerciseCapability> capabilities = const {},
}) {
  if (performedExercises.isNotEmpty) {
    return [
      for (var i = 0; i < performedExercises.length; i++)
        performedExercises[i].copyWith(itemId: 'item_${i + 1}'),
    ];
  }

  if (setLogs.isNotEmpty) {
    final grouped = <String, List<CompletedSetLog>>{};
    for (final log in setLogs) {
      final slug = log.exerciseSlug.trim();
      if (slug.isEmpty) continue;
      grouped.putIfAbsent(slug, () => []).add(log);
    }
    final result = <WorkoutExercise>[];
    for (final entry in grouped.entries) {
      final slug = entry.key;
      final logs = entry.value;
      final catalog = catalogEntryForSlug(slug);
      final cardio = isCardioExercise(slug);
      final preset = presets[slug];
      final cap = capabilities[slug];
      final name = logs.last.exerciseName.trim().isNotEmpty
          ? logs.last.exerciseName.trim()
          : (catalog?.name ?? exerciseNameForSlug(slug));
      final weighted = logs.where((l) => l.loadKg > 0);
      final loadKg = cardio
          ? 0.0
          : (weighted.isNotEmpty
                ? weighted.last.loadKg
                : (preset?.loadKg ??
                      (cap != null && cap.lastLoadKg > 0
                          ? cap.lastLoadKg
                          : 0.0)));
      final duration =
          logs.last.durationSeconds ??
          (cardio
              ? (logs.last.reps > 0 ? logs.last.reps.clamp(1, 180) * 60 : 900)
              : null);
      final minutes = duration == null
          ? null
          : (duration / 60).round().clamp(1, 180);
      final sets = cardio
          ? logs.length.clamp(1, 8)
          : (preset?.sets ??
                (logs.length >= 2
                    ? logs.length.clamp(1, 8)
                    : defaultStrengthSets));
      result.add(
        WorkoutExercise(
          itemId: 'item_${result.length + 1}',
          slug: slug,
          name: name,
          blockType: cardio ? 'cardio' : 'strength',
          sets: sets,
          repsMin: minutes ?? defaultStrengthReps,
          repsMax: minutes ?? defaultStrengthReps,
          targetDurationSeconds: duration,
          restSeconds: cardio ? 0 : (catalog?.restSeconds ?? 90),
          loadKg: loadKg,
          loadBasis: loadKg > 0 ? 'user_input' : 'explore',
          cue: catalog?.cue ?? '动作稳定、全程可控。',
        ),
      );
    }
    if (result.isNotEmpty) return result;
  }

  if (completedSetsByExercise.isNotEmpty) {
    final result = <WorkoutExercise>[];
    for (final entry in completedSetsByExercise.entries) {
      if (entry.value <= 0) continue;
      final slug = entry.key.trim();
      if (slug.isEmpty) continue;
      final catalog = catalogEntryForSlug(slug);
      final cardio = isCardioExercise(slug);
      final preset = presets[slug];
      final cap = capabilities[slug];
      final loadKg = cardio
          ? 0.0
          : (preset?.loadKg ??
                (cap != null && cap.lastLoadKg > 0 ? cap.lastLoadKg : 0.0));
      final sets = cardio ? 1 : (preset?.sets ?? entry.value.clamp(1, 8));
      result.add(
        WorkoutExercise(
          itemId: 'item_${result.length + 1}',
          slug: slug,
          name: catalog?.name ?? exerciseNameForSlug(slug),
          blockType: cardio ? 'cardio' : 'strength',
          sets: sets,
          repsMin: cardio ? 15 : defaultStrengthReps,
          repsMax: cardio ? 15 : defaultStrengthReps,
          targetDurationSeconds: cardio ? 900 : null,
          restSeconds: cardio ? 0 : (catalog?.restSeconds ?? 90),
          loadKg: loadKg,
          loadBasis: loadKg > 0 ? 'user_input' : 'explore',
          cue: catalog?.cue ?? '动作稳定、全程可控。',
        ),
      );
    }
    return result;
  }

  return const [];
}
