import '../models/coach_memory.dart';
import '../models/exercise_catalog.dart';
import '../models/exercise_preset.dart';
import '../models/user_profile.dart';
import '../models/workout_plan.dart';
import '../models/workout_record.dart';
import 'checkin_parser.dart';
import 'deep_core.dart';

export 'checkin_parser.dart' show isAvoidCardioPreference;

class WorkoutPlanningContext {
  const WorkoutPlanningContext({
    required this.profile,
    required this.parsedCheckIn,
    this.daysSinceLastWorkout,
    required this.memories,
    required this.capabilities,
    required this.muscleStates,
    this.exercisePresets = const {},
    this.frequentSlugs = const {},
    this.dislikedSlugs = const {},
    this.fallbackNotice,
  });

  final UserProfile profile;
  final ParsedCheckIn parsedCheckIn;
  final int? daysSinceLastWorkout;
  final List<CoachMemory> memories;
  final Map<String, ExerciseCapability> capabilities;
  final List<MuscleState> muscleStates;
  final Map<String, ExerciseTrainingPreset> exercisePresets;
  final Set<String> frequentSlugs;
  final Set<String> dislikedSlugs;
  final String? fallbackNotice;
}

class WorkoutAdjustmentRequest {
  const WorkoutAdjustmentRequest({
    required this.type,
    this.remainingMinutes,
    this.targetItemId,
    this.avoidArea,
    this.rawText,
    this.homeOnly = false,
    this.avoidRunning = false,
    this.avoidCardio = false,
  });

  final String type;
  final int? remainingMinutes;
  final String? targetItemId;
  final String? avoidArea;
  final String? rawText;
  final bool homeOnly;
  final bool avoidRunning;
  final bool avoidCardio;
}

final _avoidRunningPreferencePattern = RegExp(
  r'(?:不太?喜欢|讨厌|不想(?:做|练|要)?|不要|(?<![特区个分告])别(?:(?:让我|叫我|给我|帮我)?(?:排|安排|加|做|练)?)?|跳过|避开|不(?:做|练|爱)?)\s*跑步|avoid[_\s-]*running|no[_\s-]*running|dislike[_\s-]*running',
  caseSensitive: false,
);

bool isAvoidRunningPreference(String rawText) {
  final text = rawText.trim();
  if (text.isEmpty) return false;
  return _avoidRunningPreferencePattern.hasMatch(text);
}

bool hasAvoidRunningInPreferences(Iterable<String> preferences) =>
    preferences.any(isAvoidRunningPreference);

bool hasAvoidCardioInPreferences(Iterable<String> preferences) =>
    preferences.any(isAvoidCardioPreference);

bool hasAvoidCardioInConstraints(Iterable<String> constraints) =>
    constraints.any(isAvoidCardioPreference);

const cardioExcludedByConstraintMessage = '已按训练限制排除有氧。可在「我的」中查看档案和教练记忆。';

bool isCardioCatalogEntry(ExerciseCatalogEntry entry) =>
    entry.category == ExerciseCategory.cardio ||
    entry.muscle == '有氧' ||
    isCardioExercise(entry.slug);

bool isCardioEntryBlockedByConstraints(
  ExerciseCatalogEntry entry,
  UserProfile profile,
  Iterable<CoachMemory> memories,
) =>
    isCardioCatalogEntry(entry) &&
    hasAvoidCardioInConstraints(collectProfileConstraints(profile, memories));

/// Collects active training constraints from profile.limitation and confirmed
/// constraint memories.
Set<String> collectProfileConstraints(
  UserProfile profile,
  Iterable<CoachMemory> memories,
) {
  final limitation = profile.limitation.trim();
  return <String>{
    if (limitation.isNotEmpty && limitation != '暂无') limitation,
    for (final memory in memories)
      if (memory.status == 'confirmed' &&
          memory.type == MemoryType.constraint &&
          memory.content.trim().isNotEmpty)
        memory.content.trim(),
  };
}

/// Collects safe preference tokens from profile notes and confirmed preference
/// memories without exposing raw profile notes to remote AI payloads.
List<String> collectProfilePreferences(
  UserProfile profile,
  Iterable<CoachMemory> memories,
) {
  final note = profile.spokenIntroduction?.trim() ?? '';
  final prefs = <String>{};
  if (note.contains('器械') || note.toLowerCase().contains('machine')) {
    prefs.add('machine_training');
  }
  if (isAvoidCardioPreference(note)) {
    prefs.add('avoid_cardio');
  } else if (note.contains('有氧')) {
    prefs.add('cardio_after_strength');
  }
  if (isAvoidRunningPreference(note)) {
    prefs.add('avoid_running');
  }
  for (final memory in memories) {
    if (memory.status != 'confirmed' || memory.type != MemoryType.preference) {
      continue;
    }
    final content = memory.content.trim();
    if (content.isEmpty) continue;
    prefs.add(content);
    if (isAvoidCardioPreference(content)) {
      prefs.add('avoid_cardio');
    }
    if (isAvoidRunningPreference(content)) {
      prefs.add('avoid_running');
    }
  }
  if (prefs.contains('avoid_cardio')) {
    prefs.remove('cardio_after_strength');
  }
  return prefs.toList();
}

bool hasAvoidRunningPreference(
  UserProfile profile,
  Iterable<CoachMemory> memories,
) {
  final note = profile.spokenIntroduction?.trim() ?? '';
  if (isAvoidRunningPreference(note)) return true;
  return memories.any(
    (m) =>
        m.status == 'confirmed' &&
        m.type == MemoryType.preference &&
        isAvoidRunningPreference(m.content),
  );
}

bool hasAvoidCardioPreference(
  UserProfile profile,
  Iterable<CoachMemory> memories,
) {
  final note = profile.spokenIntroduction?.trim() ?? '';
  if (isAvoidCardioPreference(note)) return true;
  return memories.any(
    (m) =>
        m.status == 'confirmed' &&
        (m.type == MemoryType.preference || m.type == MemoryType.constraint) &&
        isAvoidCardioPreference(m.content),
  );
}

bool isRunningText(String rawText) {
  final text = rawText.trim();
  if (text.isEmpty) return false;
  if (containsRunningWord(text)) return true;
  if (text.contains('慢跑')) return true;
  return text.contains('跑步') && !text.contains('快走');
}

bool isRunningCatalogEntry(ExerciseCatalogEntry entry) =>
    isRunningText(entry.slug) ||
    isRunningText(entry.name) ||
    isRunningText(exerciseDisplayNameForEntry(entry));

bool isRunningExercise(WorkoutExercise exercise) {
  if (isRunningText(exercise.slug) || isRunningText(exercise.name)) {
    return true;
  }
  final entry = catalogEntryForSlug(exercise.slug);
  return entry != null && isRunningCatalogEntry(entry);
}

/// Extracts an explicit target duration (in minutes) from a shorten adjustment
/// phrase while ignoring rest intervals, sleep/background durations, and
/// already-elapsed workout time.
int? extractShortenRequestMinutes(String rawText) =>
    CheckInParser.parseRemainingMinutes(rawText);

