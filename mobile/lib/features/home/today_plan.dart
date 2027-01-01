import '../../models/exercise_catalog.dart';
import '../../models/exercise_preset.dart';
import '../../models/workout_plan.dart';
import '../../services/checkin_parser.dart';
import '../../services/deep_core.dart';
import '../../services/local_planner.dart';

/// Manual controls and parsed text have independent lifetimes. Editing one
/// dimension must not silently cancel a restriction entered in another.
class TodayOptions {
  const TodayOptions({
    this.minutes = 40,
    this.energy = 3,
    this.avoid = const {},
    this.text = '',
    this.preferMinutes = false,
    this.preferEnergy = false,
  });

  final int minutes;
  final int energy;
  final Set<String> avoid;
  final String text;
  final bool preferMinutes;
  final bool preferEnergy;

  TodayOptions edit({
    int? minutes,
    int? energy,
    Set<String>? avoid,
    String? text,
  }) {
    final next = text ?? this.text;
    return TodayOptions(
      minutes: minutes ?? this.minutes,
      energy: energy ?? this.energy,
      avoid: avoid ?? this.avoid,
      text: next,
      preferMinutes:
          minutes != null ||
          preferMinutes &&
              CheckInParser.parseExplicitMinutes(next) ==
                  CheckInParser.parseExplicitMinutes(this.text),
      preferEnergy:
          energy != null ||
          preferEnergy &&
              CheckInParser.parseExplicitEnergy(next) ==
                  CheckInParser.parseExplicitEnergy(this.text),
    );
  }

  ParsedCheckIn get checkIn {
    final duration = preferMinutes
        ? minutes
        : CheckInParser.parseExplicitMinutes(text) ?? minutes;
    final feeling = preferEnergy
        ? energy
        : CheckInParser.parseExplicitEnergy(text) ?? energy;
    final statement = [
      '今天有 $duration 分钟',
      if (feeling <= 2) '有点累' else if (feeling >= 4) '状态很好' else '状态正常',
      if (avoid.contains('legs')) '不想练腿',
      if (avoid.contains('cardio')) '不做有氧',
    ].join('，');
    return CheckInParser.parse(
      text.trim().isEmpty ? '$statement。' : text.trim(),
      overrideMinutes: duration,
      overrideEnergy: feeling,
      overrideAvoided: avoid.toList(),
    );
  }
}

extension TodayExercise on WorkoutExercise {
  String get displayName => exerciseDisplayName(slug, fallbackName: name);
  String get dose {
    if (!isTimed) return '$sets 组 × $repsLabel';
    final seconds = timedSeconds(initialReps);
    final period = seconds % 60 == 0 ? '${seconds ~/ 60} 分钟' : '$seconds 秒';
    return sets == 1 ? period : '$sets 组 × $period';
  }
}

extension TodayVolume on WorkoutPlan {
  int get totalSets => exercises.fold(0, (total, item) => total + item.sets);
}

/// An undo step describes user choices, never an obsolete snapshot of
/// account data. Always re-validate replacements against the latest context.
class TodayDraft {
  const TodayDraft(
    this.options, {
    this.swaps = const {},
    this.useSaved = false,
  });
  final TodayOptions options;
  final Map<String, String> swaps;
  final bool useSaved;

  TodayDraft retime(int minutes) => TodayDraft(
    options.edit(minutes: minutes),
    swaps: swaps,
    useSaved: useSaved,
  );

  TodayDraft replace(String original, String next) => TodayDraft(
    options,
    swaps: {...swaps, original: next},
    useSaved: useSaved,
  );

  TodayDraft adjust(TodayOptions next) {
    final previous = options.checkIn;
    final current = next.checkIn;
    final sameFocus =
        options.text == next.text &&
        previous.avoidedFocus.join(',') == current.avoidedFocus.join(',');
    return TodayDraft(
      next,
      swaps: sameFocus ? swaps : const {},
      useSaved:
          useSaved && sameFocus && previous.energyLevel == current.energyLevel,
    );
  }
}

