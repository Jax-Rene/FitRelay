import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/exercise_catalog.dart';
import '../../models/exercise_preset.dart';
import '../../models/workout_plan.dart';
import '../../models/set_timer.dart';
import '../../services/account_preferences.dart';
import '../../services/api_client.dart';
import '../../services/cdn_media.dart';
import '../../services/deep_core.dart';
import '../../services/local_planner.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/exercise_cover.dart';
import '../../widgets/start_training_button.dart';
import '../course_packs/course_packs_screen.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../workout/workout_screen.dart';

const workoutStartCardioConflictNotice = '这份计划包含有氧动作，与你的训练限制冲突。';

enum WorkoutStartCardioConflict { none, containsCardio, onlyCardio }

/// Checks whether starting a brand-new workout from [plan] conflicts with a
/// confirmed avoid-cardio constraint. Pure preferences and non-cardio plans
/// are never blocked.
Future<WorkoutStartCardioConflict> checkWorkoutStartCardioConflict(
  WorkoutPlan plan,
  FitRelayStore store,
) async {
  if (!plan.exercises.any((exercise) => exercise.isCardio)) {
    return WorkoutStartCardioConflict.none;
  }
  final profile = await store.loadProfile();
  final memories = await store.confirmedMemories();
  final constraints = collectProfileConstraints(profile, memories);
  if (!hasAvoidCardioInConstraints(constraints)) {
    return WorkoutStartCardioConflict.none;
  }
  final onlyCardio = plan.exercises.every((exercise) => exercise.isCardio);
  return onlyCardio
      ? WorkoutStartCardioConflict.onlyCardio
      : WorkoutStartCardioConflict.containsCardio;
}

String workoutStartCardioConflictMessage(WorkoutStartCardioConflict conflict) =>
    switch (conflict) {
      WorkoutStartCardioConflict.none => '',
      WorkoutStartCardioConflict.containsCardio =>
        '$workoutStartCardioConflictNotice请先取消有氧再开始训练。',
      WorkoutStartCardioConflict.onlyCardio =>
        '$workoutStartCardioConflictNotice请先添加其他动作，再取消有氧。',
    };

// Preserve custom names, even if a user happened to use a template title.
String _titleForExercises(WorkoutPlan plan, bool includesCardio) {
  if (plan.exercises.isEmpty) return plan.title;
  if (plan.id.startsWith('pack_builtin_lower_body_') &&
      (plan.title == '下肢力量 + 有氧' || plan.title == '下肢力量训练')) {
    return includesCardio ? '下肢力量 + 有氧' : '下肢力量训练';
  }
  if (plan.sessionType == 'course_pack' || plan.source == 'course_pack') {
    return plan.title;
  }
  if (plan.title == '力量 + 有氧训练' ||
      plan.title == '有氧训练' ||
      plan.title == '力量训练') {
    if (!includesCardio) return '力量训练';
    return plan.exercises.every((exercise) => exercise.isCardio)
        ? '有氧训练'
        : '力量 + 有氧训练';
  }
  return plan.title;
}

/// Updates a cardio exercise's target duration in minutes (1..180) while
/// keeping its itemId and canonical cardio fields intact.
WorkoutExercise applyCardioDurationMinutes(
  WorkoutExercise exercise,
  int minutes,
) {
  return _applyCardioDuration(exercise, minutes.clamp(1, 180) * 60);
}

WorkoutExercise _applyCardioDuration(WorkoutExercise exercise, int seconds) {
  final target = seconds.clamp(
    SetTimer.minTargetSeconds,
    SetTimer.maxTargetSeconds,
  );
  final minutes = (target / 60).round().clamp(1, 180);
  return exercise.copyWith(
    repsMin: minutes,
    repsMax: minutes,
    targetDurationSeconds: target,
    restSeconds: exercise.sets > 1 ? exercise.restSeconds : 0,
    loadKg: 0,
    loadBasis: 'explore',
  );
}

/// Updates a non-cardio timed exercise's sets, load, rest, and exact duration
/// in seconds while preserving its itemId and non-cardio classification.
WorkoutExercise applyTimedStrengthAdjustment(
  WorkoutExercise exercise, {
  required int sets,
  required double loadKg,
  required int restSeconds,
  required int durationSeconds,
}) {
  final clampedLoad = loadKg.clamp(0.0, 500.0).toDouble();
  return exercise.copyWith(
    sets: sets.clamp(1, 8),
    loadKg: clampedLoad,
    loadBasis: clampedLoad > 0 ? 'user_input' : 'explore',
    restSeconds: restSeconds.clamp(0, 600),
    targetDurationSeconds: durationSeconds.clamp(
      SetTimer.minTargetSeconds,
      SetTimer.maxTargetSeconds,
    ),
  );
}

/// Direction B ("专注教练" Focus Coach) Plan Screen:
/// - Vertical timeline with per-exercise estimated minutes
/// - "为什么这样排" rationale card
/// - In-place quick-adjustment pills (no hunting in nested menus)
/// - Swipe left or tap swap -> 3-candidate Quick Swap bottom sheet
/// - A single tap starts the displayed workout.
/// - Auto-caches today's plan so pressing Back never loses it
class PlanScreen extends StatefulWidget {
  const PlanScreen({super.key, required this.plan, this.store, this.apiClient});
  final WorkoutPlan plan;
  final FitRelayStore? store;
  final ApiClient? apiClient;

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late final ApiClient _apiClient =
      widget.apiClient ?? ApiClient(store: _store);
  // The plan belongs to the account that opened this screen.
  final int _accountEpoch = AccountPreferences.currentEpoch;
  late WorkoutPlan _plan;
  bool _adjusting = false;
  bool _startingWorkout = false;
  String? _activeConstraint;
  bool _cardioExcludedByConstraint = false;

  bool get _hasExercises => _plan.exercises.isNotEmpty;
  bool get _isAccountSessionActive =>
      _accountEpoch == AccountPreferences.currentEpoch;

  @override
  void initState() {
    super.initState();
    _plan = widget.plan;
    if (_plan.exercises.isNotEmpty) {
      unawaited(_store.saveTodayCachedPlan(_plan));
    }
    unawaited(_loadConstraintLabel());
  }

  Future<void> _loadConstraintLabel() async {
    final profile = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    if (!mounted || !_isAccountSessionActive) return;
    final limitation = profile.limitation.trim();
    final nextConstraint = limitation.isNotEmpty && limitation != '暂无'
        ? limitation
        : null;
    final nextCardioExcluded = hasAvoidCardioInConstraints(
      collectProfileConstraints(profile, memories),
    );
    if (nextConstraint != _activeConstraint ||
        nextCardioExcluded != _cardioExcludedByConstraint) {
      setState(() {
        _activeConstraint = nextConstraint;
        _cardioExcludedByConstraint = nextCardioExcluded;
      });
    }
  }