/// Resolves the unified maximum remaining-minutes budget for an adjustment
/// request across explicit budgets, absolute free-text budgets, relative
/// reductions from current uncompleted work, and no-number time-shortage cues.
int? resolveAdjustmentMaxMinutes({
  required String type,
  int? remainingMinutes,
  String? rawText,
  List<WorkoutExercise>? currentExercises,
  Set<int> completedExerciseIndices = const {},
  int? currentSessionMaxMinutes,
}) {
  if (remainingMinutes != null && remainingMinutes > 0) {
    return remainingMinutes.clamp(5, 180);
  }
  final inheritedMax = normalizeSessionMaxMinutes(currentSessionMaxMinutes);
  final raw = rawText?.trim() ?? '';
  if (raw.isNotEmpty) {
    final explicitRemaining = extractShortenRequestMinutes(raw);
    if (explicitRemaining != null) {
      return explicitRemaining;
    }
    final relativeDelta = CheckInParser.parseRelativeShortenMinutes(raw);
    if (relativeDelta != null && currentExercises != null) {
      final uncompleted = <WorkoutExercise>[
        for (var i = 0; i < currentExercises.length; i++)
          if (!completedExerciseIndices.contains(i)) currentExercises[i],
      ];
      final baseMinutes = estimatePlanMinutes(uncompleted);
      var target = (baseMinutes - relativeDelta).clamp(5, 180);
      if (inheritedMax != null && target > inheritedMax) {
        target = inheritedMax;
      }
      return target;
    }
    if (CheckInParser.hasTimeShortageCue(raw)) {
      return (inheritedMax != null && inheritedMax < 20 ? inheritedMax : 20)
          .clamp(5, 180);
    }
  }
  if (type == 'shorten') {
    return (inheritedMax != null && inheritedMax < 20 ? inheritedMax : 20)
        .clamp(5, 180);
  }
  return null;
}

abstract interface class WorkoutPlanner {
  Future<PlanGenerationResult> generate(WorkoutPlanningContext context);

  Future<WorkoutPlan> adjust(
    WorkoutPlan current,
    WorkoutAdjustmentRequest adjustment, {
    Set<int> completedExerciseIndices = const {},
    Set<String> constraints = const {},
    Map<String, ExerciseCapability> capabilities = const {},
    Map<String, ExerciseTrainingPreset> exercisePresets = const {},
    Set<String> frequentSlugs = const {},
    Set<String> dislikedSlugs = const {},
  });
}

class LocalWorkoutPlanner implements WorkoutPlanner {
  const LocalWorkoutPlanner();

  @override
  Future<PlanGenerationResult> generate(WorkoutPlanningContext context) async =>
      _build(context, context.parsedCheckIn);

  /// The time ruler can use an already loaded account snapshot synchronously.
  /// No reads, writes or network requests during a gesture.
  PlanGenerationResult preview(
    WorkoutPlanningContext context,
    ParsedCheckIn checkin, {
    WorkoutPlan? saved,
  }) => _build(context, checkin, interactive: true, saved: saved);