class TodayPreview {
  TodayPreview(this.context, this.draft, {WorkoutPlan? saved}) {
    if (checkIn.isHighRisk) return;
    final cached = draft.useSaved ? saved : null;
    final source = cached != null && _usable(cached)
        ? _fitSaved(cached)
        : switch (const LocalWorkoutPlanner().preview(
            context,
            checkIn,
            saved: saved,
          )) {
            WorkoutPlanResult(:final plan) => plan,
            StopGuidanceResult() => null,
          };
    if (source == null || source.exercises.isEmpty) return;
    original = source;
    plan = source;
    for (var index = 0; index < source.exercises.length; index++) {
      final requested = draft.swaps[slotKey(index)];
      if (requested == null) continue;
      final swap = replacement(index, requiredSlug: requested);
      if (swap != null) plan = _replace(index, swap);
    }
  }

  final WorkoutPlanningContext context;
  final TodayDraft draft;
  late final checkIn = draft.options.checkIn;
  late final _constraints = {
    ...collectProfileConstraints(context.profile, context.memories),
    ...checkIn.painAreas,
  };
  late final _home = isHomeTrainingEnvironment(
    context.profile.defaultEnvironment,
  );
  late final _avoidRunning =
      hasAvoidRunningPreference(context.profile, context.memories) ||
      isAvoidRunningPreference(checkIn.rawText);
  late final WorkoutPlan original;
  WorkoutPlan? plan;

  // Saved routines can repeat a lift, while generated sessions may move
  // a single exercise to another position when the time budget changes.
  String slotKey(int index) {
    final item = original.exercises[index];
    if (original.exercises.where((e) => e.slug == item.slug).length == 1) {
      return item.slug;
    }
    return '${item.slug}@$index';
  }

  bool _usable(WorkoutPlan cached) {
    final disliked = context.dislikedSlugs.map(exerciseSourceId).toSet();
    final blocked = normalizeAreaToRiskTags([
      ..._constraints,
      ...cached.sessionBlockedRiskTags,
    ]);
    final avoided = normalizeMusclesForAreas([
      ...checkIn.avoidedFocus,
      ...cached.sessionAvoidedFocus,
    ]);
    return cached.exercises.isNotEmpty &&
        cached.exercises.every(
          (item) =>
              !disliked.contains(exerciseSourceId(item.slug)) &&
              (!_home || isHomeBodyweightExerciseSlug(item.slug)) &&
              (!item.isCardio || !hasAvoidCardioInConstraints(_constraints)) &&
              (!(_avoidRunning || cached.sessionAvoidRunning) ||
                  !isRunningExercise(item)) &&
              !isExerciseBlocked(
                item,
                blockedTags: blocked,
                avoidedMuscles: avoided,
                dislikedSlugs: context.dislikedSlugs,
              ),
        );
  }

  // A saved or AI-edited workout keeps its exercise order. Shortening it never
  // inserts an unrelated exercise, changes a load, or increases a time target.
  WorkoutPlan _fitSaved(WorkoutPlan saved) {
    final minutes = checkIn.availableMinutes;
    if (minutes == saved.sessionMaxMinutes ||
        saved.sessionMaxMinutes == null && minutes >= saved.estimatedMinutes) {
      return saved;
    }
    final items = saved.exercises.toList();
    while (estimatePlanMinutes(items) > minutes && items.isNotEmpty) {
      final last = items.last;
      if (last.sets > 1) {
        items.last = last.copyWith(sets: last.sets - 1);
      } else if (items.length == 1 && last.isTimed) {
        items.last = last.copyWith(
          repsMin: minutes,
          repsMax: minutes,
          targetDurationSeconds: minutes * 60,
        );
      } else {
        items.removeLast();
      }
    }
    return saved.copyWith(
      exercises: items,
      estimatedMinutes: estimatePlanMinutes(items),
      sessionMaxMinutes: minutes,
    );
  }

  WorkoutPlan _replace(int index, WorkoutExercise item) {
    final items = plan!.exercises.toList()..[index] = item;
    return plan!.copyWith(
      exercises: items,
      estimatedMinutes: estimatePlanMinutes(items),
    );
  }