  void _showCardioExcludedNotice() {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text(cardioExcludedByConstraintMessage)),
      );
  }

  Future<bool> _isCardioSelectionBlocked(ExerciseCatalogEntry selected) async {
    if (!isCardioCatalogEntry(selected)) return false;
    final profile = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    final blocked = isCardioEntryBlockedByConstraints(
      selected,
      profile,
      memories,
    );
    if (mounted &&
        _isAccountSessionActive &&
        blocked != _cardioExcludedByConstraint) {
      setState(() => _cardioExcludedByConstraint = blocked);
    }
    return blocked;
  }

  void _showPlanBusyNotice() {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(_startingWorkout ? '正在进入训练，请稍候。' : '正在调整计划，请稍候。'),
        ),
      );
  }

  bool _canEditPlanOrNotify() {
    if (!mounted || !_isAccountSessionActive) return false;
    if (_adjusting || _startingWorkout) {
      _showPlanBusyNotice();
      return false;
    }
    return true;
  }

  bool _canMutatePlan(WorkoutPlan expectedPlan) =>
      mounted &&
      _isAccountSessionActive &&
      !_adjusting &&
      !_startingWorkout &&
      identical(_plan, expectedPlan);

  bool _matchesPlanTarget(
    int index,
    WorkoutPlan expectedPlan,
    WorkoutExercise expectedTarget,
  ) =>
      _canMutatePlan(expectedPlan) &&
      index >= 0 &&
      index < _plan.exercises.length &&
      identical(_plan.exercises[index], expectedTarget);

  void _updatePlan(WorkoutPlan next) {
    if (!mounted || !_isAccountSessionActive) return;
    final hadExercises = _plan.exercises.isNotEmpty;
    final hadCardio = _plan.exercises.any((exercise) => exercise.isCardio);
    final hasCardio = next.exercises.any((exercise) => exercise.isCardio);
    final hadStrength = _plan.exercises.any((exercise) => !exercise.isCardio);
    final hasStrength = next.exercises.any((exercise) => !exercise.isCardio);
    var updated = next;
    if ((hadCardio != hasCardio || hadStrength != hasStrength) &&
        next.exercises.isNotEmpty) {
      final syncedTitle = _titleForExercises(next, hasCardio);
      if (syncedTitle != next.title) {
        updated = next.copyWith(title: syncedTitle);
      }
    }
    setState(() => _plan = updated);
    if (updated.exercises.isNotEmpty) {
      unawaited(_store.saveTodayCachedPlan(updated));
    } else if (hadExercises) {
      unawaited(_store.clearTodayCachedPlan());
    }
  }

  Future<void> _adjust({
    required String type,
    int? remainingMinutes,
    String? rawText,
  }) async {
    if (!_isAccountSessionActive || _adjusting || _startingWorkout) return;
    final initial = _plan;
    AppHaptics.selection();
    setState(() => _adjusting = true);
    try {
      final adjusted = await _apiClient.adjustPlan(
        initial,
        type: type,
        remainingMinutes: remainingMinutes,
        rawText: rawText,
      );
      if (!mounted) return;
      if (!_isAccountSessionActive || !identical(_plan, initial)) {
        setState(() => _adjusting = false);
        return;
      }
      _updatePlan(adjusted);
      setState(() => _adjusting = false);
      // Inline summary renders adjusted.coachMessage in a live region.
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
    } catch (error) {
      if (!mounted) return;
      setState(() => _adjusting = false);
      if (!_isAccountSessionActive) return;
      final message = error is ApiException && error.statusCode == 401
          ? error.message
          : '调整失败，请稍后重试';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _addExerciseFromLibrary() async {
    if (!_isAccountSessionActive) return;
    if (_adjusting || _startingWorkout) {
      _showPlanBusyNotice();
      return;
    }
    final initial = _plan;
    final selected = await Navigator.of(context).push<ExerciseCatalogEntry>(
      MaterialPageRoute(
        builder: (_) => ExerciseLibraryScreen(
          selectionMode: true,
          excludeCardio: _cardioExcludedByConstraint,
          store: _store,
        ),
      ),
    );
    if (selected == null || !_canMutatePlan(initial)) return;
    if (await _isCardioSelectionBlocked(selected)) {
      if (!mounted || !_canMutatePlan(initial)) return;
      _showCardioExcludedNotice();
      return;
    }
    if (!mounted || !_canMutatePlan(initial)) return;
    final presets = await _store.loadExercisePresets();
    final capabilities = await _store.loadCapabilities();
    if (!mounted || !_canMutatePlan(initial)) return;
    final added = buildExerciseFromCatalog(
      selected,
      preset: presets[selected.slug],
      capability: capabilities[selected.slug],
      itemId: 'item_${DateTime.now().millisecondsSinceEpoch}',
    );
    unawaited(_store.recordExerciseChoice(selected.slug));
    final exercises = [..._plan.exercises, added];
    _updatePlan(
      _plan.copyWith(
        exercises: exercises,
        estimatedMinutes: estimatePlanMinutes(exercises),
      ),
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已添加 ${exerciseDisplayName(added.slug, fallbackName: added.name)}',
        ),
      ),
    );
  }

  Future<void> _toggleCardio() async {
    if (!_isAccountSessionActive) return;
    if (_adjusting || _startingWorkout) {
      _showPlanBusyNotice();
      return;
    }
    AppHaptics.selection();
    final hasCardio = _plan.exercises.any((item) => item.isCardio);
    final exercises = [..._plan.exercises];
    if (hasCardio) {
      exercises.removeWhere((item) => item.isCardio);
      if (exercises.isEmpty) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('当前只有有氧动作，请先添加其他动作。')));
        return;
      }
    } else {
      final initial = _plan;
      final profile = await _store.loadProfile();
      final memories = await _store.confirmedMemories();
      if (!mounted || !_canMutatePlan(initial)) return;
      final constraints = collectProfileConstraints(profile, memories);
      final cardioExcluded = hasAvoidCardioInConstraints(constraints);
      if (cardioExcluded != _cardioExcludedByConstraint) {
        setState(() => _cardioExcludedByConstraint = cardioExcluded);
      }
      if (cardioExcluded) {
        _showCardioExcludedNotice();
        return;
      }
      final homeOnly = isHomeTrainingEnvironment(profile.defaultEnvironment);
      final slug = homeOnly
          ? homeBodyweightCardioSlug
          : 'incline_treadmill_walk';
      final prefs = await _store.loadExercisePreferences();
      if (!mounted || !_canMutatePlan(initial)) return;
      final blocked = normalizeAreaToRiskTags(constraints);
      if (containsExerciseSlug(prefs.dislikedSlugs, slug) ||
          blocked.intersection(riskTagsForSlug(slug)).isNotEmpty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('暂无合适的有氧动作，可以从动作库手动选择。')));
        return;
      }
      exercises.add(
        WorkoutExercise(
          itemId: 'item_cardio_added',
          slug: slug,
          name: exerciseDisplayName(slug),
          blockType: 'cardio',
          sets: 1,
          repsMin: 10,
          repsMax: 10,
          targetDurationSeconds: 600,
          restSeconds: 0,
          loadKg: 0,
          loadBasis: 'explore',
          cue: '保持能够说完整句子的强度。',
        ),
      );
    }
    _updatePlan(
      _plan.copyWith(
        exercises: exercises,
        estimatedMinutes: estimatePlanMinutes(exercises),
      ),
    );
  }

  Future<void> _showFreeTextAdjust() async {
    if (!_isAccountSessionActive) return;
    if (_adjusting || _startingWorkout) {
      _showPlanBusyNotice();
      return;
    }
    final initial = _plan;
    final text = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const _FreeTextAdjustSheet(),
    );
    if (text == null || text.isEmpty || !_canMutatePlan(initial)) return;
    await _adjust(type: 'free_text', rawText: text);
  }

  Future<void> _saveAsCoursePack() async {
    if (!_hasExercises || !_isAccountSessionActive) return;
    if (_adjusting || _startingWorkout) {
      _showPlanBusyNotice();
      return;
    }
    final saved = await showSaveCoursePackSheet(
      context,
      store: _store,
      exercises: _plan.exercises,
      suggestedName: _plan.title,
    );
    if (saved != null && mounted && _isAccountSessionActive) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _store.lastMutationSynced
                ? '已保存课程包「${saved.name}」并同步云端'
                : '已保存课程包「${saved.name}」',
          ),
        ),
      );
    }
  }

  /// Instant 3-candidate Quick Swap Bottom Sheet (P1 #15).
  Future<void> _openQuickSwapSheet(
    int index, {
    required WorkoutPlan expectedPlan,
    required WorkoutExercise expectedTarget,
  }) async {
    if (!_isAccountSessionActive) return;
    if (_adjusting || _startingWorkout) {
      _showPlanBusyNotice();
      return;
    }
    final initial = expectedPlan;
    final target = expectedTarget;
    if (!_matchesPlanTarget(index, initial, target)) return;
    AppHaptics.selection();
    final prefs = await _store.loadExercisePreferences();
    final profile = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    if (!mounted || !_matchesPlanTarget(index, initial, target)) return;
    final constraints = collectProfileConstraints(profile, memories);
    final exclude = {
      ..._plan.exercises.map((e) => e.slug),
      ...prefs.dislikedSlugs,
    };
    final isHome = isHomeTrainingEnvironment(profile.defaultEnvironment);
    final avoidRunning = hasAvoidRunningPreference(profile, memories);
    final candidates = const LocalWorkoutPlanner().pickQuickSwapCandidates(
      plan: _plan,
      current: target,
      excludeSlugs: exclude,
      frequentSlugs: prefs.frequentSlugs,
      constraints: constraints,
      homeOnly: isHome,
      avoidRunning: avoidRunning,
      limit: 3,
    );

    final selected = await showModalBottomSheet<ExerciseCatalogEntry>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        final c = sheetContext.colors;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '替换「${exerciseDisplayName(target.slug, fallbackName: target.name)}」',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  candidates.isEmpty
                      ? '暂无合适的替换动作，可以从动作库手动选择。'
                      : isHome
                      ? '以下动作无需专用器械，点选即可替换。'
                      : '点选下方动作即可替换。',
                  style: TextStyle(color: c.muted, fontSize: 12.5),
                ),
                const SizedBox(height: 14),
                for (final cand in candidates) ...[
                  Material(
                    color: c.panelSoft,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    child: InkWell(
                      onTap: () => Navigator.pop(sheetContext, cand.entry),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: ColoredBox(
                                color: Colors.white,
                                child: Image(
                                  image: exerciseImageProvider(
                                    cand.entry.coverAsset,
                                    cacheWidth: 132,
                                  ),
                                  width: 44,
                                  height: 44,
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                  errorBuilder: (_, _, _) => const SizedBox(
                                    width: 44,
                                    height: 44,
                                    child: Icon(
                                      Icons.fitness_center_rounded,
                                      size: 20,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    exerciseDisplayNameForEntry(cand.entry),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: c.text,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    '${cand.entry.libraryEquipment.label} · ${cand.entry.muscle}',
                                    style: TextStyle(
                                      color: c.muted,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: cand.badge == '最贴合'
                                    ? c.accentSoft
                                    : c.panel,
                                borderRadius: BorderRadius.circular(
                                  AppRadius.pill,
                                ),
                              ),
                              child: Text(
                                cand.badge,
                                style: TextStyle(
                                  color: cand.badge == '最贴合'
                                      ? c.accent
                                      : c.textSecondary,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                const SizedBox(height: 4),
                OutlinedButton(
                  onPressed: () async {
                    Navigator.pop(sheetContext);
                    if (!_matchesPlanTarget(index, initial, target)) return;
                    final picked = await Navigator.of(context)
                        .push<ExerciseCatalogEntry>(
                          MaterialPageRoute(
                            builder: (_) => ExerciseLibraryScreen(
                              initialMuscle: muscleForExercise(target.slug),
                              currentSlug: target.slug,
                              excludeCardio: hasAvoidCardioInConstraints(
                                constraints,
                              ),
                              selectionMode: true,
                              store: _store,
                            ),
                          ),
                        );
                    if (picked != null &&
                        _matchesPlanTarget(index, initial, target)) {
                      await _replaceExerciseFromCatalog(
                        index,
                        picked,
                        expectedPlan: initial,
                        expectedTarget: target,
                      );
                    }
                  },
                  child: const Text('浏览全部动作库  ›'),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (selected != null && _matchesPlanTarget(index, initial, target)) {
      await _replaceExerciseFromCatalog(
        index,
        selected,
        expectedPlan: initial,
        expectedTarget: target,
      );
    }
  }

  Future<void> _startWorkout() async {
    if (!_isAccountSessionActive ||
        _startingWorkout ||
        _adjusting ||
        !_hasExercises ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final initialPlan = _plan;
    _startingWorkout = true;
    try {
      final conflict = await checkWorkoutStartCardioConflict(
        initialPlan,
        _store,
      );
      if (!mounted ||
          !_isAccountSessionActive ||
          !identical(_plan, initialPlan) ||
          _adjusting ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      if (conflict != WorkoutStartCardioConflict.none) {
        if (!_cardioExcludedByConstraint) {
          setState(() => _cardioExcludedByConstraint = true);
        }
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(workoutStartCardioConflictMessage(conflict)),
            ),
          );
        return;
      }
      if (await offerExistingWorkout(context, _store, _apiClient)) return;
      if (!mounted ||
          !_isAccountSessionActive ||
          !identical(_plan, initialPlan) ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      AppHaptics.setComplete();
      final reduced = MediaQuery.disableAnimationsOf(context);
      await Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(
          transitionDuration: reduced ? Duration.zero : AppMotion.medium,
          reverseTransitionDuration: reduced ? Duration.zero : AppMotion.short,
          pageBuilder: (_, _, _) => WorkoutScreen(
            plan: initialPlan,
            store: _store,
            apiClient: _apiClient,
          ),
          transitionsBuilder: (_, animation, _, child) {
            final curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
            );
            return FadeTransition(
              opacity: curved,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 0.05),
                  end: Offset.zero,
                ).animate(curved),
                child: child,
              ),
            );
          },
        ),
      );
    } finally {
      _startingWorkout = false;
    }
  }

  int _exerciseMinutes(WorkoutExercise ex) {
    if (ex.isTimed) {
      final totalSeconds =
          ex.timedSeconds(ex.initialReps) * ex.sets +
          (ex.sets - 1).clamp(0, 8) * ex.restSeconds;
      return (totalSeconds / 60).round().clamp(1, 180);
    }
    return ((ex.sets * (45 + ex.restSeconds)) / 60).round().clamp(3, 45);
  }

  int? _shortenTargetMinutes() {
    final minutes = _plan.estimatedMinutes;
    if (minutes > 25) return 25;
    if (minutes > 15) return 15;
    if (minutes > 10) return 10;
    return null;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _page(context, constraints.maxWidth),
  );

  Widget _page(BuildContext context, double viewportWidth) {
    final c = context.colors;
    final planSnapshot = _plan;
    final shortenTarget = _shortenTargetMinutes();
    final strengthSets = _plan.exercises
        .where((item) => !item.isCardio)
        .fold<int>(0, (sum, item) => sum + item.sets);
    final hasCardio = _plan.exercises.any((item) => item.isCardio);

    final isLocalPlan =
        _plan.source == 'local_fallback' ||
        _plan.source == 'deterministic_fallback';
    final provenanceNotice = isLocalPlan
        ? ((_plan.fallbackNotice?.trim().isNotEmpty ?? false)
              ? _plan.fallbackNotice!.trim()
              : '当前由本地规则结合你的训练记录与偏好生成今日安排。')
        : null;

    final metaParts = <String>[
      '${_plan.estimatedMinutes} 分钟',
      '${_plan.exercises.length} 个动作',
      if (strengthSets > 0) '$strengthSets 组',
      if (_activeConstraint != null) '训练限制 · $_activeConstraint',
      if (_plan.source == 'course_pack') '课程包',
      if (_plan.source == 'ai' || _plan.source == 'repaired_ai') 'AI 规划',
      if (isLocalPlan) '本地规则',
    ];

    final panels = _hasExercises
        ? TrainingPanels.resolve(context, viewportWidth)
        : null;
    final contentInset = EdgeInsets.symmetric(
      horizontal: panels == null
          ? ((viewportWidth - 720) / 2).clamp(0.0, double.infinity)
          : 0,
    );
    final overview = <Widget>[
      Text(
        _plan.title,
        style: TextStyle(
          color: c.text,
          fontSize: panels == null ? 26 : 31,
          height: 1.2,
          fontWeight: FontWeight.w800,
          letterSpacing: -0.5,
        ),
      ),
      const SizedBox(height: 6),
      Text(
        metaParts.join(' · '),
        style: TextStyle(
          color: c.muted,
          fontSize: 13,
          fontWeight: FontWeight.w500,
          fontFeatures: AppTextStyles.tabular,
        ),
      ),

      if (_adjusting) ...[
        const SizedBox(height: 12),
        LinearProgressIndicator(
          minHeight: 2.5,
          color: c.accent,
          backgroundColor: c.panelSoft,
        ),
      ],

      if (panels == null) const SizedBox(height: 22),
    ];
    final timeline = <Widget>[
      if (!_hasExercises)
        _buildEmptyState(c, provenanceNotice)
      else
        Stack(
          children: [
            if (_plan.exercises.length > 1 && panels == null)
              Positioned(
                left: 23,
                top: 24,
                bottom: 24,
                child: Container(width: 2, color: c.line),
              ),
            Column(
              children: [
                for (var i = 0; i < _plan.exercises.length; i++) ...[
                  if (i > 0)
                    if (panels == null)
                      const SizedBox(height: 14)
                    else
                      Divider(
                        height: 26,
                        color: c.line,
                        indent: 16,
                        endIndent: 16,
                      ),
                  _TimelineExerciseRow(
                    panels: panels,
                    key: ValueKey(
                      '${_plan.exercises[i].slug}_${_plan.exercises[i].sets}_${_plan.exercises[i].loadKg}_$i',
                    ),
                    index: i,
                    exercise: _plan.exercises[i],
                    showCoreCue: _plan.trainingStyle != null,
                    estimatedMinutes: _exerciseMinutes(_plan.exercises[i]),
                    store: _store,
                    canOpenDetail: () => mounted && _isAccountSessionActive,
                    canEdit: _canEditPlanOrNotify,
                    onQuickSwap: () => _openQuickSwapSheet(
                      i,
                      expectedPlan: planSnapshot,
                      expectedTarget: planSnapshot.exercises[i],
                    ),
                    onChange: (updated) => _replaceExercise(
                      i,
                      updated,
                      announce: false,
                      expectedPlan: planSnapshot,
                      expectedTarget: planSnapshot.exercises[i],
                    ),
                    onDislike: () => _dislikeExercise(
                      i,
                      expectedPlan: planSnapshot,
                      expectedTarget: planSnapshot.exercises[i],
                    ),
                    onRemove: () => _removeExercise(
                      i,
                      expectedPlan: planSnapshot,
                      expectedTarget: planSnapshot.exercises[i],
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
    ];
    final editActions = <Widget>[
      _QuickPlanChip(
        label: '＋ 加动作',
        enabled: !_adjusting,
        onTap: _addExerciseFromLibrary,
      ),
      _QuickPlanChip(
        label: '一句话调整',
        enabled: !_adjusting,
        onTap: _showFreeTextAdjust,
      ),
    ];
    final rationale = <Widget>[
      if (_hasExercises) ...[
        // "为什么这样排" Rationale Card
        if (_plan.coachMessage.trim().isNotEmpty ||
            provenanceNotice != null) ...[
          if (panels == null) const SizedBox(height: 22),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: c.panel,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: c.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '为什么这样排',
                  style: TextStyle(
                    color: c.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                if (_plan.coachMessage.trim().isNotEmpty)
                  Semantics(
                    container: true,
                    liveRegion: true,
                    child: Text(
                      _plan.coachMessage,
                      style: TextStyle(
                        color: c.textSecondary,
                        fontSize: 13.5,
                        height: 1.55,
                      ),
                    ),
                  ),
                if (provenanceNotice != null) ...[
                  if (_plan.coachMessage.trim().isNotEmpty)
                    const SizedBox(height: 6),
                  Text(
                    provenanceNotice,
                    style: TextStyle(color: c.muted, fontSize: 12, height: 1.4),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    ];
    final adjustments = <Widget>[
      if (_hasExercises) ...[
        if (panels == null) ...rationale,
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _QuickPlanChip(
              label: '轻一点',
              enabled: !_adjusting,
              onTap: () => _adjust(type: 'reduce_intensity', rawText: '今天轻松一点'),
            ),
            if (shortenTarget != null)
              _QuickPlanChip(
                label: '只有 $shortenTarget 分钟',
                enabled: !_adjusting,
                onTap: () => _adjust(
                  type: 'shorten',
                  remainingMinutes: shortenTarget,
                  rawText: '临时只剩 $shortenTarget 分钟。',
                ),
              ),
            _QuickPlanChip(
              label: hasCardio
                  ? '取消有氧'
                  : _cardioExcludedByConstraint
                  ? '有氧已排除'
                  : '＋ 有氧',
              enabled: !_adjusting,
              muted: !hasCardio && _cardioExcludedByConstraint,
              onTap: _toggleCardio,
            ),
            if (panels == null) ...editActions,
          ],
        ),
      ],
    ];
    final start = Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
      child: StartTrainingButton(
        key: const ValueKey('plan_slide_start_button'),
        onStart: !_adjusting && _hasExercises ? _startWorkout : null,
      ),
    );
    return Scaffold(
      appBar: AppBar(
        backgroundColor: c.background,
        actions: [
          IconButton(
            tooltip: '保存为课程包',
            onPressed: (_adjusting || !_hasExercises)
                ? null
                : _saveAsCoursePack,
            icon: const Icon(Icons.bookmark_add_outlined, size: 22),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: panels != null,
        minimum: contentInset,
        child: panels == null
            ? ListView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                children: [...overview, ...timeline, ...adjustments],
              )
            : Center(
                child: SizedBox(
                  key: const ValueKey('plan_wide_layout'),
                  width: panels.width,
                  child: Column(
                    children: [
                      Expanded(
                        child: ListView(
                          key: const ValueKey('plan_scroll'),
                          padding: const EdgeInsets.only(top: 8, bottom: 26),
                          children: [
                            panels.layout(
                              context,
                              alignment: CrossAxisAlignment.start,
                              first: Padding(
                                padding: const EdgeInsets.fromLTRB(16, 4, 6, 0),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [...overview, ...adjustments],
                                ),
                              ),
                              second: Padding(
                                padding: const EdgeInsets.only(right: 16),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: rationale,
                                ),
                              ),
                            ),
                            const SizedBox(height: 28),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: Text(
                                '训练动作',
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                  color: c.text,
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            ...timeline,
                          ],
                        ),
                      ),
                      Divider(
                        height: 1,
                        color: c.line,
                        indent: 12,
                        endIndent: 12,
                      ),
                      panels.layout(
                        context,
                        alignment: CrossAxisAlignment.center,
                        first: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 8, 4, 14),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: editActions,
                          ),
                        ),
                        second: start,
                      ),
                    ],
                  ),
                ),
              ),
      ),
      bottomNavigationBar: panels == null
          ? SafeArea(minimum: contentInset, top: false, child: start)
          : null,
    );
  }

  Widget _buildEmptyState(AppPalette c, String? provenanceNotice) {
    final detail = _activeConstraint != null
        ? '在保护「$_activeConstraint」的前提下，结合当前训练时长、避开部位或已屏蔽动作，暂时没有可安全安排的动作。'
        : '结合当前关注部位、训练时长、避开部位或已屏蔽动作，暂时没有可安全安排的动作。';
    return Container(
      key: const ValueKey('plan_empty_state'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: c.panel,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: c.panelSoft,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                alignment: Alignment.center,
                child: Icon(Icons.shield_outlined, size: 20, color: c.accent),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '当前条件下暂无合适动作',
                  style: TextStyle(
                    color: c.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            detail,
            style: TextStyle(
              color: c.textSecondary,
              fontSize: 13.5,
              height: 1.55,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '建议返回调整训练偏好或时间，也可以从动作库手动挑选能安心完成的动作。',
            style: TextStyle(color: c.muted, fontSize: 12.5, height: 1.5),
          ),
          if (provenanceNotice != null) ...[
            const SizedBox(height: 8),
            Text(
              provenanceNotice,
              style: TextStyle(color: c.muted, fontSize: 12, height: 1.4),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('plan_empty_back_button'),
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text('返回调整训练偏好/时间'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            key: const ValueKey('plan_empty_add_exercise_button'),
            onPressed: _adjusting ? null : _addExerciseFromLibrary,
            child: const Text('从动作库手动添加动作'),
          ),
        ],
      ),
    );
  }

  Future<void> _replaceExerciseFromCatalog(
    int index,
    ExerciseCatalogEntry selected, {
    required WorkoutPlan expectedPlan,
    required WorkoutExercise expectedTarget,
  }) async {
    final initial = expectedPlan;
    final current = expectedTarget;
    if (!_matchesPlanTarget(index, initial, current)) return;
    if (await _isCardioSelectionBlocked(selected)) {
      if (!mounted || !_matchesPlanTarget(index, initial, current)) return;
      _showCardioExcludedNotice();
      return;
    }
    if (!mounted || !_matchesPlanTarget(index, initial, current)) return;
    final presets = await _store.loadExercisePresets();
    final capabilities = await _store.loadCapabilities();
    if (!mounted || !_matchesPlanTarget(index, initial, current)) return;
    final coreReplacement = _plan.trainingStyle == null
        ? null
        : deepCoreSwap(current, selected.slug);
    final replacement =
        coreReplacement ??
        buildExerciseFromCatalog(
          selected,
          preset: presets[selected.slug],
          capability: capabilities[selected.slug],
          fallbackSets: current.isCardio ? defaultStrengthSets : current.sets,
          itemId: current.itemId,
        );
    _replaceExercise(
      index,
      replacement,
      expectedPlan: initial,
      expectedTarget: current,
    );
  }

  void _replaceExercise(
    int index,
    WorkoutExercise replacement, {
    bool announce = true,
    required WorkoutPlan expectedPlan,
    required WorkoutExercise expectedTarget,
  }) {
    if (!_matchesPlanTarget(index, expectedPlan, expectedTarget)) return;
    final exercises = [..._plan.exercises];
    exercises[index] = replacement;
    _updatePlan(
      _plan.copyWith(
        exercises: exercises,
        estimatedMinutes: estimatePlanMinutes(exercises),
      ),
    );
    if (announce) {
      unawaited(_store.recordExerciseChoice(replacement.slug));
    } else if (!replacement.isCardio) {
      unawaited(
        _store.saveExercisePreset(
          slug: replacement.slug,
          loadKg: replacement.loadKg,
          sets: replacement.sets,
          restSeconds: replacement.restSeconds,
        ),
      );
    }
    if (!announce) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已换成 ${exerciseDisplayName(replacement.slug, fallbackName: replacement.name)}',
        ),
      ),
    );
  }

  Future<void> _dislikeExercise(
    int index, {
    required WorkoutPlan expectedPlan,
    required WorkoutExercise expectedTarget,
  }) async {
    if (!_isAccountSessionActive) return;
    if (_adjusting || _startingWorkout) {
      _showPlanBusyNotice();
      return;
    }
    final initial = expectedPlan;
    final target = expectedTarget;
    if (!_matchesPlanTarget(index, initial, target)) return;
    final prefs = await _store.setDislikedExercise(target.slug, true);
    final profile = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    final capabilities = await _store.loadCapabilities();
    final presets = await _store.loadExercisePresets();
    if (!mounted || !_matchesPlanTarget(index, initial, target)) return;
    final constraints = collectProfileConstraints(profile, memories);
    final exclude = {
      ..._plan.exercises.map((e) => e.slug),
      ...prefs.dislikedSlugs,
    };
    final replacement = const LocalWorkoutPlanner().pickReplacementExercise(
      plan: _plan,
      current: target,
      excludeSlugs: exclude,
      frequentSlugs: prefs.frequentSlugs,
      constraints: constraints,
      capabilities: capabilities,
      exercisePresets: presets,
      homeOnly: isHomeTrainingEnvironment(profile.defaultEnvironment),
      avoidRunning: hasAvoidRunningPreference(profile, memories),
    );
    final exercises = [..._plan.exercises];
    String message;
    if (replacement != null) {
      exercises[index] = replacement;
      _updatePlan(
        _plan.copyWith(
          exercises: exercises,
          estimatedMinutes: estimatePlanMinutes(exercises),
        ),
      );
      message =
          '已屏蔽 ${exerciseDisplayName(target.slug, fallbackName: target.name)}，已换为 ${exerciseDisplayName(replacement.slug, fallbackName: replacement.name)}';
    } else if (exercises.length > 1) {
      exercises.removeAt(index);
      _updatePlan(
        _plan.copyWith(
          exercises: exercises,
          estimatedMinutes: estimatePlanMinutes(exercises),
        ),
      );
      message =
          '已屏蔽 ${exerciseDisplayName(target.slug, fallbackName: target.name)}，已从今日计划移除';
    } else {
      message =
          '已屏蔽 ${exerciseDisplayName(target.slug, fallbackName: target.name)}，后续不再为你规划';
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  void _removeExercise(
    int index, {
    required WorkoutPlan expectedPlan,
    required WorkoutExercise expectedTarget,
  }) {
    if (!_matchesPlanTarget(index, expectedPlan, expectedTarget)) return;
    if (_plan.exercises.length <= 1) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('计划至少要保留一个动作')));
      return;
    }
    final removed = _plan.exercises[index];
    final exercises = [..._plan.exercises]..removeAt(index);
    _updatePlan(
      _plan.copyWith(
        exercises: exercises,
        estimatedMinutes: estimatePlanMinutes(exercises),
      ),
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已从计划中移除 ${exerciseDisplayName(removed.slug, fallbackName: removed.name)}',
        ),
      ),
    );
  }
}

class _QuickPlanChip extends StatelessWidget {
  const _QuickPlanChip({
    required this.label,
    required this.enabled,
    required this.onTap,
    this.muted = false,
  });

  final String label;
  final bool enabled;
  final VoidCallback onTap;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.panelSoft,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: EdgeInsets.symmetric(
            horizontal: MediaQuery.sizeOf(context).width < 315 ? 9 : 15,
            vertical: 10,
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Text(
              label,
              style: TextStyle(
                color: enabled && !muted ? c.textSecondary : c.muted,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TimelineExerciseRow extends StatelessWidget {
  const _TimelineExerciseRow({
    super.key,
    required this.panels,
    required this.index,
    required this.exercise,
    required this.showCoreCue,
    required this.estimatedMinutes,
    required this.store,
    required this.canOpenDetail,
    required this.canEdit,
    required this.onQuickSwap,
    required this.onChange,
    required this.onDislike,
    required this.onRemove,
  });

  final int index;
  final TrainingPanels? panels;
  final WorkoutExercise exercise;
  final bool showCoreCue;
  final int estimatedMinutes;
  final FitRelayStore store;
  final bool Function() canOpenDetail;
  final bool Function() canEdit;
  final VoidCallback onQuickSwap;
  final ValueChanged<WorkoutExercise> onChange;
  final VoidCallback onDislike;
  final VoidCallback onRemove;

  void _openDetail(BuildContext context) {
    // Block stale PlanScreen rows from opening detail after an account switch.
    if (!canOpenDetail()) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ExerciseDetailScreen(
          entry: resolveExerciseDetailEntry(exercise),
          store: store,
          closeLabel: '返回计划',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final displayName = exerciseDisplayName(
      exercise.slug,
      fallbackName: exercise.name,
    );
    final isCoreCue = showCoreCue && exercise.blockType == 'core';
    final spread = panels;
    final note = isCoreCue || spread != null
        ? exercise.cue.trim()
        : exercise.courseNote;
    final thumb = spread == null
        ? 48.0
        : (spread.left * .255).clamp(76.0, 124.0);
    final subtitle = exercise.isTimed
        ? [
            '${exercise.sets > 1 ? '${exercise.sets} 组 × ' : ''}${formatSetDuration(exercise.timedSeconds(exercise.initialReps))}',
            if (!exercise.isCardio && exercise.loadKg > 0)
              '${_formatWeight(exercise.loadKg)} kg',
            exercise.isCardio ? '稳态有氧' : '计时',
          ].join(' · ')
        : exercise.loadKg > 0
        ? '${exercise.sets} 组 × ${exercise.repsLabel} · ${_formatWeight(exercise.loadKg)} kg · 休 ${exercise.restSeconds} 秒'
        : '${exercise.sets} 组 × ${exercise.repsLabel} · 休 ${exercise.restSeconds} 秒';

    final photo = Semantics(
      button: true,
      label: '查看$displayName动作详情',
      child: Tooltip(
        message: '查看$displayName动作详情',
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: SizedBox(
            width: thumb,
            height: thumb,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: Colors.white, child: ExerciseCover(exercise)),
                Positioned.fill(
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(onTap: () => _openDetail(context)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // Keep the rest interval together at compact tablet widths. The
    // duration belongs next to the muscle when space for the dose is tight.
    final compact = spread != null && spread.right < 360;
    final duration = Text(
      '$estimatedMinutes′',
      style: TextStyle(
        color: c.muted,
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        fontFeatures: AppTextStyles.tabular,
      ),
    );
    final actions = <Widget>[
      if (!compact) duration,
      IconButton(
        tooltip: '调整$displayName',
        onPressed: () => _showExerciseMenu(context),
        icon: Icon(Icons.more_horiz_rounded, color: c.muted, size: 20),
      ),
    ];
    return Dismissible(
      key: ValueKey('swipe_${exercise.slug}_$index'),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) async {
        onQuickSwap();
        return false;
      },
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 18),
        decoration: BoxDecoration(
          color: c.accentSoft,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.swap_horiz_rounded, color: c.accent, size: 18),
            const SizedBox(width: 4),
            Text(
              '换动作',
              style: TextStyle(
                color: c.accent,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
      child: spread != null
          ? spread.layout(
              context,
              alignment: CrossAxisAlignment.center,
              key: ValueKey('plan_row_$index'),
              first: Padding(
                padding: const EdgeInsets.only(left: 16),
                child: Row(
                  children: [
                    SizedBox(
                      width: 32,
                      child: Text(
                        (index + 1).toString().padLeft(2, '0'),
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                          fontStyle: FontStyle.italic,
                          color: c.muted,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      ),
                    ),
                    photo,
                    const SizedBox(width: 14),
                    Expanded(
                      child: InkWell(
                        onTap: () => _showExerciseMenu(context),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                displayName,
                                style: TextStyle(
                                  color: c.text,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Wrap(
                                spacing: 10,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    exercise.primaryMuscle,
                                    style: TextStyle(
                                      color: c.textSecondary,
                                      fontSize: 13,
                                    ),
                                  ),
                                  if (compact) duration,
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              second: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => _showExerciseMenu(context),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                subtitle,
                                style: TextStyle(
                                  fontSize: compact ? 14 : 15,
                                  fontWeight: FontWeight.w700,
                                  color: c.text,
                                  fontFeatures: AppTextStyles.tabular,
                                ),
                              ),
                              if (note.isNotEmpty) ...[
                                const SizedBox(height: 6),
                                Text(
                                  note,
                                  style: TextStyle(
                                    color: c.textSecondary,
                                    height: 1.45,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                    SizedBox(width: compact ? 3 : 10),
                    if (spread.right >= 380)
                      IconButton(
                        tooltip: '替换$displayName',
                        onPressed: onQuickSwap,
                        icon: Icon(
                          Icons.swap_horiz_rounded,
                          size: 20,
                          color: c.muted,
                        ),
                      ),
                    ...actions,
                  ],
                ),
              ),
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                photo,
                const SizedBox(width: 14),
                Expanded(
                  child: InkWell(
                    onTap: () => _showExerciseMenu(context),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.text,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines:
                                MediaQuery.textScalerOf(context).scale(12.5) >
                                    18
                                ? 2
                                : 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.muted,
                              fontSize: 12.5,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                          if (note.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              note,
                              maxLines: isCoreCue ? 4 : 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: c.textSecondary,
                                fontSize: 12,
                                height: 1.35,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ...actions,
              ],
            ),
    );
  }

  void _showExerciseMenu(BuildContext context) {
    if (!canEdit()) return;
    final c = context.colors;
    final displayName = exerciseDisplayName(
      exercise.slug,
      fallbackName: exercise.name,
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Semantics(
                    button: true,
                    label: '查看$displayName动作详情',
                    child: Tooltip(
                      message: '查看$displayName动作详情',
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              ColoredBox(
                                color: Colors.white,
                                child: SizedBox.square(
                                  dimension: 48,
                                  child: ExerciseCover(exercise),
                                ),
                              ),
                              Positioned.fill(
                                child: Material(
                                  type: MaterialType.transparency,
                                  child: InkWell(
                                    onTap: () {
                                      Navigator.pop(sheetContext);
                                      _openDetail(context);
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '第 ${index + 1} 个动作',
                          style: TextStyle(
                            color: c.accent,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: c.text,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ListTile(
                leading: Icon(Icons.swap_horiz_rounded, color: c.textSecondary),
                title: const Text('替换动作'),
                subtitle: const Text('查看相近动作，也可从动作库选择'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(sheetContext);
                  onQuickSwap();
                },
              ),
              ListTile(
                leading: Icon(Icons.tune_rounded, color: c.textSecondary),
                title: Text(
                  exercise.isCardio
                      ? '调整时长'
                      : exercise.isTimed
                      ? '调整时长、重量或组数'
                      : '调整重量或组数',
                ),
                subtitle: Text(exercise.isCardio ? '只修改这个动作' : '会记住重量、组数和组间休息'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _openAdjustment(context, sheetContext),
              ),
              ListTile(
                leading: Icon(
                  Icons.play_circle_outline_rounded,
                  color: c.textSecondary,
                ),
                title: const Text('查看动作演示'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _openDetail(context);
                },
              ),
              ListTile(
                leading: Icon(Icons.block_rounded, color: c.danger),
                title: const Text('不喜欢此动作'),
                subtitle: const Text('后续不再规划，并立即换掉'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(sheetContext);
                  onDislike();
                },
              ),
              ListTile(
                leading: Icon(Icons.close_rounded, color: c.muted),
                title: const Text('从计划中移除'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _confirmRemove(context, sheetContext),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openAdjustment(
    BuildContext pageContext,
    BuildContext sheetContext,
  ) async {
    Navigator.pop(sheetContext);
    if (!canEdit()) return;
    final isCardio = exercise.isCardio;
    final isTimed = exercise.isTimed;
    var durationSeconds = isTimed
        ? exercise.timedSeconds(exercise.initialReps)
        : 0;
    var sets = exercise.sets;
    var load = exercise.loadKg;
    var step = load < 20 ? 2.5 : 5.0;
    var restSeconds = exercise.restSeconds.clamp(0, 600);
    final restOptions = restDurationOptions(restSeconds);
    final updated = await showModalBottomSheet<WorkoutExercise>(
      context: pageContext,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(22, 6, 22, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '调整${exerciseDisplayName(exercise.slug, fallbackName: exercise.name)}',
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (!isCardio) ...[
                  const SizedBox(height: 4),
                  Text(
                    '保存后会记住此动作的重量、组数和组间休息',
                    style: TextStyle(color: context.colors.muted, fontSize: 12),
                  ),
                ],
                const SizedBox(height: 16),
                if (!isCardio)
                  _AdjustmentRow(
                    label: '训练组数',
                    value: '$sets 组',
                    onMinus: () =>
                        setSheetState(() => sets = (sets - 1).clamp(1, 8)),
                    onPlus: () =>
                        setSheetState(() => sets = (sets + 1).clamp(1, 8)),
                  ),
                if (isTimed) ...[
                  if (!isCardio) const SizedBox(height: 10),
                  _AdjustmentRow(
                    label: isCardio ? '训练时长' : '目标时长',
                    value: formatSetDuration(durationSeconds),
                    onMinus: durationSeconds <= SetTimer.minTargetSeconds
                        ? null
                        : () => setSheetState(
                            () => durationSeconds = steppedSetDuration(
                              durationSeconds,
                              -1,
                            ),
                          ),
                    onPlus: durationSeconds >= SetTimer.maxTargetSeconds
                        ? null
                        : () => setSheetState(
                            () => durationSeconds = steppedSetDuration(
                              durationSeconds,
                              1,
                            ),
                          ),
                    onEdit: () async {
                      final picked = await showTargetDurationSheet(
                        context,
                        durationSeconds,
                      );
                      if (picked != null && context.mounted && canEdit()) {
                        setSheetState(() => durationSeconds = picked);
                      }
                    },
                  ),
                ],
                if (!isCardio) ...[
                  const SizedBox(height: 10),
                  _AdjustmentRow(
                    label: '建议重量',
                    value: '${_formatWeight(load)} kg',
                    onMinus: () =>
                        setSheetState(() => load = (load - step).clamp(0, 500)),
                    onPlus: () =>
                        setSheetState(() => load = (load + step).clamp(0, 500)),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [1.0, 2.5, 5.0].map((candidate) {
                      return ChoiceChip(
                        label: Text('步进 ${_formatWeight(candidate)} kg'),
                        selected: step == candidate,
                        onSelected: (_) =>
                            setSheetState(() => step = candidate),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '组间休息 · $restSeconds 秒',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: context.colors.text,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: restOptions.map((candidate) {
                      return ChoiceChip(
                        label: Text('$candidate秒'),
                        selected: restSeconds == candidate,
                        onSelected: (_) =>
                            setSheetState(() => restSeconds = candidate),
                      );
                    }).toList(),
                  ),
                ],
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    context,
                    isCardio
                        ? _applyCardioDuration(exercise, durationSeconds)
                        : isTimed
                        ? applyTimedStrengthAdjustment(
                            exercise,
                            sets: sets,
                            loadKg: load,
                            restSeconds: restSeconds,
                            durationSeconds: durationSeconds,
                          )
                        : exercise.copyWith(
                            sets: sets,
                            loadKg: load,
                            loadBasis: load > 0 ? 'user_input' : 'explore',
                            restSeconds: restSeconds,
                          ),
                  ),
                  child: const Text('保存调整'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (updated != null) onChange(updated);
  }

  Future<void> _confirmRemove(
    BuildContext pageContext,
    BuildContext sheetContext,
  ) async {
    Navigator.pop(sheetContext);
    if (!canEdit()) return;
    final confirmed = await showDialog<bool>(
      context: pageContext,
      builder: (context) => AlertDialog(
        title: Text(
          '移除${exerciseDisplayName(exercise.slug, fallbackName: exercise.name)}？',
        ),
        content: const Text('移除后，其余动作顺序会自动向前调整。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认移除'),
          ),
        ],
      ),
    );
    if (confirmed == true) onRemove();
  }
}

String _formatWeight(double value) =>
    value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);

class _AdjustmentRow extends StatelessWidget {
  const _AdjustmentRow({
    required this.label,
    required this.value,
    required this.onMinus,
    required this.onPlus,
    this.onEdit,
  });

  final String label;
  final String value;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;
  final VoidCallback? onEdit;

  @override
  Widget build(BuildContext context) {
    final title = Text(
      label,
      style: const TextStyle(fontWeight: FontWeight.w600),
    );
    final readout = Text(
      value,
      textAlign: TextAlign.center,
      style: const TextStyle(
        fontWeight: FontWeight.w800,
        fontFeatures: AppTextStyles.tabular,
      ),
    );
    final buttons = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: '减少$label',
          onPressed: onMinus,
          icon: const Icon(Icons.remove),
        ),
        Flexible(
          child: onEdit == null
              ? ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 72),
                  child: readout,
                )
              : TextButton.icon(
                  key: const ValueKey('plan_duration_picker_button'),
                  onPressed: onEdit,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(72, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                  icon: const Icon(Icons.edit_outlined, size: 15),
                  label: readout,
                ),
        ),
        IconButton(
          tooltip: '增加$label',
          onPressed: onPlus,
          icon: const Icon(Icons.add),
        ),
      ],
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: context.colors.panelSoft,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final large = MediaQuery.textScalerOf(context).scale(14) > 18;
          if (large ||
              constraints.maxWidth < 284 ||
              (onEdit != null && value.length > 6)) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                Align(alignment: Alignment.center, child: buttons),
              ],
            );
          }
          return Row(
            children: [
              title,
              const SizedBox(width: 8),
              Expanded(
                child: Align(alignment: Alignment.centerRight, child: buttons),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _FreeTextAdjustSheet extends StatefulWidget {
  const _FreeTextAdjustSheet();

  @override
  State<_FreeTextAdjustSheet> createState() => _FreeTextAdjustSheetState();
}

class _FreeTextAdjustSheetState extends State<_FreeTextAdjustSheet> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
    child: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '一句话调整计划',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              autofocus: true,
              maxLines: 2,
              textInputAction: TextInputAction.done,
              onSubmitted: (v) => Navigator.pop(context, v.trim()),
              decoration: const InputDecoration(
                hintText: '例如：今天太累轻一点 / 腿举被占了 / 只剩 25 分钟',
              ),
            ),
            const SizedBox(height: 14),
            FilledButton(
              onPressed: () => Navigator.pop(context, _controller.text.trim()),
              child: const Text('应用调整'),
            ),
          ],
        ),
      ),
    ),
  );
}