  PlanGenerationResult _build(
    WorkoutPlanningContext context,
    ParsedCheckIn checkin, {
    bool interactive = false,
    WorkoutPlan? saved,
  }) {
    if (checkin.isHighRisk) {
      return StopGuidanceResult(
        reasonCode: checkin.highRiskReason!,
        message: checkin.highRiskMessage ?? '今天建议先停止训练并咨询专业人士。',
      );
    }

    final minutes = checkin.availableMinutes;
    final detrained = (context.daysSinceLastWorkout ?? 0) >= 7;
    final lowEnergy = checkin.energyLevel <= 2;

    final profileConstraints = collectProfileConstraints(
      context.profile,
      context.memories,
    );
    // Keep today's temporary limitations when a saved session has to be
    // rebuilt (e.g. switching equipment or changing the energy setting).
    final sessionAreas = {
      ...checkin.painAreas,
      ...?saved?.sessionBlockedRiskTags,
    };
    final constraints = <String>{...profileConstraints, ...sessionAreas};
    final blockedTags = normalizeAreaToRiskTags(constraints);

    final preferences = collectProfilePreferences(
      context.profile,
      context.memories,
    );
    final preferMachine = preferences.any(
      (p) => p.contains('器械') || p.contains('machine'),
    );
    final sessionAvoidRunning =
        (saved?.sessionAvoidRunning ?? false) ||
        isAvoidRunningPreference(checkin.rawText);
    final avoidRunning =
        hasAvoidRunningInPreferences(preferences) || sessionAvoidRunning;
    final sessionAvoidCardio =
        checkin.avoidedFocus.contains('cardio') ||
        isAvoidCardioPreference(checkin.rawText);
    // Confirmed constraints and profile.limitation cannot be relaxed by
    // same-day positive cardio requests; only preferences can be overridden.
    final constraintAvoidsCardio = hasAvoidCardioInConstraints(
      profileConstraints,
    );
    final preferenceAvoidsCardio = hasAvoidCardioInPreferences(preferences);
    final explicitCardio =
        !sessionAvoidCardio &&
        !constraintAvoidsCardio &&
        checkin.wantedFocus.contains('cardio');
    final avoidCardio =
        sessionAvoidCardio ||
        constraintAvoidsCardio ||
        (preferenceAvoidsCardio && !explicitCardio);
    final pullDay =
        checkin.wantedFocus.contains('back') &&
        checkin.wantedFocus.every(
          const {'back', 'arms', 'biceps', 'cardio'}.contains,
        ) &&
        !checkin.avoidedFocus.contains('back') &&
        !isHomeTrainingEnvironment(context.profile.defaultEnvironment);
    final sessionAvoidedFocus = normalizeSessionAvoidedFocus([
      ...checkin.avoidedFocus,
      if (sessionAvoidCardio) 'cardio',
    ]);
    final sessionBlockedRiskTags = normalizeSessionBlockedRiskTags(
      sessionAreas,
    );
    final sessionMaxMinutes = normalizeSessionMaxMinutes(minutes);

    final avoidedMuscles = normalizeMusclesForAreas([
      ...sessionAvoidedFocus,
      if (avoidCardio) 'cardio',
    ]);
    final style = trainingStyleFor(checkin);
    if (style != null) {
      final gentle = lowEnergy || detrained;
      final plan = localDeepCorePlan(
        style: style,
        candidates: deepCoreCandidates(
          blockedTags: blockedTags,
          avoidedMuscles: avoidedMuscles,
          excluded: context.dislikedSlugs,
          gentle: gentle,
        ),
        minutes: minutes,
        gentle: gentle,
        notice: context.fallbackNotice,
      );
      return WorkoutPlanResult(
        plan.copyWith(
          sessionAvoidedFocus: sessionAvoidedFocus,
          sessionBlockedRiskTags: sessionBlockedRiskTags,
          sessionAvoidRunning: sessionAvoidRunning,
        ),
      );
    }
    final effectiveWantedFocus = avoidCardio
        ? [
            for (final item in checkin.wantedFocus)
              if (item != 'cardio') item,
          ]
        : checkin.wantedFocus;
    final wantedMuscles = normalizeMusclesForAreas(effectiveWantedFocus);

    // Order target muscle groups by wanted focus first, then muscle state priority.
    final priorityMap = <String, double>{
      for (final state in context.muscleStates)
        state.muscleGroup: state.priorityScore,
    };
    final candidateMuscles = <String>[
      '腿部',
      '胸部',
      '背部',
      '肩部',
      '核心',
      '二头',
      '三头',
    ].where((m) => !avoidedMuscles.contains(m)).toList();
    candidateMuscles.sort((a, b) {
      final aWanted = wantedMuscles.contains(a) ? 1000.0 : 0.0;
      final bWanted = wantedMuscles.contains(b) ? 1000.0 : 0.0;
      final aScore = aWanted + (priorityMap[a] ?? 50.0);
      final bScore = bWanted + (priorityMap[b] ?? 50.0);
      return bScore.compareTo(aScore);
    });

    // Keep a specific check-in focused when the cloud cannot plan it.
    // Rotate through the requested muscles, always picking a new safe movement.
    final focus = checkin.wantedFocus.contains('full_body')
        ? const <String>[]
        : candidateMuscles.where(wantedMuscles.contains).toList();
    final wantsCardio =
        !avoidCardio && (explicitCardio || focus.isEmpty && minutes >= 50);

    // Consolidate onto fewer distinct stations/machines with 4 sets per strength exercise.
    final strengthTargetCount = pullDay
        ? (minutes <= 25
                  ? 3
                  : minutes < 50
                  ? 4
                  : minutes < 70
                  ? 5
                  : 6) -
              (lowEnergy || detrained ? 1 : 0)
        : minutes <= 25
        ? 2
        : minutes <= 45
        ? 3
        : 4;

    final homeOnly = isHomeTrainingEnvironment(
      context.profile.defaultEnvironment,
    );
    final chosen = <WorkoutExercise>[];
    final usedSlugs = <String>{...context.dislikedSlugs};

    final targets = pullDay
        ? [
            for (var i = 0; i < strengthTargetCount; i++)
              if (i == strengthTargetCount - 1 && focus.contains('二头'))
                '二头'
              else
                '背部',
          ]
        : focus.isNotEmpty
        ? [
            for (var i = 0; i < strengthTargetCount; i++)
              focus[i % focus.length],
          ]
        : candidateMuscles;
    // Spread the budget across stations before trimming for actual rest
    // times. Keep explicit presets and reduce volume for a gentle return.
    final targetSets =
        ((minutes * .305).round() +
                (minutes > 30 ? 1 : 0) +
                (lowEnergy || detrained
                    ? -3
                    : checkin.energyLevel >= 4
                    ? 2
                    : 0))
            .clamp(strengthTargetCount, 4 * strengthTargetCount);
    for (final muscle in targets) {
      if (chosen.length >= strengthTargetCount) break;
      final pick = _pickSafeExercise(
        muscle: muscle,
        blockedTags: blockedTags,
        preferMachine: preferMachine,
        avoidRunning: avoidRunning,
        excludeSlugs: usedSlugs,
        frequentSlugs: context.frequentSlugs,
        homeOnly: homeOnly,
        preferred: !pullDay
            ? const []
            : muscle == '二头'
            ? const [
                'ex_cable_hammer_curl_with_rope',
                'ex_dumbbell_hammer_curl',
              ]
            : const [
                'lat_pulldown',
                'ex_lever_seated_row',
                'ex_assisted_pull_up',
                'ex_cable_straight_arm_pulldown',
                'ex_cable_seated_row',
              ],
      );
      if (pick == null) continue;
      usedSlugs.add(pick.slug);
      final preset = context.exercisePresets[pick.slug];
      final distributed =
          targetSets ~/ strengthTargetCount +
          (chosen.length < targetSets % strengthTargetCount ? 1 : 0);
      final baseSets =
          (preset?.sets ??
                  (interactive || pullDay ? distributed : defaultStrengthSets))
              .clamp(1, 8);
      final cap = context.capabilities[pick.slug];
      final loadInfo = preset?.loadKg != null
          ? (
              preset!.loadKg! > 0 ? preset.loadKg! : 0.0,
              preset.loadKg! > 0 ? 'user_input' : 'explore',
            )
          : _recommendLoad(cap);
      chosen.add(
        WorkoutExercise(
          itemId: 'item_${chosen.length + 1}',
          slug: pick.slug,
          name: pick.name,
          blockType: 'strength',
          sets: baseSets,
          repsMin: pullDay
              ? switch (pick.slug) {
                  'ex_assisted_pull_up' => 8,
                  'ex_cable_hammer_curl_with_rope' => 12,
                  _ => 10,
                }
              : defaultStrengthReps,
          repsMax: pullDay
              ? switch (pick.slug) {
                  'ex_assisted_pull_up' => 10,
                  'ex_cable_hammer_curl_with_rope' => 15,
                  _ => 12,
                }
              : defaultStrengthReps,
          restSeconds:
              preset?.restSeconds?.clamp(0, 600) ??
              (minutes <= 30 ? 60 : pick.restSeconds),
          loadKg: loadInfo.$1,
          loadBasis: loadInfo.$2,
          targetRir: detrained || interactive && lowEnergy ? 3 : 2,
          cue: pick.cue,
        ),
      );
    }

    if (chosen.isEmpty && focus.isEmpty && !pullDay) {
      for (final muscle in candidateMuscles) {
        final fallback = _pickSafeExercise(
          muscle: muscle,
          blockedTags: blockedTags,
          preferMachine: true,
          avoidRunning: true,
          excludeSlugs: usedSlugs,
          frequentSlugs: context.frequentSlugs,
          homeOnly: homeOnly,
        );
        if (fallback != null) {
          usedSlugs.add(fallback.slug);
          final preset = context.exercisePresets[fallback.slug];
          final cap = context.capabilities[fallback.slug];
          final loadInfo = preset?.loadKg != null
              ? (
                  preset!.loadKg! > 0 ? preset.loadKg! : 0.0,
                  preset.loadKg! > 0 ? 'user_input' : 'explore',
                )
              : _recommendLoad(cap);
          chosen.add(
            WorkoutExercise(
              itemId: 'item_1',
              slug: fallback.slug,
              name: fallback.name,
              blockType: 'strength',
              sets: (preset?.sets ?? defaultStrengthSets).clamp(1, 8),
              repsMin: defaultStrengthReps,
              repsMax: defaultStrengthReps,
              restSeconds: preset?.restSeconds?.clamp(0, 600) ?? 75,
              loadKg: loadInfo.$1,
              loadBasis: loadInfo.$2,
              targetRir: 3,
              cue: fallback.cue,
            ),
          );
          break;
        }
      }
    }

    if (wantsCardio && minutes >= 35) {
      final cardioMin = minutes >= 70 ? 15 : 10;
      String? cardioSlug;
      String cardioName = '跑步机快走';
      String cardioCue = '保持能够说完整句子的坡度快走强度。';
      if (!homeOnly &&
          !containsExerciseSlug(
            context.dislikedSlugs,
            'incline_treadmill_walk',
          ) &&
          blockedTags
              .intersection(riskTagsForSlug('incline_treadmill_walk'))
              .isEmpty) {
        cardioSlug = 'incline_treadmill_walk';
      } else {
        final altCardio = exerciseCatalog.where(
          (entry) =>
              entry.category == ExerciseCategory.cardio &&
              !containsExerciseSlug(context.dislikedSlugs, entry.slug) &&
              (!homeOnly || isHomeBodyweightExerciseSlug(entry.slug)) &&
              !(avoidRunning && isRunningCatalogEntry(entry)) &&
              blockedTags.intersection(riskTagsForEntry(entry)).isEmpty,
        );
        if (altCardio.isNotEmpty) {
          final preferred = altCardio.firstWhere(
            (e) => context.frequentSlugs.contains(e.slug),
            orElse: () => altCardio.first,
          );
          cardioSlug = preferred.slug;
          cardioName = exerciseDisplayNameForEntry(preferred);
          cardioCue = preferred.cue;
        }
      }
      if (cardioSlug != null) {
        chosen.add(
          WorkoutExercise(
            itemId: 'item_${chosen.length + 1}',
            slug: cardioSlug,
            name: cardioName,
            blockType: 'cardio',
            sets: 1,
            repsMin: cardioMin,
            repsMax: cardioMin,
            targetDurationSeconds: cardioMin * 60,
            restSeconds: 0,
            loadKg: 0,
            loadBasis: 'explore',
            targetRir: 3,
            cue: cardioCue,
          ),
        );
      }
    }

    // Trim sets if estimated minutes exceeds available time.
    // Trim exercises without user-remembered sets first.
    var estimated = estimatePlanMinutes(chosen);
    while (estimated > minutes &&
        chosen.any((e) => !e.isCardio && e.sets > 2)) {
      final hasNonPresetTrimmable = chosen.any(
        (e) =>
            !e.isCardio &&
            e.sets > 2 &&
            context.exercisePresets[e.slug]?.sets == null,
      );
      var trimmed = false;
      for (var i = chosen.length - 1; i >= 0 && estimated > minutes; i--) {
        final ex = chosen[i];
        if (ex.isCardio || ex.sets <= 2) continue;
        if (hasNonPresetTrimmable &&
            context.exercisePresets[ex.slug]?.sets != null) {
          continue;
        }
        chosen[i] = ex.copyWith(sets: ex.sets - 1);
        estimated = estimatePlanMinutes(chosen);
        trimmed = true;
      }
      if (!trimmed) break;
    }

    // Continue reducing executable volume if the initial 2-set trim still
    // exceeds available time, keeping remembered rest and load intact.
    if (estimated > minutes && chosen.isNotEmpty) {
      // Drop auto-added cardio first when the user did not explicitly request it.
      if (!explicitCardio && chosen.any((e) => !e.isCardio)) {
        for (var i = chosen.length - 1; i >= 0 && estimated > minutes; i--) {
          if (chosen[i].isCardio && chosen.length > 1) {
            chosen.removeAt(i);
            estimated = estimatePlanMinutes(chosen);
          }
        }
      }

      // Drop lower-priority strength exercises from the back while keeping at
      // least one strength exercise and preserving explicit cardio.
      while (estimated > minutes &&
          chosen.where((e) => !e.isCardio).length > 1) {
        final removeIdx = chosen.lastIndexWhere((e) => !e.isCardio);
        if (removeIdx < 0) break;
        chosen.removeAt(removeIdx);
        estimated = estimatePlanMinutes(chosen);
      }

      // Trim remaining strength exercises down to 1 set, still trimming
      // exercises without user-remembered sets first.
      while (estimated > minutes &&
          chosen.any((e) => !e.isCardio && e.sets > 1)) {
        final hasNonPresetTrimmable = chosen.any(
          (e) =>
              !e.isCardio &&
              e.sets > 1 &&
              context.exercisePresets[e.slug]?.sets == null,
        );
        var trimmed = false;
        for (var i = chosen.length - 1; i >= 0 && estimated > minutes; i--) {
          final ex = chosen[i];
          if (ex.isCardio || ex.sets <= 1) continue;
          if (hasNonPresetTrimmable &&
              context.exercisePresets[ex.slug]?.sets != null) {
            continue;
          }
          chosen[i] = ex.copyWith(sets: ex.sets - 1);
          estimated = estimatePlanMinutes(chosen);
          trimmed = true;
        }
        if (!trimmed) break;
      }

      // Shorten remaining cardio duration down to 5 minutes if still over.
      for (var i = chosen.length - 1; i >= 0 && estimated > minutes; i--) {
        final ex = chosen[i];
        if (!ex.isCardio || ex.cardioMinutes <= 5) continue;
        final nextMinutes = (ex.cardioMinutes - (estimated - minutes)).clamp(
          5,
          ex.cardioMinutes,
        );
        if (nextMinutes < ex.cardioMinutes) {
          chosen[i] = ex.copyWith(
            repsMin: nextMinutes,
            repsMax: nextMinutes,
            targetDurationSeconds: nextMinutes * 60,
          );
          estimated = estimatePlanMinutes(chosen);
        }
      }

      // Last resort: drop remaining cardio if still over budget and >1 item.
      for (
        var i = chosen.length - 1;
        i >= 0 && estimated > minutes && chosen.length > 1;
        i--
      ) {
        if (chosen[i].isCardio) {
          chosen.removeAt(i);
          estimated = estimatePlanMinutes(chosen);
        }
      }
    }

    for (var i = 0; i < chosen.length; i++) {
      chosen[i] = chosen[i].copyWith(itemId: 'item_${i + 1}');
    }

    final hasCardio = chosen.any((e) => e.isCardio);
    final hasStrength = chosen.any((e) => !e.isCardio);
    final trained = chosen
        .where((e) => !e.isCardio)
        .map((e) => e.primaryMuscle)
        .toSet();
    final title =
        focus.isNotEmpty &&
            trained.isNotEmpty &&
            trained.length <= 2 &&
            !hasCardio
        ? (trained.length == 1 ? '${trained.single}专项' : trained.join('与'))
        : detrained
        ? '恢复型全身训练'
        : minutes <= 30
        ? '高效短时训练'
        : hasCardio
        ? (hasStrength ? '力量 + 有氧训练' : '有氧训练')
        : '今日全身训练';
    final goalSummary = detrained
        ? '距上次训练已有一段时间，优先用保守重量找回动作节奏，不做补偿性加量。'
        : '结合你今天约 $minutes 分钟的时间与身体状态编排，优先照顾恢复更充分的肌群。';
    final coachMessage = chosen.isEmpty
        ? '当前安全条件与偏好下暂无合适动作，可返回调整训练偏好或时长，或从动作库手动添加。'
        : detrained || lowEnergy
        ? '今天每组保留约 3 次余力，动作稳定优先，不追极限。'
        : '动作控制放在第一位；感觉轻松时可以在下次小幅加重。';

    return WorkoutPlanResult(
      WorkoutPlan(
        id: 'local_${DateTime.now().millisecondsSinceEpoch}',
        title: title,
        sessionType: detrained ? 'recovery_full_body' : 'full_body',
        goalSummary: goalSummary,
        coachMessage: coachMessage,
        estimatedMinutes: chosen.isEmpty ? 0 : estimated,
        intensityGuidance: coachMessage,
        source: 'local_fallback',
        fallbackNotice: context.fallbackNotice,
        exercises: chosen,
        sessionAvoidedFocus: sessionAvoidedFocus,
        sessionBlockedRiskTags: sessionBlockedRiskTags,
        sessionMaxMinutes: sessionMaxMinutes,
        sessionAvoidRunning: sessionAvoidRunning,
      ),
    );
  }