  // Keep a vertical pull, a row or a curl in the same movement family.
  // These are preferences within the planner's already filtered safe pool.
  static List<String> _alternatives(WorkoutExercise current) {
    switch (current.primaryMuscle) {
      case '背部':
        const vertical = [
          'ex_assisted_pull_up',
          'ex_lever_high_row',
          'ex_cable_lat_pulldown_full_range_of_motion',
          'ex_cable_straight_arm_pulldown',
        ];
        const horizontal = [
          'ex_cable_seated_row',
          'ex_lever_seated_row',
          'ex_dumbbell_one_arm_bent_over_row',
          'ex_dumbbell_incline_row',
          'ex_dumbbell_bent_over_row',
        ];
        return current.slug.contains('row') &&
                current.slug != 'ex_lever_high_row'
            ? [...horizontal, ...vertical]
            : [...vertical, ...horizontal];
      case '二头':
        return const [
          'ex_dumbbell_hammer_curl',
          'ex_cable_hammer_curl_with_rope',
          'ex_dumbbell_incline_curl',
          'ex_dumbbell_alternate_biceps_curl',
        ];
      case '腿部':
        return const ['ex_lever_seated_leg_curl', 'ex_sled_45_leg_press'];
      default:
        return const [];
    }
  }

  /// Returns exactly the movement shown while hovering. Exclude already
  /// scheduled movements (including aliases) and honor the user's equipment,
  /// history, current restrictions and timed/core prescription.
  WorkoutExercise? replacement(
    int index, {
    String? requiredSlug,
    String? previous,
  }) {
    final currentPlan = plan;
    if (currentPlan == null ||
        index < 0 ||
        index >= currentPlan.exercises.length) {
      return null;
    }
    final item = currentPlan.exercises[index];
    if (item.isTimed && !item.isCardio && currentPlan.trainingStyle == null) {
      return null;
    }
    final exclude = {
      ...context.dislikedSlugs,
      for (final exercise in currentPlan.exercises) exercise.slug,
    };
    final candidates = const LocalWorkoutPlanner().pickQuickSwapCandidates(
      current: item,
      plan: currentPlan,
      homeOnly: _home,
      constraints: {..._constraints, ...currentPlan.sessionBlockedRiskTags},
      avoidRunning: _avoidRunning || currentPlan.sessionAvoidRunning,
      frequentSlugs: context.frequentSlugs,
      excludeSlugs: exclude,
      limit: exerciseCatalog.length,
    );
    final occupied = exclude.map(exerciseSourceId).toSet();
    final possible = candidates
        .map((c) => c.entry)
        .where(
          (entry) =>
              !occupied.contains(entry.sourceId) &&
              (requiredSlug == null || entry.slug == requiredSlug),
        )
        .toList();
    if (possible.isEmpty) return null;
    final previousId = previous == null ? null : exerciseSourceId(previous);
    final fresh = possible.where((e) => e.sourceId != previousId);
    final bySlug = {for (final entry in fresh) entry.slug: entry};
    final pick =
        fresh
            .where((e) => context.frequentSlugs.contains(e.slug))
            .firstOrNull ??
        _alternatives(item).map((slug) => bySlug[slug]).nonNulls.firstOrNull ??
        fresh.firstOrNull ??
        possible.first;
    final initial = original.exercises[index];
    if (pick.sourceId == exerciseSourceId(initial.slug)) return initial;
    if (currentPlan.trainingStyle != null) return deepCoreSwap(item, pick.slug);
    // Do not carry a different machine's weight into the new exercise.
    final preset = context.exercisePresets[pick.slug];
    final swapped = item.copyWith(
      slug: pick.slug,
      name: exerciseDisplayNameForEntry(pick),
      cue: pick.cue,
      loadKg: 0,
      loadBasis: 'explore',
      alternativeSlugs: const [],
    );
    return applyExercisePresetToExercise(
      swapped,
      preset: preset,
      capability: context.capabilities[pick.slug],
    ).copyWith(sets: item.sets, restSeconds: item.restSeconds);
  }
}