  @override
  Future<WorkoutPlan> adjust(
    WorkoutPlan current,
    WorkoutAdjustmentRequest adjustment, {
    Set<int> completedExerciseIndices = const {},
    Set<String> constraints = const {},
    Map<String, ExerciseCapability> capabilities = const {},
    Map<String, ExerciseTrainingPreset> exercisePresets = const {},
    Set<String> frequentSlugs = const {},
    Set<String> dislikedSlugs = const {},
  }) async {
    var effectiveType = adjustment.type;
    var avoidArea = adjustment.avoidArea;
    final raw = adjustment.rawText?.trim() ?? '';

    final parsedRaw = raw.isNotEmpty ? CheckInParser.parse(raw) : null;
    final explicitShortenMinutes = resolveAdjustmentMaxMinutes(
      type: adjustment.type,
      remainingMinutes: adjustment.remainingMinutes,
      rawText: raw,
      currentExercises: current.exercises,
      completedExerciseIndices: completedExerciseIndices,
      currentSessionMaxMinutes: current.sessionMaxMinutes,
    );
    final mergedSessionAvoidRunning =
        current.sessionAvoidRunning || isAvoidRunningPreference(raw);
    final avoidRunning = adjustment.avoidRunning || mergedSessionAvoidRunning;
    if (effectiveType == 'free_text' && raw.isNotEmpty) {
      if (explicitShortenMinutes != null) {
        effectiveType = 'shorten';
      } else if (raw.contains('太重') ||
          raw.contains('累') ||
          raw.contains('轻松')) {
        effectiveType = 'reduce_intensity';
      } else if (raw.contains('被占') ||
          raw.contains('换') ||
          raw.contains('替换')) {
        effectiveType = 'replace_exercise';
      } else if (raw.contains('不舒服') ||
          raw.contains('痛') ||
          raw.contains('别练') ||
          raw.contains('不练') ||
          raw.contains('不想练') ||
          raw.contains('避开')) {
        effectiveType = 'avoid_area';
        for (final area in const ['腰', '肩', '膝', '胸', '背', '腿', '腕']) {
          if (raw.contains(area)) {
            avoidArea = area;
            break;
          }
        }
      }
    }

    final thisAvoidedAreas = <String>[
      if (avoidArea != null && avoidArea.trim().isNotEmpty) avoidArea.trim(),
      ...?parsedRaw?.painAreas,
    ];
    final thisAvoidedFocus = <String>[
      if (avoidArea != null && avoidArea.trim().isNotEmpty)
        ...CheckInParser.parse('不练${avoidArea.trim()}').avoidedFocus,
      ...?parsedRaw?.avoidedFocus,
    ];
    final mergedSessionAvoidedFocus = normalizeSessionAvoidedFocus([
      ...current.sessionAvoidedFocus,
      ...thisAvoidedFocus,
    ]);
    final mergedSessionBlockedRiskTags = normalizeSessionBlockedRiskTags([
      ...current.sessionBlockedRiskTags,
      ...thisAvoidedAreas,
    ]);
    final inheritedMaxMinutes = normalizeSessionMaxMinutes(
      current.sessionMaxMinutes,
    );
    final nextSessionMaxMinutes = explicitShortenMinutes ?? inheritedMaxMinutes;

    final blockedTags = normalizeAreaToRiskTags([
      ...constraints,
      ...mergedSessionBlockedRiskTags,
    ]);
    final constraintAvoidsCardio = hasAvoidCardioInConstraints(constraints);
    final explicitCardioInRaw =
        !mergedSessionAvoidedFocus.contains('cardio') &&
        !constraintAvoidsCardio &&
        (parsedRaw?.wantedFocus.contains('cardio') ?? false);
    final avoidCardio =
        mergedSessionAvoidedFocus.contains('cardio') ||
        constraintAvoidsCardio ||
        (adjustment.avoidCardio && !explicitCardioInRaw);
    final avoidedMuscles = normalizeMusclesForAreas([
      ...mergedSessionAvoidedFocus,
      if (avoidCardio) 'cardio',
    ]);
    final style = trainingStyleFor(parsedRaw) ?? current.trainingStyle;
    if (style != null) {
      final safeSlugs = deepCoreCandidates(
        blockedTags: blockedTags,
        avoidedMuscles: avoidedMuscles,
        excluded: dislikedSlugs,
      );
      final completed = [
        for (final (index, ex) in current.exercises.indexed)
          if (completedExerciseIndices.contains(index)) ex,
      ];
      if (parsedRaw?.isHighRisk == true) {
        return current.copyWith(
          exercises: completed,
          estimatedMinutes: estimatePlanMinutes(completed),
          coachMessage: parsedRaw!.highRiskMessage,
          source: 'local_fallback',
        );
      }
      if (style != current.trainingStyle) {
        final plan = localDeepCorePlan(
          style: style,
          candidates: safeSlugs,
          minutes:
              nextSessionMaxMinutes ?? current.estimatedMinutes.clamp(5, 180),
          gentle: (parsedRaw?.energyLevel ?? 3) <= 2,
        );
        final exercises = [...completed, ...plan.exercises];
        return plan.copyWith(
          exercises: exercises,
          estimatedMinutes: estimatePlanMinutes(exercises),
          sessionAvoidedFocus: mergedSessionAvoidedFocus,
          sessionBlockedRiskTags: mergedSessionBlockedRiskTags,
          sessionAvoidRunning: mergedSessionAvoidRunning,
        );
      }
      // Don't let generic muscle-based replacement introduce weights during
      // shortening, exclusions or a mid-session swap.
      final remaining = <WorkoutExercise>[];
      final used = current.exercises.map((e) => e.slug).toSet();
      var swapped = false;
      for (final (index, ex) in current.exercises.indexed) {
        if (completedExerciseIndices.contains(index)) continue;
        final swap =
            effectiveType == 'replace_exercise' &&
            !swapped &&
            (adjustment.targetItemId == null ||
                ex.itemId == adjustment.targetItemId);
        if (!safeSlugs.contains(ex.slug) || swap) {
          final next = safeSlugs
              .where((slug) => !used.contains(slug))
              .firstOrNull;
          if (next != null) {
            remaining.add(deepCoreSwap(ex, next)!);
            used.add(next);
            swapped = true;
          } else if (safeSlugs.contains(ex.slug)) {
            remaining.add(ex);
          }
        } else {
          remaining.add(ex);
        }
      }
      if (effectiveType == 'reduce_intensity') {
        for (var i = 0; i < remaining.length; i++) {
          final ex = remaining[i];
          remaining[i] = ex.copyWith(
            sets: (ex.sets - 1).clamp(1, 3),
            targetDurationSeconds: (ex.targetDurationSeconds ?? 45).clamp(
              1,
              35,
            ),
          );
        }
      }
      while (remaining.isNotEmpty &&
          nextSessionMaxMinutes != null &&
          estimatePlanMinutes(remaining) > nextSessionMaxMinutes) {
        final i = remaining.lastIndexWhere((e) => e.sets > 1);
        if (i < 0) {
          remaining.removeLast();
        } else {
          remaining[i] = remaining[i].copyWith(sets: remaining[i].sets - 1);
        }
      }
      final exercises = [...completed, ...remaining];
      return current.copyWith(
        exercises: exercises,
        estimatedMinutes: estimatePlanMinutes(exercises),
        source: 'local_fallback',
        coachMessage: remaining.isEmpty
            ? '当前限制下没有可安排的剩余核心动作。'
            : effectiveType == 'replace_exercise' && !swapped
            ? '暂无其他符合要求的垫上动作，已保留原动作。'
            : '剩余动作约 ${estimatePlanMinutes(remaining)} 分钟。保持呼吸自然，动作放慢，骨盆不要晃动。',
        sessionAvoidedFocus: mergedSessionAvoidedFocus,
        sessionBlockedRiskTags: mergedSessionBlockedRiskTags,
        sessionMaxMinutes: nextSessionMaxMinutes,
        sessionAvoidRunning: mergedSessionAvoidRunning,
      );
    }

    // Bind completion flags to individual slots so dropping incompatible items
    // never shifts completion onto unrelated or duplicate exercises.
    final entries = [
      for (var i = 0; i < current.exercises.length; i++)
        _AdjustEntry(
          exercise: current.exercises[i],
          completed: completedExerciseIndices.contains(i),
        ),
    ];
    var title = current.title;
    var message = current.coachMessage;

    ({bool modified, int replaced, int dropped}) sanitizeBlockedEntries() {
      if (blockedTags.isEmpty &&
          avoidedMuscles.isEmpty &&
          dislikedSlugs.isEmpty &&
          !adjustment.homeOnly &&
          !avoidRunning) {
        return (modified: false, replaced: 0, dropped: 0);
      }
      final usedSlugs = {
        ...entries.map((e) => e.exercise.slug),
        ...dislikedSlugs,
      };
      const fallbackMuscles = ['背部', '胸部', '肩部', '核心', '二头', '三头', '腿部'];
      final sanitized = <_AdjustEntry>[];
      var replaced = 0;
      var dropped = 0;
      for (final entry in entries) {
        final ex = entry.exercise;
        if (entry.completed ||
            ((!adjustment.homeOnly || isHomeBodyweightExerciseSlug(ex.slug)) &&
                !(avoidRunning && isRunningExercise(ex)) &&
                !isExerciseBlocked(
                  ex,
                  blockedTags: blockedTags,
                  avoidedMuscles: avoidedMuscles,
                  dislikedSlugs: dislikedSlugs,
                ))) {
          sanitized.add(entry);
          continue;
        }
        final orig = ex.isCardio ? '有氧' : muscleForExercise(ex.slug);
        WorkoutExercise? replacement;
        for (final m in [
          if (!avoidedMuscles.contains(orig)) orig,
          ...fallbackMuscles.where(
            (m) => m != orig && !avoidedMuscles.contains(m),
          ),
        ]) {
          final candidate = _pickSafeExercise(
            muscle: m,
            blockedTags: blockedTags,
            preferMachine: true,
            avoidRunning: avoidRunning,
            excludeSlugs: usedSlugs,
            frequentSlugs: frequentSlugs,
            homeOnly: adjustment.homeOnly,
          );
          if (candidate != null &&
              !(avoidRunning && isRunningExercise(candidate)) &&
              !isExerciseBlocked(
                candidate,
                blockedTags: blockedTags,
                avoidedMuscles: avoidedMuscles,
                dislikedSlugs: dislikedSlugs,
              )) {
            replacement = candidate;
            break;
          }
        }
        if (replacement != null) {
          usedSlugs.add(replacement.slug);
          sanitized.add(
            _AdjustEntry(
              exercise: _applyReplacement(
                ex,
                replacement,
                exercisePresets,
                capabilities,
              ),
              completed: false,
            ),
          );
          replaced++;
        } else {
          dropped++;
        }
      }
      entries
        ..clear()
        ..addAll(sanitized);
      return (
        modified: replaced > 0 || dropped > 0,
        replaced: replaced,
        dropped: dropped,
      );
    }

    // Sanitize blocked uncompleted exercises before duration/intensity edits so
    // totals and trimming reflect the actual safe remaining exercises.
    final preSanitize = effectiveType == 'replace_exercise'
        ? (modified: false, replaced: 0, dropped: 0)
        : sanitizeBlockedEntries();

    int uncompletedCount() => entries.where((e) => !e.completed).length;
    int leftMins() => estimatePlanMinutes([
      for (final entry in entries)
        if (!entry.completed) entry.exercise,
    ]);

    bool shrinkUncompletedToBudget(int target) {
      if (uncompletedCount() <= 0 || leftMins() <= target) {
        return false;
      }
      var changed = false;
      // Drop uncompleted cardio from the back first if strength remains, then
      // trim sets, then drop uncompleted items from the back across all slots
      // while keeping every completed slot and at least one uncompleted slot.
      for (var i = entries.length - 1; i >= 0 && leftMins() > target; i--) {
        if (!entries[i].completed &&
            entries[i].exercise.isCardio &&
            uncompletedCount() > 1 &&
            entries.any((e) => !e.completed && !e.exercise.isCardio)) {
          entries.removeAt(i);
          changed = true;
        }
      }
      for (final minSets in const [2, 1]) {
        for (
          var i = entries.length - 1;
          minSets == 1 &&
              i >= 0 &&
              uncompletedCount() > 1 &&
              leftMins() > target;
          i--
        ) {
          if (!entries[i].completed) {
            entries.removeAt(i);
            changed = true;
          }
        }
        for (var trimmed = true; trimmed && leftMins() > target;) {
          trimmed = false;
          for (var i = entries.length - 1; i >= 0 && leftMins() > target; i--) {
            if (entries[i].completed) continue;
            final ex = entries[i].exercise;
            if (!ex.isCardio && ex.sets > minSets) {
              entries[i].exercise = ex.copyWith(sets: ex.sets - 1);
              trimmed = changed = true;
            } else if (minSets == 1 && ex.isCardio && ex.cardioMinutes > 5) {
              final next = (ex.cardioMinutes - (leftMins() - target)).clamp(
                5,
                ex.cardioMinutes,
              );
              if (next < ex.cardioMinutes) {
                entries[i].exercise = ex.copyWith(
                  repsMin: next,
                  repsMax: next,
                  targetDurationSeconds: next * 60,
                );
                trimmed = changed = true;
              }
            }
          }
        }
      }
      return changed;
    }

    switch (effectiveType) {
      case 'shorten':
        final target =
            (explicitShortenMinutes ??
                    (inheritedMaxMinutes != null && inheritedMaxMinutes < 20
                        ? inheritedMaxMinutes
                        : 20))
                .clamp(5, 180);
        final hasDone = entries.any((e) => e.completed);
        final beforeMins = leftMins();
        if (uncompletedCount() <= 0 || beforeMins <= target) {
          if (entries.isEmpty) {
            message = '当前安全条件与偏好下暂无可保留的动作。';
          } else if (uncompletedCount() <= 0) {
            message = preSanitize.modified
                ? '已保留已完成部分并移除受限的剩余动作，当前已无剩余动作。'
                : (hasDone ? '当前动作均已完成，无需缩短计划。' : '当前计划暂无可调整的动作。');
          } else if (preSanitize.modified) {
            message = hasDone
                ? '已保留已完成部分并避开受限动作，剩余动作预计约 $beforeMins 分钟。'
                : '已避开受限动作，当前计划预计约 $beforeMins 分钟。';
          } else {
            message = hasDone
                ? '已完成部分保持不变，剩余动作预计 $beforeMins 分钟，已在 $target 分钟内，无需精简。'
                : '当前计划预计 $beforeMins 分钟，已在 $target 分钟内，无需精简。';
          }
          break;
        }
        final changed = shrinkUncompletedToBudget(target);
        final afterMins = leftMins();
        if (!changed) {
          if (preSanitize.modified) {
            message = hasDone
                ? '已保留已完成部分并避开受限动作，剩余动作已是最简安排（约 $afterMins 分钟）。'
                : '已避开受限动作，当前计划已是最简安排（约 $afterMins 分钟）。';
          } else {
            message = hasDone
                ? '已完成部分保持不变，剩余动作已是最简安排（约 $afterMins 分钟），无法继续缩短。'
                : '当前计划已是最简安排（约 $afterMins 分钟），无法继续缩短。';
          }
        } else {
          title = '缩短版训练';
          final prefix = preSanitize.modified
              ? (hasDone ? '已保留已完成部分并避开受限动作，剩余动作' : '已避开受限动作，当前计划')
              : (hasDone ? '已保留已完成部分，剩余动作' : '当前计划');
          message = afterMins <= target
              ? '$prefix已精简至约 $afterMins 分钟。'
              : '$prefix已尽量精简至约 $afterMins 分钟。';
        }
      case 'reduce_intensity':
        var adjustedAny = false;
        for (final entry in entries) {
          if (entry.completed) continue;
          final ex = entry.exercise;
          if (ex.isCardio) continue;
          final nextLoad = ex.loadKg > 0
              ? ((ex.loadKg * 0.9) / 2.5).round() * 2.5
              : 0.0;
          entry.exercise = ex.copyWith(
            sets: (ex.sets - 1).clamp(1, 5),
            loadKg: nextLoad.clamp(0, 500),
            loadBasis: ex.loadKg > 0 ? 'conservative_adjustment' : ex.loadBasis,
          );
          adjustedAny = true;
        }
        if (entries.isEmpty) {
          message = '当前安全条件与偏好下暂无可保留的动作。';
        } else if (!adjustedAny && preSanitize.modified) {
          message = entries.any((e) => e.completed)
              ? '已保留已完成部分并移除受限动作，暂无可下调强度的剩余动作。'
              : '已避开受限动作，当前暂无可下调强度的力量动作。';
        } else {
          message = '已下调剩余动作的组数和参考重量，今天稳稳完成就好。';
        }
      case 'avoid_area':
        final area = (avoidArea ?? '').trim();
        final areaLabel = area.isEmpty ? '不适部位' : area;
        if (entries.isEmpty) {
          message = '已移除涉及“$areaLabel”的动作，当前条件下暂无可安全替换的动作。';
        } else if (preSanitize.dropped > 0 && preSanitize.replaced == 0) {
          message = entries.any((e) => e.completed)
              ? '已保留已完成部分并移除涉及“$areaLabel”的剩余动作。'
              : '已移除涉及“$areaLabel”的受限动作。';
        } else {
          message = '已把涉及“$areaLabel”的剩余动作替换为更稳妥的选择。';
        }
      case 'replace_exercise':
        var idx = -1;
        if (adjustment.targetItemId != null) {
          final uncompletedMatch = entries.indexWhere(
            (e) => !e.completed && e.exercise.itemId == adjustment.targetItemId,
          );
          if (uncompletedMatch >= 0) {
            idx = uncompletedMatch;
          } else if (!entries.any(
            (e) => e.exercise.itemId == adjustment.targetItemId,
          )) {
            idx = entries.indexWhere(
              (e) => !e.completed && !e.exercise.isCardio,
            );
          }
        } else {
          idx = entries.indexWhere((e) => !e.completed && !e.exercise.isCardio);
        }
        if (idx >= 0) {
          final currentEx = entries[idx].exercise;
          final usedSlugs = {
            ...entries.map((e) => e.exercise.slug),
            ...dislikedSlugs,
          };
          final targetMuscle = currentEx.isCardio
              ? '有氧'
              : muscleForExercise(currentEx.slug);
          final candidate = avoidedMuscles.contains(targetMuscle)
              ? null
              : _pickSafeExercise(
                  muscle: targetMuscle,
                  blockedTags: blockedTags,
                  preferMachine: false,
                  avoidRunning: avoidRunning,
                  excludeSlugs: usedSlugs,
                  frequentSlugs: frequentSlugs,
                  homeOnly: adjustment.homeOnly,
                );
          final replacement =
              candidate != null &&
                  !(avoidRunning && isRunningExercise(candidate)) &&
                  !isExerciseBlocked(
                    candidate,
                    blockedTags: blockedTags,
                    avoidedMuscles: avoidedMuscles,
                    dislikedSlugs: dislikedSlugs,
                  )
              ? candidate
              : null;
          if (replacement != null) {
            entries[idx].exercise = _applyReplacement(
              currentEx,
              replacement,
              exercisePresets,
              capabilities,
            );
            message = '已将${currentEx.name}替换为${replacement.name}，组数保持不变。';
          }
        }
        final postSanitize = sanitizeBlockedEntries();
        if (entries.isEmpty) {
          message = '当前安全条件与偏好下暂无可安全替换的动作。';
        } else if (postSanitize.modified && message == current.coachMessage) {
          message = '已根据安全条件调整剩余动作。';
        }
      default:
        message = entries.isEmpty ? '当前安全条件与偏好下暂无可保留的动作。' : '已根据你的反馈重新整理剩余训练。';
    }

    // Enforce inherited session time cap on non-shorten adjustments without
    // converting the operation into a shorten request or altering completed slots.
    if (effectiveType != 'shorten' && nextSessionMaxMinutes != null) {
      shrinkUncompletedToBudget(nextSessionMaxMinutes);
    }

    final finalExercises = [for (final entry in entries) entry.exercise];
    return current.copyWith(
      title: title,
      coachMessage: message,
      estimatedMinutes: estimatePlanMinutes(finalExercises),
      exercises: finalExercises,
      source: 'local_fallback',
      sessionAvoidedFocus: mergedSessionAvoidedFocus,
      sessionBlockedRiskTags: mergedSessionBlockedRiskTags,
      sessionMaxMinutes: nextSessionMaxMinutes,
      clearSessionMaxMinutes: nextSessionMaxMinutes == null,
      sessionAvoidRunning: mergedSessionAvoidRunning,
    );
  }

  WorkoutExercise _applyReplacement(
    WorkoutExercise current,
    WorkoutExercise replacement,
    Map<String, ExerciseTrainingPreset> exercisePresets,
    Map<String, ExerciseCapability> capabilities,
  ) {
    final preset = exercisePresets[replacement.slug];
    final loadInfo = preset?.loadKg != null
        ? (
            preset!.loadKg! > 0 ? preset.loadKg! : 0.0,
            preset.loadKg! > 0 ? 'user_input' : 'explore',
          )
        : _recommendLoad(capabilities[replacement.slug]);
    final nextSets = replacement.isCardio
        ? 1
        : (preset?.sets ??
              (current.isCardio ? defaultStrengthSets : current.sets));
    return current.copyWith(
      slug: replacement.slug,
      name: replacement.name,
      blockType: replacement.blockType,
      sets: nextSets.clamp(1, 8),
      repsMin: replacement.isCardio ? replacement.repsMin : defaultStrengthReps,
      repsMax: replacement.isCardio ? replacement.repsMax : defaultStrengthReps,
      targetDurationSeconds: replacement.targetDurationSeconds,
      restSeconds: replacement.restSeconds,
      cue: replacement.cue,
      loadKg: loadInfo.$1,
      loadBasis: loadInfo.$2,
    );
  }

  (double, String) _recommendLoad(ExerciseCapability? capability) {
    if (capability == null || capability.lastLoadKg <= 0) {
      return (0, 'explore');
    }
    if (capability.consecutiveEasyCount >= 2) {
      return (capability.lastLoadKg + 2.5, 'conservative_adjustment');
    }
    if (capability.typicalEffort == SetEffort.heavy) {
      return (
        (capability.lastLoadKg - 2.5).clamp(0, 500),
        'conservative_adjustment',
      );
    }
    return (capability.lastLoadKg, 'previous_session');
  }

  WorkoutExercise? pickReplacementExercise({
    WorkoutPlan? plan,
    bool homeOnly = false,
    bool avoidRunning = false,
    required WorkoutExercise current,
    required Set<String> excludeSlugs,
    Set<String> frequentSlugs = const {},
    Set<String> constraints = const {},
    Map<String, ExerciseCapability> capabilities = const {},
    Map<String, ExerciseTrainingPreset> exercisePresets = const {},
  }) {
    if (plan?.trainingStyle != null) {
      final pick = pickQuickSwapCandidates(
        plan: plan,
        current: current,
        excludeSlugs: excludeSlugs,
        constraints: constraints,
        limit: 1,
      ).firstOrNull;
      return pick == null ? null : deepCoreSwap(current, pick.entry.slug);
    }
    final targetMuscle = current.isCardio
        ? '有氧'
        : muscleForExercise(current.slug);
    if (targetMuscle == '有氧' && hasAvoidCardioInConstraints(constraints)) {
      return null;
    }
    final blockedTags = normalizeAreaToRiskTags(constraints);
    final mergedExclude = {...excludeSlugs, current.slug};
    final replacement = _pickSafeExercise(
      muscle: targetMuscle,
      homeOnly: homeOnly,
      blockedTags: blockedTags,
      preferMachine: true,
      avoidRunning: avoidRunning,
      excludeSlugs: mergedExclude,
      frequentSlugs: frequentSlugs,
    );
    if (replacement == null) return null;
    final preset = exercisePresets[replacement.slug];
    final cap = capabilities[replacement.slug];
    final loadInfo = preset?.loadKg != null
        ? (
            preset!.loadKg! > 0 ? preset.loadKg! : 0.0,
            preset.loadKg! > 0 ? 'user_input' : 'explore',
          )
        : _recommendLoad(cap);
    final nextSets = replacement.isCardio
        ? 1
        : (preset?.sets ??
              (current.isCardio ? defaultStrengthSets : current.sets));
    return current.copyWith(
      slug: replacement.slug,
      name: replacement.name,
      blockType: replacement.blockType,
      sets: nextSets.clamp(1, 8),
      cue: replacement.cue,
      repsMin: replacement.isCardio ? replacement.repsMin : defaultStrengthReps,
      repsMax: replacement.isCardio ? replacement.repsMax : defaultStrengthReps,
      targetDurationSeconds: replacement.targetDurationSeconds,
      restSeconds: replacement.restSeconds,
      loadKg: loadInfo.$1,
      loadBasis: loadInfo.$2,
    );
  }

  /// Returns up to [limit] ranked safe same-muscle replacement candidates
  /// for instant 1-tap swap inside a bottom sheet (avoiding full-library search).
  List<QuickSwapCandidate> pickQuickSwapCandidates({
    WorkoutPlan? plan,
    bool homeOnly = false,
    bool avoidRunning = false,
    required WorkoutExercise current,
    required Set<String> excludeSlugs,
    Set<String> frequentSlugs = const {},
    Set<String> constraints = const {},
    int limit = 3,
  }) {
    if (plan != null && plan.trainingStyle != null) {
      final slugs = deepCoreCandidates(
        blockedTags: normalizeAreaToRiskTags([
          ...constraints,
          ...plan.sessionBlockedRiskTags,
        ]),
        avoidedMuscles: normalizeMusclesForAreas(plan.sessionAvoidedFocus),
        excluded: {...excludeSlugs, current.slug},
      );
      return [
        for (final slug in slugs.take(limit))
          if (catalogEntryForSlug(slug) case final entry?)
            QuickSwapCandidate(entry: entry, badge: '垫上'),
      ];
    }
    final targetMuscle = current.isCardio
        ? '有氧'
        : muscleForExercise(current.slug);
    if (targetMuscle == '有氧' && hasAvoidCardioInConstraints(constraints)) {
      return const [];
    }
    final blockedTags = normalizeAreaToRiskTags(constraints);
    final currentEntry = catalogEntryForSlug(current.slug);

    final excludedIds = {
      exerciseSourceId(current.slug),
      ...excludeSlugs.map(exerciseSourceId),
    };
    final pool = exerciseCatalog.where((entry) {
      if (homeOnly && !isHomeBodyweightExerciseSlug(entry.slug)) return false;
      if (excludedIds.contains(entry.sourceId)) {
        return false;
      }
      if (avoidRunning && isRunningCatalogEntry(entry)) return false;
      if (current.isCardio) {
        if (entry.category != ExerciseCategory.cardio) return false;
      } else {
        if (entry.muscle != targetMuscle ||
            entry.category != ExerciseCategory.strength) {
          return false;
        }
      }
      if (blockedTags.intersection(riskTagsForEntry(entry)).isNotEmpty) {
        return false;
      }
      return true;
    }).toList();

    final curatedSlugs = curatedExerciseCatalog.map((e) => e.slug).toSet();
    int rank(ExerciseCatalogEntry e) {
      var s = 0;
      if (frequentSlugs.contains(e.slug)) s += 50;
      if (curatedSlugs.contains(e.slug)) s += 35;
      if (hasPlannerNameBonus(e)) s += 25;
      if (currentEntry != null && e.equipment == currentEntry.equipment) {
        s += 12;
      }
      if (e.equipment == ExerciseEquipment.machine ||
          e.equipment == ExerciseEquipment.dumbbell ||
          e.equipment == ExerciseEquipment.cable) {
        s += 10;
      }
      if (isObscureExerciseName(e.name)) s -= 40;
      return s;
    }

    pool.sort((a, b) => rank(b).compareTo(rank(a)));
    final top = pool.take(limit).toList();
    return [
      for (var i = 0; i < top.length; i++)
        QuickSwapCandidate(
          entry: top[i],
          badge: frequentSlugs.contains(top[i].slug)
              ? '常做'
              : i == 0
              ? '最贴合'
              : top[i].libraryEquipment.label,
        ),
    ];
  }

  WorkoutExercise? _pickSafeExercise({
    bool homeOnly = false,
    List<String> preferred = const [],
    required String muscle,
    required Set<String> blockedTags,
    required bool preferMachine,
    required bool avoidRunning,
    required Set<String> excludeSlugs,
    Set<String> frequentSlugs = const {},
  }) {
    final excludedIds = excludeSlugs.map(exerciseSourceId).toSet();
    bool excluded(String slug) =>
        excludedIds.contains(exerciseSourceId(slug)) ||
        (homeOnly && !isHomeBodyweightExerciseSlug(slug));
    if (muscle == '有氧') {
      final cardioCandidates = exerciseCatalog
          .where(
            (entry) =>
                entry.category == ExerciseCategory.cardio &&
                !excluded(entry.slug) &&
                !(avoidRunning && isRunningCatalogEntry(entry)) &&
                blockedTags.intersection(riskTagsForEntry(entry)).isEmpty,
          )
          .toList();
      if (cardioCandidates.isEmpty) return null;
      cardioCandidates.sort((a, b) {
        final aFreq = frequentSlugs.contains(a.slug) ? 1 : 0;
        final bFreq = frequentSlugs.contains(b.slug) ? 1 : 0;
        return bFreq.compareTo(aFreq);
      });
      final chosen = cardioCandidates.first;
      return WorkoutExercise(
        slug: chosen.slug,
        name: exerciseDisplayNameForEntry(chosen),
        blockType: 'cardio',
        sets: 1,
        repsMin: chosen.repsMin,
        repsMax: chosen.repsMax,
        targetDurationSeconds: 600,
        restSeconds: 0,
        loadKg: 0,
        cue: chosen.cue,
      );
    }

    // 1) Strongly prefer the user's real frequent exercises for this muscle if safe and not excluded.
    if (frequentSlugs.isNotEmpty) {
      final freqCandidates = <ExerciseCatalogEntry>[];
      for (final slug in frequentSlugs) {
        if (excluded(slug)) continue;
        final entry = catalogEntryForSlug(slug);
        if (entry == null) continue;
        if (entry.muscle != muscle ||
            entry.category != ExerciseCategory.strength) {
          continue;
        }
        if (avoidRunning && isRunningCatalogEntry(entry)) continue;
        if (blockedTags.intersection(riskTagsForEntry(entry)).isNotEmpty) {
          continue;
        }
        freqCandidates.add(entry);
      }
      if (freqCandidates.isNotEmpty) {
        if (preferMachine) {
          freqCandidates.sort((a, b) {
            final am = a.equipment == ExerciseEquipment.machine ? 1 : 0;
            final bm = b.equipment == ExerciseEquipment.machine ? 1 : 0;
            return bm.compareTo(am);
          });
        }
        final chosen = freqCandidates.first;
        return WorkoutExercise(
          slug: chosen.slug,
          name: exerciseDisplayNameForEntry(chosen),
          sets: defaultStrengthSets,
          repsMin: defaultStrengthReps,
          repsMax: defaultStrengthReps,
          restSeconds: chosen.restSeconds,
          loadKg: 0,
          cue: chosen.cue,
        );
      }
    }

    // 2) Prefer canonical exercises when matching muscle and safe.
    final canonical = preferred.isNotEmpty
        ? preferred
        : switch (muscle) {
            '腿部' => ['leg_press', 'machine_leg_curl'],
            '胸部' => ['machine_chest_press'],
            '背部' => ['lat_pulldown'],
            _ => const <String>[],
          };
    for (final slug in canonical) {
      if (excluded(slug)) continue;
      if (preferred.isNotEmpty && muscleForExercise(slug) != muscle) continue;
      if (blockedTags.intersection(riskTagsForSlug(slug)).isNotEmpty) continue;
      final entry = catalogEntryForSlug(slug);
      return WorkoutExercise(
        slug: slug,
        name: exerciseNameForSlug(slug),
        sets: defaultStrengthSets,
        repsMin: defaultStrengthReps,
        repsMax: defaultStrengthReps,
        restSeconds: entry?.restSeconds ?? 90,
        loadKg: 0,
        cue: entry?.cue ?? '动作稳定、全程可控。',
      );
    }

    final candidates = exerciseCatalog
        .where(
          (entry) =>
              entry.muscle == muscle &&
              entry.category == ExerciseCategory.strength &&
              !excluded(entry.slug) &&
              !(avoidRunning && isRunningCatalogEntry(entry)) &&
              blockedTags.intersection(riskTagsForEntry(entry)).isEmpty,
        )
        .toList();
    if (candidates.isEmpty) return null;

    final curatedSlugs = curatedExerciseCatalog.map((e) => e.slug).toSet();
    candidates.sort((a, b) {
      int score(ExerciseCatalogEntry e) {
        var s = 0;
        if (frequentSlugs.contains(e.slug)) s += 40;
        if (curatedSlugs.contains(e.slug)) s += 30;
        if (hasPlannerNameBonus(e)) s += 24;
        if (preferMachine && e.equipment == ExerciseEquipment.machine) s += 15;
        if (e.equipment == ExerciseEquipment.machine ||
            e.equipment == ExerciseEquipment.dumbbell ||
            e.equipment == ExerciseEquipment.cable) {
          s += 8;
        }
        if (isObscureExerciseName(e.name)) s -= 50;
        return s;
      }

      return score(b).compareTo(score(a));
    });
    final chosen = candidates.first;
    return WorkoutExercise(
      slug: chosen.slug,
      name: exerciseDisplayNameForEntry(chosen),
      sets: defaultStrengthSets,
      repsMin: defaultStrengthReps,
      repsMax: defaultStrengthReps,
      restSeconds: chosen.restSeconds,
      loadKg: 0,
      cue: chosen.cue,
    );
  }
}

class QuickSwapCandidate {
  const QuickSwapCandidate({required this.entry, required this.badge});

  final ExerciseCatalogEntry entry;
  final String badge;
}

class _AdjustEntry {
  _AdjustEntry({required this.exercise, required this.completed});

  WorkoutExercise exercise;
  final bool completed;
}
