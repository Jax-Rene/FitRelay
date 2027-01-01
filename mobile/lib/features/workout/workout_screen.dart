import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/exercise_catalog.dart';
import '../../models/exercise_preset.dart';
import '../../models/set_timer.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_record.dart';
import '../../services/account_preferences.dart';
import '../../services/active_workout_coordinator.dart';
import '../../services/api_client.dart';
import '../../services/deep_core.dart';
import '../../services/device_service.dart';
import '../../services/local_planner.dart';
import '../../services/live_adjustment.dart';
import '../../services/local_store.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/adjustment_scrubber.dart';
import '../../widgets/exercise_cover.dart';
import '../../widgets/instrument_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/voice_record_sheet.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../summary/summary_screen.dart';

part 'duration_sheet.dart';
part 'set_timer_controls.dart';

/// A course pack or a new plan must never overwrite an active set's only
/// recovery snapshot. Both start paths return here before counting a new use.
Future<bool> offerExistingWorkout(
  BuildContext context,
  FitRelayStore store,
  ApiClient? client,
) async {
  final epoch = AccountPreferences.currentEpoch;
  final coordinator = ActiveWorkoutCoordinator.instance;
  final current =
      coordinator.minimizedSession ?? await store.loadActiveSession();
  if (!context.mounted ||
      epoch != AccountPreferences.currentEpoch ||
      ModalRoute.isCurrentOf(context) == false ||
      coordinator.isWorkoutScreenOpen) {
    return true;
  }
  if (current == null || current.plan.exercises.isEmpty) return false;
  final resume = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('还有一场训练未结束'),
      content: Text(
        '「${current.plan.title}」已完成 ${current.completedSets} 组。请先结束这场训练，进度不会被覆盖。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('返回'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('继续已有训练'),
        ),
      ],
    ),
  );
  if (resume != true ||
      !context.mounted ||
      epoch != AccountPreferences.currentEpoch ||
      coordinator.isWorkoutScreenOpen) {
    return true;
  }
  final latest =
      coordinator.minimizedSession ?? await store.loadActiveSession();
  if (latest == null ||
      latest.sessionId != current.sessionId ||
      !context.mounted ||
      epoch != AccountPreferences.currentEpoch ||
      ModalRoute.isCurrentOf(context) == false) {
    return true;
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => WorkoutScreen(
        plan: latest.plan,
        resumeSession: latest,
        store: store,
        apiClient: client,
      ),
    ),
  );
  return true;
}

/// Direction B ("专注教练" Focus Coach) Workout Screen:
/// - B3 Single-Set Focus: giant tabular weight & reps, 56dp long-press-repeat steppers,
///   direct numeric input on tap, 84dp green ✓ complete button, swipe left/right across exercises.
/// - B4 Full-Screen Rest Countdown (owned by screen state, NEVER lost on swipe-down!):
///   224dp smooth ring, tap-anywhere to skip, ±15s + quick presets, next-set preview,
///   swipe-down collapses into a live bottom rest pill instead of cancelling.
/// - System Back / Top-left ⌄ minimizes into the persistent Mini-Bar above the bottom tabs
///   while keeping elapsed timer, rest countdown, and Android ongoing notification alive.
class WorkoutScreen extends StatefulWidget {
  const WorkoutScreen({
    super.key,
    required this.plan,
    this.resumeSession,
    this.store,
    this.apiClient,
    this.voiceInputService,
    @visibleForTesting this.now,
  });

  final WorkoutPlan plan;
  final ActiveWorkoutSession? resumeSession;
  final FitRelayStore? store;
  final ApiClient? apiClient;
  final VoiceInputService? voiceInputService;
  @visibleForTesting
  final DateTime Function()? now;

  @override
  State<WorkoutScreen> createState() => _WorkoutScreenState();
}

typedef _SwapState = ({int version, int request, int epoch});

class _WorkoutScreenState extends State<WorkoutScreen>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  static const _soundChannel = MethodChannel(
    'ai.suilian.suilian_ai/rest_timer',
  );
  static const Duration _primaryActionCooldown = Duration(milliseconds: 300);
  static const Duration _restReadyBannerDuration = Duration(seconds: 3);

  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late final ApiClient _apiClient =
      widget.apiClient ?? ApiClient(store: _store);
  late final VoiceInputService _voiceInputService =
      widget.voiceInputService ?? const MethodChannelVoiceInputService();

  late final int _accountEpoch;
  late String _sessionId;
  late WorkoutPlan _plan;
  late List<WorkoutExercise> _exercises;
  late int _exerciseIndex;
  late Map<int, int> _setIndexByExercise;
  late Map<int, double> _loadByExercise;
  late Map<int, int> _repsByExercise;
  late Map<int, int> _restByExercise;
  late List<CompletedSetLog> _completedSetLogs;
  late Map<int, int> _completedSetsBySlot;
  late Map<int, int> _lastLogIndexBySlot;
  late Set<int> _skippedIndices;
  // Preserve explicit cardio classification for logs whose slot is later replaced.
  final Set<String> _explicitCardioSlugs = {};
  late final DateTime _startedAt;
  Map<String, ExerciseCapability> _capabilities = const {};

  SetEffort? _selectedEffort;
  double _weightStep = 2.5;
  Timer? _elapsedTimer;
  int _elapsedSeconds = 0;
  bool _finishing = false;
  bool _requestingFinish = false;
  bool _minimizing = false;
  bool _adjusting = false;
  bool _openingQuickSwap = false;
  Timer? _primaryActionTimer;
  int _stateVersion = 0;
  int _adjustmentRequestId = 0;
  bool _allowPop = false;
  bool _hasWorkoutSession = false;
  String? _focusBannerText;
  bool _focusBannerIsRestReady = false;
  int _focusBannerRevision = 0;
  Timer? _focusBannerTimer;
  String? _setReaction;

  // Screen-owned rest timer state (survives collapse, background, and notification actions!)
  bool _restActive = false;
  bool _restFullScreen = false;
  int _restRemainingSeconds = 0;
  int _restTotalSeconds = 75;
  int _restConfiguredSeconds = 75;
  int? _restEndsAtMs;
  bool _restCustomized = false;
  bool _tickSoundEnabled = true;
  bool _tickSoundTouched = false;
  int _restRunId = 0;
  int _restAnchorRemainingSeconds = 0;
  Timer? _restTimer;
  StreamSubscription<String>? _notifActionSub;

  late final AnimationController _arcController;

  DateTime _now() => widget.now?.call() ?? clock.now();
  int get _nowMs => _now().millisecondsSinceEpoch;
  Timer? _workTick;
  SetTimer? _setTimer;
  bool _confirmingTimer = false;

  SetTimer get _currentTimer =>
      _setTimer ??
      SetTimer(
        itemId: _exercise.itemId!.trim(),
        setIndex: _currentSetIndex,
        targetSeconds: _exercise.timedSeconds(_currentReps),
      );

  int get _completedTimedSeconds =>
      _lastLoggedSetForSlot(_exerciseIndex)?.durationSeconds ??
      _exercise.timedSeconds(_currentReps);

  String get _timedLabel => formatSetDuration(
    _isCurrentSlotCompleted
        ? _completedTimedSeconds
        : _currentTimer.targetSeconds,
  );

  String? get _timedNotification {
    if (!_exercise.isTimed) return null;
    final timer = _setTimer;
    if (timer == null || timer.isRunning) return '目标 $_timedLabel';
    if (timer.isDoneAt(_nowMs)) return '待记录 · $_timedLabel';
    return '剩余 ${formatSetDuration(timer.remainingSecondsAt(_nowMs))}';
  }

  String? get _timedStatus {
    final timer = _setTimer;
    if (timer == null || timer.isRunning) return null;
    return timer.isDoneAt(_nowMs) ? '目标达成' : '计时暂停';
  }

  bool get _isCurrentAccount =>
      AccountPreferences.currentEpoch == _accountEpoch;

  WorkoutExercise get _exercise => _exercises[_exerciseIndex];

  String get _exerciseDisplayName =>
      exerciseDisplayName(_exercise.slug, fallbackName: _exercise.name);

  int get _currentSetIndex => _nextSetIndexForSlot(_exerciseIndex);
  double get _currentLoad =>
      _loadByExercise[_exerciseIndex] ?? _exercise.loadKg;
  int get _currentReps =>
      _repsByExercise[_exerciseIndex] ?? _exercise.initialReps;
  int get _currentRest =>
      _restByExercise[_exerciseIndex] ?? _exercise.restSeconds;

  int get _completedSets => _completedSetLogs.length;

  int get _totalPlannedSets =>
      _exercises.fold<int>(0, (sum, item) => sum + item.sets);

  int get _remainingPlannedSets {
    var remaining = 0;
    for (var i = 0; i < _exercises.length; i++) {
      final left = _exercises[i].sets - _completedSetsForSlot(i);
      if (left > 0) remaining += left;
    }
    return remaining;
  }

  bool get _isCurrentSlotCompleted =>
      _exercises.isNotEmpty && _isSlotCompleted(_exerciseIndex);

  bool get _isFinalSetOfWorkout {
    if (_exercises.isEmpty || _isCurrentSlotCompleted) return false;
    final isLastSet = _currentSetIndex >= _exercise.sets;
    return isLastSet && _nextPendingExerciseIndex() == null;
  }

  Map<String, int> get _completedSetsByExercise {
    final map = <String, int>{};
    for (final log in _completedSetLogs) {
      map.update(log.exerciseSlug, (count) => count + 1, ifAbsent: () => 1);
    }
    return map;
  }

  double get _restProgress => _restTotalSeconds <= 0
      ? 1.0
      : (1.0 - _restRemainingSeconds / _restTotalSeconds).clamp(0.0, 1.0);

  @override
  void initState() {
    super.initState();
    // Pin the account epoch at mount so a stale workout screen never writes to
    // or clears a subsequent account's data, notifications, or coordinator.
    _accountEpoch = AccountPreferences.currentEpoch;
    _arcController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    WidgetsBinding.instance.addObserver(this);

    final resume = widget.resumeSession;
    if (resume != null && resume.plan.exercises.isNotEmpty) {
      _sessionId = resume.sessionId;
      _plan = resume.plan;
      _exercises = ensureUniqueWorkoutItemIds(resume.plan.exercises);
      _exerciseIndex = resume.currentExerciseIndex.clamp(
        0,
        _exercises.length - 1,
      );
      _setIndexByExercise = Map<int, int>.from(resume.perExerciseSetIndex);
      _loadByExercise = Map<int, double>.from(resume.perExerciseLoadKg);
      _repsByExercise = Map<int, int>.from(resume.perExerciseReps);
      _restByExercise = Map<int, int>.from(resume.perExerciseRestSeconds);
      _completedSetLogs = [...resume.completedSetLogs];
      _explicitCardioSlugs.addAll(resume.customCardioSlugs);
      final savedCounts = resume.completedSetsBySlot;
      _completedSetsBySlot = savedCounts != null
          ? Map<int, int>.from(savedCounts)
          : reconstructLegacyCompletedSets(
              exercises: _exercises,
              logs: _completedSetLogs,
              setIndexByExercise: _setIndexByExercise,
              currentExerciseIndex: _exerciseIndex,
            );
      _lastLogIndexBySlot = resume.lastLogIndexBySlot != null
          ? Map<int, int>.from(resume.lastLogIndexBySlot!)
          : <int, int>{};
      _skippedIndices = resume.skippedExerciseIndices
          .where((idx) => idx >= 0 && idx < _exercises.length)
          .toSet();
      _normalizeSlotProgressState();
      _startedAt = DateTime.fromMillisecondsSinceEpoch(resume.startedAtMs);
      _restEndsAtMs = resume.restEndsAtMs;
    } else {
      final now = _now();
      _sessionId = 'sess_${now.millisecondsSinceEpoch}';
      _plan = widget.plan;
      _exercises = ensureUniqueWorkoutItemIds(widget.plan.exercises);
      _exerciseIndex = 0;
      _setIndexByExercise = {for (var i = 0; i < _exercises.length; i++) i: 1};
      _loadByExercise = {
        for (var i = 0; i < _exercises.length; i++) i: _exercises[i].loadKg,
      };
      _repsByExercise = {
        for (var i = 0; i < _exercises.length; i++)
          i: _exercises[i].initialReps,
      };
      _restByExercise = {
        for (var i = 0; i < _exercises.length; i++)
          i: _exercises[i].restSeconds,
      };
      _completedSetLogs = [];
      _completedSetsBySlot = {};
      _lastLogIndexBySlot = {};
      _skippedIndices = {};
      _startedAt = now;
    }

    if (_exercises.isEmpty) {
      _allowPop = true;
      return;
    }
    for (final ex in _exercises) {
      if (ex.isCardio) _explicitCardioSlugs.add(ex.slug);
    }

    // Only reuse coordinator rest total if it belongs to the same minimized session.
    final matchingMinimizedRestTotal =
        resume != null &&
            ActiveWorkoutCoordinator.instance.minimizedSession?.sessionId ==
                resume.sessionId
        ? ActiveWorkoutCoordinator.instance.restTotalSeconds
        : null;

    final saved = resume?.setTimer;
    if (saved != null &&
        resume!.currentExerciseIndex == _exerciseIndex &&
        _exercise.isTimed &&
        !_isCurrentSlotCompleted &&
        saved.itemId == _exercise.itemId?.trim() &&
        saved.setIndex == _currentSetIndex &&
        saved.targetSeconds == _currentTimer.targetSeconds) {
      // A wall-clock correction must not discard time saved before a pause.
      // Re-anchor running timers instead of scheduling a far-future alarm.
      final now = _nowMs;
      _setTimer = saved.isRunning && saved.startedAtMs! > now
          ? saved.pause(now).start(now)
          : saved.isDoneAt(now)
          ? saved.pause(now)
          : saved;
      _restEndsAtMs = null;
      _scheduleSetTick();
    }
    _hasWorkoutSession = true;
    unawaited(DeviceService.setWakelock(true));
    ActiveWorkoutCoordinator.instance.markWorkoutOpened();
    unawaited(
      ActiveWorkoutCoordinator.instance.requestNotificationPermission(),
    );

    _weightStep = _currentLoad >= 20 ? 5.0 : 2.5;
    _elapsedSeconds = _now().difference(_startedAt).inSeconds.clamp(0, 86400);
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || !_isCurrentAccount || _finishing || _minimizing) {
        timer.cancel();
        return;
      }
      setState(() {
        _elapsedSeconds = _now()
            .difference(_startedAt)
            .inSeconds
            .clamp(0, 86400);
      });
    });

    _notifActionSub = ActiveWorkoutCoordinator.instance.notificationActions
        .listen((action) {
          if (!mounted || !_isCurrentAccount || _finishing || _minimizing) {
            return;
          }
          if (action == 'add_15s' && _restActive) {
            _adjustRestBy(15);
          } else if (action == 'skip_rest' && _restActive) {
            _skipRest();
          }
        });

    unawaited(_loadInitialMeta());

    final resumedRestEndsAtMs = _restEndsAtMs;
    _restEndsAtMs = null;
    if (resumedRestEndsAtMs != null && !_isCurrentSlotCompleted) {
      final nowMs = _now().millisecondsSinceEpoch;
      final remainingMs = resumedRestEndsAtMs - nowMs;
      if (remainingMs > 0) {
        final clampedMs = remainingMs.clamp(1, 600 * 1000);
        final remaining = (clampedMs / 1000).ceil().clamp(1, 600);
        final alignedEndsAtMs = nowMs + clampedMs;
        final total =
            (matchingMinimizedRestTotal ?? math.max(_currentRest, remaining))
                .clamp(remaining, 600);
        final remainderMs = clampedMs % 1000;
        _startRest(
          seconds: remaining,
          totalSeconds: total,
          endsAtMs: alignedEndsAtMs,
          initialDelayMs: remainderMs == 0 ? 1000 : remainderMs,
          fullScreen: true,
          fromInit: true,
        );
      } else {
        // Persist cleaned session so expired rest timestamps do not linger on restart.
        unawaited(_persistSession());
        _syncNotification();
      }
    } else {
      unawaited(_persistSession());
      _syncNotification();
    }
  }

  Future<void> _loadInitialMeta() async {
    final results = await Future.wait([
      _store.loadCapabilities(),
      _store.loadRestTickSoundEnabled(),
    ]);
    if (!mounted || !_isCurrentAccount || _finishing || _minimizing) return;
    setState(() {
      _capabilities = results[0] as Map<String, ExerciseCapability>;
      if (!_tickSoundTouched) {
        _tickSoundEnabled = results[1] as bool;
      }
    });
  }

  ActiveWorkoutSession _snapshotSession() => ActiveWorkoutSession(
    sessionId: _sessionId,
    plan: _plan.copyWith(exercises: _exercises),
    startedAtMs: _startedAt.millisecondsSinceEpoch,
    currentExerciseIndex: _exerciseIndex,
    perExerciseSetIndex: Map<int, int>.from(_setIndexByExercise),
    completedSetsBySlot: Map<int, int>.from(_completedSetsBySlot),
    lastLogIndexBySlot: Map<int, int>.from(_lastLogIndexBySlot),
    perExerciseLoadKg: Map<int, double>.from(_loadByExercise),
    perExerciseReps: Map<int, int>.from(_repsByExercise),
    perExerciseRestSeconds: Map<int, int>.from(_restByExercise),
    completedSetLogs: List<CompletedSetLog>.from(_completedSetLogs),
    skippedExerciseIndices: _skippedIndices.toList(),
    restEndsAtMs: _restActive ? _restEndsAtMs : null,
    setTimer: _setTimer,
    customCardioSlugs: {
      for (final log in _completedSetLogs)
        if (_explicitCardioSlugs.contains(log.exerciseSlug) &&
            !isCardioExercise(log.exerciseSlug))
          log.exerciseSlug,
    },
    updatedAtMs: _nowMs,
  );

  Future<void> _persistSession() {
    if (_finishing || _minimizing || !_isCurrentAccount) return Future.value();
    return _store.saveActiveSession(_snapshotSession());
  }

  void _syncNotification() {
    if (_finishing || _minimizing || !_isCurrentAccount) return;
    unawaited(
      ActiveWorkoutCoordinator.instance.syncNotification(
        exerciseName: _exerciseDisplayName,
        currentSet: _currentSetIndex,
        totalSets: _exercise.sets,
        loadKg: _currentLoad,
        reps: _currentReps,
        startedAtMs: _startedAt.millisecondsSinceEpoch,
        restEndsAtMs: _restActive ? _restEndsAtMs : null,
        setEndsAtMs: _setTimer?.endsAtMs,
        timedLabel: _timedNotification,
        timedStatus: _timedStatus,
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed ||
        !mounted ||
        !_isCurrentAccount ||
        _finishing ||
        _minimizing) {
      return;
    }
    if (_setTimer?.isRunning == true) _tickSet();
    if (_restActive && _restEndsAtMs != null) {
      final remainingMs = _wallRemainingMs();
      if (remainingMs <= 0) {
        _completeRest();
        return;
      }
      final wallRemaining = (remainingMs / 1000).ceil().clamp(1, 600);
      if (wallRemaining < _restRemainingSeconds) {
        final runId = ++_restRunId;
        setState(() => _restRemainingSeconds = wallRemaining);
        _animateRestArc();
        final remainderMs = remainingMs % 1000;
        _scheduleRestTimer(
          anchorRemainingSeconds: wallRemaining,
          runId: runId,
          initialDelayMs: remainderMs == 0 ? 1000 : remainderMs,
        );
      }
    }
    // Re-sync after returning from background or OS notification permission prompts.
    _syncNotification();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notifActionSub?.cancel();
    _workTick?.cancel();
    _elapsedTimer?.cancel();
    _restRunId++;
    _cancelRestTimer();
    _focusBannerTimer?.cancel();
    _resetPrimaryActionCooldown();
    _arcController.dispose();
    if (_hasWorkoutSession) {
      if (_isCurrentAccount ||
          !ActiveWorkoutCoordinator.instance.isWorkoutScreenOpen) {
        unawaited(DeviceService.setWakelock(false));
      }
      if (!_finishing && !_minimizing && _isCurrentAccount) {
        ActiveWorkoutCoordinator.instance.clearWorkout();
      }
    }
    super.dispose();
  }

  // --- Rest Timer Engine (owned by screen state, never lost on swipe-down!) ---

  int _wallRemainingMs() {
    final endsAt = _restEndsAtMs;
    if (endsAt == null) return 0;
    return endsAt - _now().millisecondsSinceEpoch;
  }

  int _wallRemainingSeconds() {
    final ms = _wallRemainingMs();
    if (ms <= 0) return 0;
    return (ms / 1000).ceil();
  }

  int _syncedCurrentRestRemaining() {
    if (!_restActive) return 0;
    if (_restEndsAtMs == null) return _restRemainingSeconds;
    final wall = _wallRemainingSeconds();
    if (wall <= 0) return 0;
    return math.min(_restRemainingSeconds, wall).clamp(1, 600);
  }

  bool _canHandleRestCallback(int runId) =>
      mounted &&
      _isCurrentAccount &&
      !_finishing &&
      !_minimizing &&
      _restActive &&
      runId == _restRunId;

  void _cancelRestTimer() {
    _restTimer?.cancel();
    _restTimer = null;
  }

  void _resetRestState() {
    _restRunId++;
    _cancelRestTimer();
    _arcController.stop();
    _restActive = false;
    _restFullScreen = false;
    _restRemainingSeconds = 0;
    _restAnchorRemainingSeconds = 0;
    _restEndsAtMs = null;
  }

  void _reanchorRestTimer({
    required int anchorRemainingSeconds,
    required int runId,
  }) {
    final remainingMs = _wallRemainingMs();
    if (remainingMs <= 0) {
      _completeRest(expectedRunId: runId);
      return;
    }
    final remainderMs = remainingMs % 1000;
    _scheduleRestTimer(
      anchorRemainingSeconds: anchorRemainingSeconds,
      runId: runId,
      initialDelayMs: remainderMs == 0 ? 1000 : remainderMs,
    );
  }

  void _scheduleRestTimer({
    required int anchorRemainingSeconds,
    required int runId,
    int initialDelayMs = 1000,
  }) {
    _cancelRestTimer();
    _restAnchorRemainingSeconds = anchorRemainingSeconds;
    final clampedDelay = initialDelayMs.clamp(1, 1000);
    if (clampedDelay < 1000) {
      // Align resumed timers to the target-time second boundary before ticking periodically.
      _restTimer = Timer(Duration(milliseconds: clampedDelay), () {
        if (!_canHandleRestCallback(runId)) return;
        final wallRemaining = _wallRemainingSeconds();
        final nextRemaining = math.min(
          anchorRemainingSeconds - 1,
          wallRemaining,
        );
        if (nextRemaining <= 0) {
          _completeRest(expectedRunId: runId);
          return;
        }
        _applyRestCountdownTick(nextRemaining);
        if (!_canHandleRestCallback(runId)) return;
        if (wallRemaining < anchorRemainingSeconds - 1) {
          _reanchorRestTimer(
            anchorRemainingSeconds: nextRemaining,
            runId: runId,
          );
          return;
        }
        _scheduleRestTimer(anchorRemainingSeconds: nextRemaining, runId: runId);
      });
      return;
    }
    _restTimer = Timer.periodic(
      const Duration(seconds: 1),
      (timer) => _onRestTick(timer, runId),
    );
  }

  void _startRest({
    required int seconds,
    int? totalSeconds,
    int? endsAtMs,
    int initialDelayMs = 1000,
    bool fullScreen = true,
    bool fromInit = false,
  }) {
    if (!mounted || !_isCurrentAccount || _finishing || _minimizing) return;
    final clamped = seconds.clamp(1, 600);
    final total = (totalSeconds ?? clamped).clamp(clamped, 600);
    final end = endsAtMs ?? (_now().millisecondsSinceEpoch + clamped * 1000);
    final runId = ++_restRunId;
    _cancelRestTimer();
    _arcController.stop();

    void applyState() {
      _restActive = true;
      _restFullScreen = fullScreen;
      _restRemainingSeconds = clamped;
      _restTotalSeconds = total;
      _restConfiguredSeconds = _currentRest.clamp(1, 600);
      _restEndsAtMs = end;
      _restCustomized = false;
      if (_focusBannerIsRestReady) {
        _clearFocusBanner();
      }
    }

    if (fromInit) {
      applyState();
    } else {
      setState(applyState);
    }
    _arcController.value = _restProgress;
    _scheduleRestTimer(
      anchorRemainingSeconds: clamped,
      runId: runId,
      initialDelayMs: initialDelayMs,
    );
    unawaited(_persistSession());
    _syncNotification();
  }

  void _onRestTick(Timer timer, int runId) {
    if (!_canHandleRestCallback(runId)) {
      timer.cancel();
      return;
    }
    // Combine target-time wall remaining with timer.tick so real devices stay
    // drift-free while Flutter FakeAsync widget tests still advance cleanly.
    final tickRemaining = _restAnchorRemainingSeconds - timer.tick;
    final wallRemaining = _wallRemainingSeconds();
    final nextRemaining = math.min(tickRemaining, wallRemaining);
    if (nextRemaining <= 0) {
      _completeRest(expectedRunId: runId);
      return;
    }
    if (nextRemaining == _restRemainingSeconds) return;
    _applyRestCountdownTick(nextRemaining);
    if (wallRemaining < tickRemaining && _canHandleRestCallback(runId)) {
      // Re-anchor to the target-time boundary after catching up from drift or stall.
      _reanchorRestTimer(anchorRemainingSeconds: nextRemaining, runId: runId);
    }
  }

  void _applyRestCountdownTick(int nextRemaining) {
    setState(() => _restRemainingSeconds = nextRemaining);
    _animateRestArc();
    final isFinal = nextRemaining <= 3;
    if (_tickSoundEnabled) {
      unawaited(
        _playTickSound(isTock: nextRemaining.isEven, isFinalCountdown: isFinal),
      );
    }
    if (isFinal) {
      AppHaptics.selection();
    }
  }

  void _animateRestArc() {
    if (!mounted) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _arcController.stop();
      _arcController.value = _restProgress;
    } else {
      _arcController.animateTo(_restProgress, curve: Curves.easeOutCubic);
    }
  }

  void _completeRest({int? expectedRunId}) {
    if (expectedRunId != null && expectedRunId != _restRunId) return;
    if (!mounted ||
        !_isCurrentAccount ||
        !_restActive ||
        _finishing ||
        _minimizing) {
      _cancelRestTimer();
      return;
    }
    final deadline = _restEndsAtMs;
    final readyText = _isCurrentSlotCompleted
        ? '休息结束 · 准备继续'
        : '第 $_currentSetIndex 组 · 开始';
    // Protect newly revealed set actions against late skip taps, even with reduced motion.
    _recordPrimaryActionAccepted();
    setState(() {
      _resetRestState();
      _setReaction = null;
      _focusBannerText = readyText;
      _focusBannerIsRestReady = true;
      _focusBannerRevision++;
    });
    _arcController.value = 1.0;
    _scheduleFocusBannerClear(_restReadyBannerDuration);
    unawaited(AppHaptics.restDone());
    unawaited(_playCompletionSound(deadline));
    unawaited(_persistSession());
    _syncNotification();
  }

  void _skipRest() {
    if (!mounted ||
        !_isCurrentAccount ||
        !_restActive ||
        _finishing ||
        _minimizing) {
      return;
    }
    _recordPrimaryActionAccepted();
    AppHaptics.selection();
    setState(_resetRestState);
    unawaited(_persistSession());
    _syncNotification();
  }

  void _collapseRestToMiniBar() {
    if (!mounted ||
        !_isCurrentAccount ||
        !_restActive ||
        !_restFullScreen ||
        _finishing ||
        _minimizing) {
      return;
    }
    AppHaptics.selection();
    setState(() => _restFullScreen = false);
  }

  void _adjustRestBy(int delta) {
    if (!mounted ||
        !_isCurrentAccount ||
        !_restActive ||
        _finishing ||
        _minimizing) {
      return;
    }
    final currentRemaining = _syncedCurrentRestRemaining();
    if (currentRemaining <= 0) {
      _completeRest();
      return;
    }
    AppHaptics.selection();
    final nextConfigured = (_restConfiguredSeconds + delta).clamp(1, 600);
    final nextRemaining = (currentRemaining + delta).clamp(1, 600);
    final nextTotal = math
        .max(_restTotalSeconds + delta, nextRemaining)
        .clamp(1, 600);
    final nextEndsAt = _now().millisecondsSinceEpoch + nextRemaining * 1000;
    final runId = ++_restRunId;
    setState(() {
      _restConfiguredSeconds = nextConfigured;
      _restRemainingSeconds = nextRemaining;
      _restTotalSeconds = nextTotal;
      _restEndsAtMs = nextEndsAt;
      _restCustomized = true;
    });
    _animateRestArc();
    _scheduleRestTimer(anchorRemainingSeconds: nextRemaining, runId: runId);
    _updateExerciseRestSeconds(nextConfigured, persist: false);
    unawaited(_persistSession());
    _syncNotification();
  }

  void _selectRestPreset(int seconds) {
    if (!mounted ||
        !_isCurrentAccount ||
        !_restActive ||
        _finishing ||
        _minimizing) {
      return;
    }
    AppHaptics.selection();
    final clamped = seconds.clamp(1, 600);
    final nextEndsAt = _now().millisecondsSinceEpoch + clamped * 1000;
    final runId = ++_restRunId;
    setState(() {
      _restConfiguredSeconds = clamped;
      _restTotalSeconds = clamped;
      _restRemainingSeconds = clamped;
      _restEndsAtMs = nextEndsAt;
      _restCustomized = true;
    });
    _animateRestArc();
    _scheduleRestTimer(anchorRemainingSeconds: clamped, runId: runId);
    _updateExerciseRestSeconds(clamped, persist: false);
    unawaited(_persistSession());
    _syncNotification();
  }

  Future<void> _toggleTickSound() async {
    if (!mounted || !_isCurrentAccount || _finishing || _minimizing) return;
    AppHaptics.selection();
    final next = !_tickSoundEnabled;
    _tickSoundTouched = true;
    setState(() => _tickSoundEnabled = next);
    if (next) {
      unawaited(
        _playTickSound(
          isTock: _restRemainingSeconds.isEven,
          isFinalCountdown: false,
        ),
      );
    }
    await _store.saveRestTickSoundEnabled(next);
  }

  Future<void> _playTickSound({
    required bool isTock,
    required bool isFinalCountdown,
  }) async {
    try {
      await _soundChannel.invokeMethod<void>('playTickSound', {
        'isTock': isTock,
        'isFinalCountdown': isFinalCountdown,
      });
    } on MissingPluginException {
      await SystemSound.play(SystemSoundType.click);
    } on PlatformException {
      await SystemSound.play(SystemSoundType.click);
    }
  }

  Future<void> _playCompletionSound(int? deadline) async {
    try {
      await _soundChannel.invokeMethod<void>('playCompletionSound', {
        'deadline_ms': deadline,
      });
    } on MissingPluginException {
      await SystemSound.play(SystemSoundType.click);
    } on PlatformException {
      await SystemSound.play(SystemSoundType.click);
    }
  }

  // --- Timed work. A single clock also drives the minimized bar and notification. ---
  bool get _canTime =>
      mounted &&
      _isCurrentAccount &&
      !_finishing &&
      !_minimizing &&
      !_adjusting &&
      !_requestingFinish &&
      !_confirmingTimer &&
      _exercise.isTimed &&
      !_isCurrentSlotCompleted;

  void _scheduleSetTick() {
    _workTick?.cancel();
    final timer = _setTimer;
    if (timer == null || !timer.isRunning) return;
    final ms = timer.targetMs - timer.elapsedMsAt(_nowMs);
    // Align to the next displayed second, including fractional pause/resume.
    _workTick = Timer(
      Duration(milliseconds: ms <= 0 ? 0 : (ms - 1) % 1000 + 1),
      _tickSet,
    );
  }

  void _tickSet() {
    final timer = _setTimer;
    if (!mounted ||
        !_isCurrentAccount ||
        _finishing ||
        _minimizing ||
        timer == null ||
        !timer.isRunning) {
      return;
    }
    if (!timer.isDoneAt(_nowMs)) {
      setState(() {});
      _scheduleSetTick();
      return;
    }
    _settleSet(timer, _nowMs);
  }

  void _settleSet(SetTimer timer, int now) {
    _recordPrimaryActionAccepted();
    unawaited(AppHaptics.restDone());
    unawaited(_playCompletionSound(timer.endsAtMs));
    _updateTimer(timer.pause(now));
  }

  void _updateTimer(SetTimer? next) {
    setState(() {
      _markStateMutated();
      _setTimer = next;
      if (_restActive) _resetRestState();
      _clearFocusBanner();
    });
    _scheduleSetTick();
    unawaited(_persistSession());
    _syncNotification();
  }

  void _toggleTimer() {
    if (!_canTime) return;
    if (_setTimer == null && _isPrimaryActionCoolingDown()) return;
    final current = _currentTimer;
    final now = _nowMs;
    if (current.isDoneAt(now)) {
      if (current.isRunning) _settleSet(current, now);
      return;
    }
    AppHaptics.selection();
    _updateTimer(current.isRunning ? current.pause(now) : current.start(now));
  }

  bool _protectTimer() {
    final timer = _setTimer;
    if (timer == null) return false;
    _showFocusBanner(timer.isRunning ? '先记录本组，或暂停后重新计时' : '先记录本组，或重新计时');
    return true;
  }

  Future<void> _confirmTimedAction({
    bool reset = false,
    bool endWorkout = false,
  }) async {
    if (!_canTime) return;
    final timer = _setTimer;
    final now = _nowMs;
    if (timer == null || (!reset && !endWorkout && timer.isDoneAt(now))) {
      if (timer != null && timer.isRunning) {
        _settleSet(timer, now);
        return;
      }
      _completeSet();
      return;
    }
    if (timer.isRunning && timer.isDoneAt(now)) {
      _settleSet(timer, now);
    }
    final paused = _setTimer!.pause(now);
    final resumeOnCancel = timer.isRunning && !timer.isDoneAt(now);
    final seconds = paused.elapsedMs ~/ 1000;
    if (seconds == 0 && !reset) return;
    _confirmingTimer = true;
    if (resumeOnCancel) _updateTimer(paused);
    final label = seconds == 0 ? '不足 1 秒' : formatSetDuration(seconds);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          reset
              ? '重新计时？'
              : endWorkout
              ? '记录本组并结束训练？'
              : '记录已练时间？',
        ),
        content: Text(
          reset
              ? '本组已练$label。重新计时会清空本组进度。'
              : endWorkout
              ? '本组按 $label 记录，已完成的组会一起保存。${_remainingPlannedSets > 1 ? '剩余 ${_remainingPlannedSets - 1} 组不计入。' : ''}'
              : '本组已练 $label，将按实际时长记录。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(resumeOnCancel ? '继续计时' : '取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(
              reset
                  ? '确认重置'
                  : endWorkout
                  ? '保存并结束'
                  : '确认记录',
            ),
          ),
        ],
      ),
    );
    _confirmingTimer = false;
    if (!_canTime || !identical(_setTimer, paused)) return;
    if (confirmed != true) {
      if (resumeOnCancel) _updateTimer(paused.start(_nowMs));
    } else if (reset) {
      _updateTimer(null);
    } else {
      _completeSet(
        enforceCooldown: false,
        elapsedSeconds: seconds,
        endWorkout: endWorkout,
      );
    }
  }

  bool _adjustTimedTarget(int delta) {
    if (!_canTime || _setTimer != null) return false;
    final before = _currentTimer.targetSeconds;
    _setTimedTarget(steppedSetDuration(before, delta));
    return before != _currentTimer.targetSeconds;
  }

  void _setTimedTarget(int seconds) {
    if (!_canTime || _setTimer != null) return;
    if (seconds == _currentTimer.targetSeconds) return;
    _resetPrimaryActionCooldown();
    setState(() {
      _markStateMutated();
      _exercises[_exerciseIndex] = _exercise.copyWith(
        targetDurationSeconds: seconds,
      );
      _repsByExercise[_exerciseIndex] = _exercise.initialReps;
    });
    unawaited(_persistSession());
    _syncNotification();
  }

  // --- Set Completion & Progression ---

  void _markStateMutated() {
    _stateVersion++;
  }

  void _cancelLiveAdjustment() {
    if (!_adjusting || !_isCurrentAccount) return;
    AppHaptics.selection();
    _adjustmentRequestId++;
    setState(() => _adjusting = false);
    _showFocusBanner('已取消本次重排');
  }

  // Idle screens can go many milliseconds without a new frame.
  bool _isPrimaryActionCoolingDown() => _primaryActionTimer != null;

  void _recordPrimaryActionAccepted() {
    _primaryActionTimer?.cancel();
    _primaryActionTimer = Timer(_primaryActionCooldown, () {
      _primaryActionTimer = null;
    });
  }

  void _resetPrimaryActionCooldown() {
    _primaryActionTimer?.cancel();
    _primaryActionTimer = null;
  }

  void _completeSet({
    bool enforceCooldown = true,
    int? elapsedSeconds,
    bool endWorkout = false,
  }) {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _exercises.isEmpty) {
      return;
    }
    if (enforceCooldown && _isPrimaryActionCoolingDown()) return;
    final slotIndex = _exerciseIndex;
    final exercise = _exercises[slotIndex];
    final completedBefore = _completedSetsForSlot(slotIndex);
    if (exercise.sets <= 0 || completedBefore >= exercise.sets) return;

    _recordPrimaryActionAccepted();
    final completedAfter = completedBefore + 1;
    final exerciseName = exerciseDisplayName(
      exercise.slug,
      fallbackName: exercise.name,
    );
    final timedSeconds = exercise.isTimed
        ? elapsedSeconds ?? _currentTimer.targetSeconds
        : null;
    final loadKg = exercise.isCardio
        ? 0.0
        : _loadByExercise[slotIndex] ?? exercise.loadKg;
    final reps = timedSeconds == null
        ? _repsByExercise[slotIndex] ?? exercise.initialReps
        : (timedSeconds / 60).round().clamp(1, 180);
    final restSec = _restByExercise[slotIndex] ?? exercise.restSeconds;
    final effort = _selectedEffort;
    final prevCap = _capabilities[exercise.slug];
    final isPr =
        !exercise.isCardio &&
        prevCap != null &&
        prevCap.lastLoadKg > 0 &&
        loadKg > prevCap.lastLoadKg;

    final hasMoreSetsInSlot = completedAfter < exercise.sets;
    final nextPendingIndex = hasMoreSetsInSlot
        ? null
        : _nextPendingExerciseIndex(fromIndex: slotIndex);

    if (isPr) {
      unawaited(AppHaptics.personalRecord());
      final diff = loadKg - prevCap.lastLoadKg;
      _showFocusBanner(
        hasMoreSetsInSlot
            ? '新纪录 · 比上次重 ${_fmtWeight(diff)} kg'
            : '$exerciseName新纪录 · 比上次重 ${_fmtWeight(diff)} kg',
      );
    } else {
      AppHaptics.setComplete();
    }

    final log = CompletedSetLog(
      exerciseSlug: exercise.slug,
      exerciseName: exerciseName,
      setIndex: completedAfter,
      loadKg: loadKg,
      reps: reps,
      effort: effort,
      durationSeconds: timedSeconds,
      completedAtMs: _nowMs,
    );
    if (exercise.isCardio) {
      _explicitCardioSlugs.add(exercise.slug);
    }

    setState(() {
      _markStateMutated();
      _workTick?.cancel();
      _setTimer = null;
      if (_restActive) _resetRestState();
      if (_focusBannerIsRestReady) _clearFocusBanner();
      _completedSetLogs.add(log);
      _completedSetsBySlot[slotIndex] = completedAfter;
      _lastLogIndexBySlot[slotIndex] = _completedSetLogs.length - 1;
      _skippedIndices.remove(slotIndex);
      _selectedEffort = null;
      if (!isPr && _focusBannerIsRestReady) {
        _clearFocusBanner();
      }
      if (hasMoreSetsInSlot) {
        _setIndexByExercise[slotIndex] = completedAfter + 1;
        _setReaction = _buildSetReaction(
          completedInExercise: completedAfter,
          totalInExercise: exercise.sets,
        );
      } else {
        _setIndexByExercise[slotIndex] = exercise.sets;
        _setReaction = null;
        if (nextPendingIndex != null) {
          _resetRestState();
          _exerciseIndex = nextPendingIndex;
          _weightStep = _currentLoad >= 20 ? 5.0 : 2.5;
          if (!isPr) {
            _clearFocusBanner();
          }
        }
      }
    });

    if (!exercise.isCardio && log.loadKg > 0) {
      unawaited(
        _store.saveExercisePreset(slug: log.exerciseSlug, loadKg: log.loadKg),
      );
    }

    if (endWorkout) {
      _finish(endedEarly: _remainingPlannedSets > 0);
    } else if (hasMoreSetsInSlot) {
      if (restSec > 0) {
        _startRest(seconds: restSec, totalSeconds: restSec, fullScreen: true);
      } else {
        unawaited(_persistSession());
        _syncNotification();
      }
    } else if (nextPendingIndex != null) {
      unawaited(_persistSession());
      _syncNotification();
    } else {
      _finish(endedEarly: false);
    }
  }

  void _handleCompletedSlotPrimaryAction() {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _exercises.isEmpty) {
      return;
    }
    if (_isPrimaryActionCoolingDown()) return;
    if (!_isSlotCompleted(_exerciseIndex)) return;
    final nextIndex = _nextPendingExerciseIndex();
    _recordPrimaryActionAccepted();
    if (nextIndex != null) {
      _switchExercise(nextIndex, resetPrimaryActionCooldown: false);
      return;
    }
    unawaited(_requestFinish(requireConfirmation: true));
  }

  void _clearFocusBanner() {
    _focusBannerTimer?.cancel();
    _focusBannerTimer = null;
    _focusBannerText = null;
    _focusBannerIsRestReady = false;
  }

  void _scheduleFocusBannerClear(Duration duration) {
    _focusBannerTimer?.cancel();
    _focusBannerTimer = Timer(duration, () {
      if (!mounted || !_isCurrentAccount || _finishing || _minimizing) return;
      setState(() {
        _focusBannerText = null;
        _focusBannerIsRestReady = false;
      });
    });
  }

  void _showFocusBanner(
    String text, {
    Duration duration = const Duration(seconds: 4),
    bool isRestReady = false,
  }) {
    if (!mounted || !_isCurrentAccount) return;
    setState(() {
      _focusBannerText = text;
      _focusBannerIsRestReady = isRestReady;
      _focusBannerRevision++;
    });
    _scheduleFocusBannerClear(duration);
  }

  void _setLoad(double nextLoad) {
    // Completed slots and active set timers are read-only until reset/added.
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _confirmingTimer ||
        _setTimer != null ||
        _exercises.isEmpty ||
        _exercise.isCardio ||
        _isCurrentSlotCompleted) {
      return;
    }
    final clamped = nextLoad.clamp(0.0, 500.0).toDouble();
    if (clamped == _currentLoad) return;
    _resetPrimaryActionCooldown();
    setState(() {
      _markStateMutated();
      _loadByExercise[_exerciseIndex] = clamped;
    });
    // Persist weight presets only when a set is actually completed so discarded
    // drafts never overwrite the user's real working load.
    unawaited(_persistSession());
    _syncNotification();
  }

  void _setReps(int nextReps) {
    // Completed slots are read-only until the user explicitly adds another set.
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _exercises.isEmpty ||
        _isCurrentSlotCompleted) {
      return;
    }
    final clamped = nextReps.clamp(1, 180);
    if (clamped == _currentReps) return;
    _resetPrimaryActionCooldown();
    setState(() {
      _markStateMutated();
      _repsByExercise[_exerciseIndex] = clamped;
    });
    unawaited(_persistSession());
    _syncNotification();
  }

  void _updateExerciseRestSeconds(int nextRest, {bool persist = true}) {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _exercises.isEmpty) {
      return;
    }
    final clamped = nextRest.clamp(0, 600);
    setState(() {
      _markStateMutated();
      _restByExercise[_exerciseIndex] = clamped;
      _exercises[_exerciseIndex] = _exercise.copyWith(restSeconds: clamped);
    });
    if (persist) {
      unawaited(_persistSession());
    }
    if (!_exercise.isCardio) {
      unawaited(
        _store.saveExercisePreset(slug: _exercise.slug, restSeconds: clamped),
      );
    }
  }

  void _switchExercise(
    int nextIndex, {
    bool clearBanner = true,
    bool resetPrimaryActionCooldown = true,
  }) {
    if (!_isCurrentAccount || _adjusting || _finishing || _minimizing) return;
    if (nextIndex < 0 || nextIndex >= _exercises.length) return;
    if (nextIndex == _exerciseIndex || _protectTimer()) return;
    if (resetPrimaryActionCooldown) {
      _resetPrimaryActionCooldown();
    }
    AppHaptics.selection();
    setState(() {
      _markStateMutated();
      _exerciseIndex = nextIndex;
      _selectedEffort = null;
      _setReaction = null;
      if (clearBanner) {
        _clearFocusBanner();
      }
      _weightStep = _currentLoad >= 20 ? 5.0 : 2.5;
    });
    unawaited(_persistSession());
    _syncNotification();
  }

  // --- Minimize (Back / ⌄) vs Explicit End ---

  void _minimizeWorkout() {
    if (!_isCurrentAccount || _finishing || _minimizing) return;
    AppHaptics.selection();
    _minimizing = true;
    _workTick?.cancel();
    _adjustmentRequestId++;
    _elapsedTimer?.cancel();
    if (_restActive && _wallRemainingMs() <= 0) {
      _resetRestState();
    } else {
      _restRunId++;
      _cancelRestTimer();
    }
    final snapshot = _snapshotSession();
    unawaited(_store.saveActiveSession(snapshot));
    ActiveWorkoutCoordinator.instance.minimizeWorkout(
      snapshot,
      restTotalSeconds: _restActive ? _restTotalSeconds : null,
      persist: _store.saveActiveSession,
    );
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isCurrentAccount && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    });
  }

  Future<void> _requestFinish({bool requireConfirmation = false}) async {
    if (!_isCurrentAccount || _finishing || _minimizing || _requestingFinish) {
      return;
    }
    if (_setTimer != null) {
      if (_setTimer!.elapsedMsAt(_nowMs) < 1000) {
        _showFocusBanner('先暂停并重置计时，或完成本组后结束训练');
        return;
      }
      // One explicit decision, even at zero. Do not start another rest
      // timer underneath a second "end early" dialog.
      await _confirmTimedAction(endWorkout: true);
      return;
    }
    _requestingFinish = true;
    try {
      if (_completedSets == 0) {
        final abandon = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('还没有完成任何一组'),
            content: const Text('现在结束不会保存训练记录。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('继续训练'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                  '放弃训练',
                  style: TextStyle(color: context.colors.danger),
                ),
              ),
            ],
          ),
        );
        if (abandon == true &&
            mounted &&
            _isCurrentAccount &&
            !_finishing &&
            !_minimizing) {
          _finishing = true;
          _adjustmentRequestId++;
          _elapsedTimer?.cancel();
          _restRunId++;
          _cancelRestTimer();
          _focusBannerTimer?.cancel();
          ActiveWorkoutCoordinator.instance.clearWorkout();
          await _store.clearActiveSession();
          if (!mounted || !_isCurrentAccount) return;
          setState(() => _allowPop = true);
          Navigator.of(context).pop();
        }
        return;
      }

      final remainingSets = _remainingPlannedSets;
      final early = remainingSets > 0;
      if (early || requireConfirmation) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(early ? '提前结束训练？' : '结束本次训练？'),
            content: Text(
              early
                  ? '已完成 $_completedSets 组，还剩 $remainingSets 组。现在结束会保存已完成的所有有效组。'
                  : '已完成 $_completedSets 组，现在结束并保存本次训练记录？',
            ),
            actions: [
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context, early),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(0, 46),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      child: Text(early ? '保存并结束' : '继续查看'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () => Navigator.pop(context, !early),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 46),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                      ),
                      child: Text(early ? '继续训练' : '保存并结束'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
        if (!mounted || !_isCurrentAccount || confirmed != true) return;
      }
      _finish(endedEarly: early);
    } finally {
      _requestingFinish = false;
    }
  }

  void _finish({bool endedEarly = false}) {
    if (!mounted || !_isCurrentAccount || _completedSets == 0 || _finishing) {
      return;
    }
    _finishing = true;
    _workTick?.cancel();
    _adjustmentRequestId++;
    _elapsedTimer?.cancel();
    _restRunId++;
    _cancelRestTimer();
    _focusBannerTimer?.cancel();
    ActiveWorkoutCoordinator.instance.clearWorkout();
    unawaited(_store.clearActiveSession());
    unawaited(_store.clearTodayCachedPlan());

    final durationSeconds = _now()
        .difference(_startedAt)
        .inSeconds
        .clamp(1, 24 * 60 * 60);
    final cardioSlugs = <String>{
      ..._explicitCardioSlugs,
      ..._exercises.where((e) => e.isCardio).map((e) => e.slug),
    };
    final cardioSeconds = _completedSetLogs
        .where(
          (log) =>
              cardioSlugs.contains(log.exerciseSlug) ||
              isCardioExercise(log.exerciseSlug),
        )
        .fold<int>(
          0,
          (sum, log) =>
              sum + (log.durationSeconds ?? log.reps.clamp(1, 180) * 60),
        );
    final cardioMinutes = (cardioSeconds / 60).round();
    final setsBySlug = _completedSetsByExercise;
    final performedExercises = <WorkoutExercise>[];
    for (var i = 0; i < _exercises.length; i++) {
      final ex = _exercises[i];
      // Always attribute performed slots by explicit position; legacy sessions
      // already populate _completedSetsBySlot during initState.
      final doneForSets = _completedSetsForSlot(i);
      if (doneForSets <= 0) continue;
      // The next set may have been drafted, then cancelled. Prefer the real
      // result for this position, including bodyweight and duplicate moves.
      final log = _lastLoggedSetForSlot(i);
      final finalLoad = ex.isCardio
          ? 0.0
          : log?.loadKg ?? _loadByExercise[i] ?? ex.loadKg;
      final finalSets = ex.isCardio
          ? doneForSets.clamp(1, 8)
          : (doneForSets > ex.sets ? doneForSets : ex.sets).clamp(1, 8);
      final finalRest = _restByExercise[i] ?? ex.restSeconds;
      final actualCardioMinutes = ex.isCardio
          ? ((log != null && log.reps > 0 ? log.reps : _repsByExercise[i]) ??
                    ex.cardioMinutes)
                .clamp(1, 180)
          : null;
      final timedSeconds = ex.isTimed
          ? log?.durationSeconds ?? (actualCardioMinutes ?? ex.initialReps) * 60
          : null;
      performedExercises.add(
        ex.copyWith(
          itemId: 'item_${performedExercises.length + 1}',
          sets: finalSets,
          repsMin: actualCardioMinutes,
          repsMax: actualCardioMinutes,
          targetDurationSeconds: timedSeconds,
          loadKg: finalLoad,
          loadBasis: finalLoad > 0 ? 'user_input' : ex.loadBasis,
          restSeconds: finalRest,
        ),
      );
    }

    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => SummaryScreen(
          completedSets: _completedSets,
          durationSeconds: durationSeconds,
          completedSetsByExercise: Map.unmodifiable(setsBySlug),
          setLogs: List.unmodifiable(_completedSetLogs),
          performedExercises: List.unmodifiable(performedExercises),
          planTitle: _plan.title,
          cardioMinutes: cardioMinutes,
          endedEarly: endedEarly,
          store: _store,
          apiClient: _apiClient,
        ),
      ),
    );
  }

  // --- Direct Numeric Input Sheets (P0 #6: 2 taps instead of 12!) ---

  Future<void> _openWeightInputSheet() async {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _confirmingTimer ||
        _exercises.isEmpty ||
        _exercise.isCardio ||
        _isCurrentSlotCompleted) {
      return;
    }
    if (_protectTimer()) return;
    final snapshot = _swapState;
    final targetSlot = _exerciseIndex;
    AppHaptics.selection();
    final cap = _capabilities[_exercise.slug];
    final quickWeights = <double>{
      if (cap != null && cap.lastLoadKg > 0) cap.lastLoadKg,
      10,
      15,
      20,
      25,
      30,
      40,
      50,
      60,
    }.toList()..sort();

    final picked = await showModalBottomSheet<double>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => _DirectNumberSheet<double>(
        title: '设置重量（kg）',
        fieldKey: const ValueKey('direct_weight_input'),
        initialText: _currentLoad > 0 ? _fmtWeight(_currentLoad) : '',
        hintText: '输入重量，如 30 或 27.5',
        suffixText: 'kg',
        decimal: true,
        fallbackValue: _currentLoad,
        parse: (raw) => double.tryParse(raw.trim()),
        presets: [
          if (_exercise.isTimed) (label: '自重', value: 0.0),
          ...quickWeights.map(
            (w) => (
              label: cap != null && cap.lastLoadKg == w
                  ? '上次 ${_fmtWeight(w)}'
                  : '${_fmtWeight(w)} kg',
              value: w,
            ),
          ),
        ],
      ),
    );
    if (picked != null &&
        mounted &&
        _isCurrentAccount &&
        !_adjusting &&
        !_finishing &&
        !_minimizing &&
        !_requestingFinish &&
        !_confirmingTimer &&
        _setTimer == null &&
        _exercises.isNotEmpty &&
        _swapState == snapshot &&
        _exerciseIndex == targetSlot &&
        !_exercise.isCardio &&
        !_isCurrentSlotCompleted) {
      _setLoad(picked);
    }
  }

  Future<void> _openRepsInputSheet() async {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _exercises.isEmpty ||
        _isCurrentSlotCompleted) {
      return;
    }
    AppHaptics.selection();
    if (_exercise.isTimed) {
      if (_protectTimer()) return;
      final timer = _currentTimer;
      final target = await showTargetDurationSheet(
        context,
        timer.targetSeconds,
      );
      if (target != null &&
          _canTime &&
          _setTimer == null &&
          _currentTimer == timer) {
        _setTimedTarget(target);
      }
      return;
    }
    const quick = [6, 8, 10, 12, 15, 20];
    final picked = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => _DirectNumberSheet<int>(
        title: '设置次数',
        initialText: '$_currentReps',
        suffixText: '次',
        decimal: false,
        fallbackValue: _currentReps,
        parse: (raw) => int.tryParse(raw.trim()),
        presets: quick.map((v) => (label: '$v 次', value: v)).toList(),
      ),
    );
    if (picked != null &&
        mounted &&
        _isCurrentAccount &&
        !_adjusting &&
        !_finishing &&
        !_minimizing &&
        !_isCurrentSlotCompleted) {
      _setReps(picked);
    }
  }

  void _openEffortPicker() {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _exercises.isEmpty ||
        _isSlotCompleted(_exerciseIndex)) {
      return;
    }
    final snapshot = _swapState;
    final targetSlot = _exerciseIndex;
    var handled = false;
    AppHaptics.selection();
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) {
        final c = sheetContext.colors;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '这组体感如何？',
                  style: TextStyle(
                    color: c.text,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '会用来校准下次的参考重量',
                  style: TextStyle(color: c.muted, fontSize: 12.5),
                ),
                const SizedBox(height: 14),
                Row(
                  children: SetEffort.values.map((effort) {
                    final selected = _selectedEffort == effort;
                    return Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: FilledButton(
                          onPressed: () {
                            if (handled) return;
                            handled = true;
                            Navigator.pop(sheetContext);
                            if (!mounted ||
                                !_isCurrentAccount ||
                                _adjusting ||
                                _finishing ||
                                _minimizing ||
                                _requestingFinish ||
                                _exercises.isEmpty ||
                                _swapState != snapshot ||
                                _exerciseIndex != targetSlot ||
                                _isSlotCompleted(targetSlot)) {
                              return;
                            }
                            setState(() => _selectedEffort = effort);
                            _completeSet(enforceCooldown: false);
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: selected ? c.accent : c.panelSoft,
                            foregroundColor: selected ? c.onAccent : c.text,
                            minimumSize: const Size(0, 48),
                          ),
                          child: Text(effort.label),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // --- Quick Swap (Top 3 Candidates) & Unified Adjust Sheet (P1 #15 & #16) ---

  // Completing sets, changing exercises and adjusting the session all
  // advance _stateVersion. A picker result only belongs to the original slot.
  _SwapState get _swapState => (
    version: _stateVersion,
    request: _adjustmentRequestId,
    epoch: _accountEpoch,
  );

  bool _canReplace(_SwapState snapshot) =>
      mounted &&
      _isCurrentAccount &&
      !_adjusting &&
      !_finishing &&
      !_minimizing &&
      !_requestingFinish &&
      _setTimer == null &&
      _exercises.isNotEmpty &&
      _swapState == snapshot &&
      !_isSlotCompleted(_exerciseIndex);

  Future<bool> _isCardioReplacementBlocked(
    ExerciseCatalogEntry selected,
  ) async {
    if (!isCardioCatalogEntry(selected)) return false;
    final profile = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    return isCardioEntryBlockedByConstraints(selected, profile, memories);
  }

  Future<void> _openQuickSwapSheet() async {
    if (_isCurrentAccount && _protectTimer()) return;
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _openingQuickSwap ||
        _exercises.isEmpty) {
      return;
    }
    if (_isSlotCompleted(_exerciseIndex)) {
      _showFocusBanner('这个动作已经完成，不能再替换。');
      return;
    }
    _openingQuickSwap = true;
    try {
      await _showQuickSwapOptions(_swapState);
    } finally {
      _openingQuickSwap = false;
    }
  }

  Future<void> _showQuickSwapOptions(_SwapState snapshot) async {
    AppHaptics.selection();
    final current = _exercise;
    final prefs = await _store.loadExercisePreferences();
    final profile = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    if (!mounted || !_canReplace(snapshot)) return;
    final constraints = collectProfileConstraints(profile, memories);
    final exclude = {..._exercises.map((e) => e.slug), ...prefs.dislikedSlugs};
    final isHome = isHomeTrainingEnvironment(profile.defaultEnvironment);
    final avoidRunning = hasAvoidRunningPreference(profile, memories);
    final candidates = const LocalWorkoutPlanner().pickQuickSwapCandidates(
      plan: _plan.copyWith(exercises: _exercises),
      current: current,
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
                  '换掉「$_exerciseDisplayName」',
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
                                child: Image.asset(
                                  cand.entry.coverAsset,
                                  width: 44,
                                  height: 44,
                                  fit: BoxFit.cover,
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
                    if (!_canReplace(snapshot)) return;
                    await _replaceCurrentExerciseFromFullLibrary(
                      snapshot,
                      excludeCardio: hasAvoidCardioInConstraints(constraints),
                    );
                  },
                  child: const Text('浏览全部动作库  ›'),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (selected != null) {
      await _applyReplacement(selected, snapshot);
    }
  }

  Future<void> _replaceCurrentExerciseFromFullLibrary(
    _SwapState snapshot, {
    required bool excludeCardio,
  }) async {
    if (!_canReplace(snapshot)) return;
    final current = _exercise;
    final selected = await Navigator.of(context).push<ExerciseCatalogEntry>(
      MaterialPageRoute(
        builder: (_) => ExerciseLibraryScreen(
          initialMuscle: muscleForExercise(current.slug),
          currentSlug: current.slug,
          excludeCardio: excludeCardio,
          selectionMode: true,
          store: _store,
        ),
      ),
    );
    if (selected != null) {
      await _applyReplacement(selected, snapshot);
    }
  }

  Future<void> _applyReplacement(
    ExerciseCatalogEntry selected,
    _SwapState snapshot,
  ) async {
    if (!_canReplace(snapshot)) return;
    if (await _isCardioReplacementBlocked(selected)) {
      if (_canReplace(snapshot)) {
        _showFocusBanner(cardioExcludedByConstraintMessage);
      }
      return;
    }
    if (!_canReplace(snapshot)) return;
    final presets = await _store.loadExercisePresets();
    if (!mounted || !_canReplace(snapshot)) return;
    final current = _exercise;
    unawaited(_store.recordExerciseChoice(selected.slug));
    final coreReplacement = _plan.trainingStyle == null
        ? null
        : deepCoreSwap(current, selected.slug);
    final replacement =
        coreReplacement ??
        buildExerciseFromCatalog(
          selected,
          preset: presets[selected.slug],
          capability: _capabilities[selected.slug],
          fallbackSets: current.isCardio ? defaultStrengthSets : current.sets,
          itemId: current.itemId,
        );
    setState(() {
      _markStateMutated();
      _resetPrimaryActionCooldown();
      _exercises[_exerciseIndex] = replacement;
      _setIndexByExercise[_exerciseIndex] = 1;
      _completedSetsBySlot.remove(_exerciseIndex);
      _lastLogIndexBySlot.remove(_exerciseIndex);
      _skippedIndices.remove(_exerciseIndex);
      _loadByExercise[_exerciseIndex] = replacement.loadKg;
      _repsByExercise[_exerciseIndex] = replacement.initialReps;
      _restByExercise[_exerciseIndex] = replacement.restSeconds;
      _selectedEffort = null;
      _setReaction = null;
      _weightStep = replacement.loadKg >= 20 ? 5.0 : 2.5;
    });
    unawaited(_persistSession());
    _syncNotification();
    _showFocusBanner(
      '当前动作已换成 ${exerciseDisplayName(replacement.slug, fallbackName: replacement.name)}',
    );
  }

  /// Unified Adjust Sheet (P1 #16 — merges old "调整本动作" & "临时调整" cleanly).
  void _showUnifiedAdjustSheet() {
    if (_isCurrentAccount && _protectTimer()) return;
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _exercises.isEmpty) {
      return;
    }
    AppHaptics.selection();
    final snapshot = _swapState;
    final targetSlot = _exerciseIndex;
    var handled = false;
    bool takeAction(BuildContext sheet, {bool allowCompleted = false}) {
      if (handled || !sheet.mounted || ModalRoute.isCurrentOf(sheet) != true) {
        return false;
      }
      handled = true;
      Navigator.pop(sheet);
      return mounted &&
          _isCurrentAccount &&
          !_adjusting &&
          !_finishing &&
          !_minimizing &&
          !_requestingFinish &&
          _setTimer == null &&
          _exercises.isNotEmpty &&
          _swapState == snapshot &&
          _exerciseIndex == targetSlot &&
          (allowCompleted || !_isSlotCompleted(targetSlot));
    }

    final isCompletedSlot = _isCurrentSlotCompleted;
    final completedInSlot = _completedSetsForSlot(_exerciseIndex);
    final isCardio = _exercise.isCardio;
    final isTimed = _exercise.isTimed;
    final effectiveSets = math.max(_exercise.sets, completedInSlot);
    final canAddSet = !isCardio && effectiveSets < 8;
    final canReduceSet =
        !isCardio &&
        !isCompletedSlot &&
        (_exercise.sets <= 1 || _exercise.sets - 1 >= completedInSlot);
    final canEditRest = !isCardio && !isCompletedSlot;
    final canEditDuration = isTimed && !isCompletedSlot;
    final hasSlotActions =
        canAddSet ||
        canReduceSet ||
        canEditRest ||
        canEditDuration ||
        !isCompletedSlot;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        final c = sheetContext.colors;
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '调整训练',
                    style: TextStyle(
                      color: c.text,
                      fontSize: 19,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Current exercise quick set/rest controls
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: c.panelSoft,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '当前动作 · $_exerciseDisplayName',
                          style: TextStyle(
                            color: c.muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (isCompletedSlot) ...[
                          const SizedBox(height: 6),
                          Text(
                            isCardio
                                ? (_exercise.sets == 1 && completedInSlot == 1
                                      ? '本项有氧已完成（$_timedLabel）'
                                      : '本项有氧已完成 $completedInSlot/${_exercise.sets} 组（$_timedLabel）')
                                : effectiveSets >= 8
                                ? '已完成 $completedInSlot/${_exercise.sets} 组，已达 8 组上限'
                                : '已完成 $completedInSlot/${_exercise.sets} 组，可加一组继续',
                            style: TextStyle(
                              color: c.sage,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                        ],
                        if (hasSlotActions) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              if (canAddSet)
                                ActionChip(
                                  label: Text('＋ 加一组（现 ${_exercise.sets} 组）'),
                                  onPressed: () {
                                    if (!takeAction(
                                      sheetContext,
                                      allowCompleted: true,
                                    )) {
                                      return;
                                    }
                                    _increaseSet();
                                  },
                                ),
                              if (canReduceSet)
                                ActionChip(
                                  label: const Text('− 减一组'),
                                  onPressed: () {
                                    if (!takeAction(sheetContext)) {
                                      return;
                                    }
                                    _reduceSet();
                                  },
                                ),
                              if (canEditRest)
                                ActionChip(
                                  label: Text('休息 $_currentRest 秒'),
                                  onPressed: () {
                                    if (!takeAction(sheetContext)) {
                                      return;
                                    }
                                    _showRestConfigSheet();
                                  },
                                ),
                              if (canEditDuration)
                                ActionChip(
                                  label: Text('时长 $_timedLabel'),
                                  onPressed: () {
                                    if (!takeAction(sheetContext)) {
                                      return;
                                    }
                                    unawaited(_openRepsInputSheet());
                                  },
                                ),
                              if (!isCompletedSlot)
                                ActionChip(
                                  label: const Text('跳过本动作'),
                                  onPressed: () {
                                    if (!takeAction(sheetContext)) {
                                      return;
                                    }
                                    _endExercise();
                                  },
                                ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),

                  const SizedBox(height: 14),
                  Text(
                    '现场变化 · 重排剩余训练',
                    style: TextStyle(
                      color: c.muted,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ActionChip(
                        label: const Text('这组太重'),
                        onPressed: () {
                          if (!takeAction(sheetContext, allowCompleted: true)) {
                            return;
                          }
                          unawaited(
                            _applyLiveAdjustment(
                              type: 'reduce_intensity',
                              rawText: '这组太重了，降低一点重量和组数',
                            ),
                          );
                        },
                      ),
                      ActionChip(
                        label: const Text('只剩 15 分钟'),
                        onPressed: () {
                          if (!takeAction(sheetContext, allowCompleted: true)) {
                            return;
                          }
                          unawaited(
                            _applyLiveAdjustment(
                              type: 'shorten',
                              remainingMinutes: 15,
                              rawText: '临时只剩 15 分钟',
                            ),
                          );
                        },
                      ),
                      ActionChip(
                        label: const Text('腰部不舒服'),
                        onPressed: () {
                          if (!takeAction(sheetContext, allowCompleted: true)) {
                            return;
                          }
                          unawaited(
                            _applyLiveAdjustment(
                              type: 'avoid_area',
                              avoidArea: '腰',
                              rawText: '腰部不舒服，避开加重腰部负担的动作',
                            ),
                          );
                        },
                      ),
                      ActionChip(
                        label: const Text('肩膀不舒服'),
                        onPressed: () {
                          if (!takeAction(sheetContext, allowCompleted: true)) {
                            return;
                          }
                          unawaited(
                            _applyLiveAdjustment(
                              type: 'avoid_area',
                              avoidArea: '肩',
                              rawText: '肩膀不舒服，剩下别练肩',
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _AdjustmentPrompt(
                    onRecord: (context) async {
                      if (!_isCurrentAccount) return null;
                      final transcript = await showVoiceRecordSheet(
                        context,
                        apiClient: _apiClient,
                        voiceService: _voiceInputService,
                        prompt: '说说你想怎么调整剩余训练',
                      );
                      return _isCurrentAccount ? transcript : null;
                    },
                    onSubmit: (text) {
                      if (!takeAction(sheetContext, allowCompleted: true)) {
                        return;
                      }
                      unawaited(
                        _applyLiveAdjustment(type: 'free_text', rawText: text),
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.block_rounded, color: c.danger),
                    title: Text(
                      '以后不再推荐「$_exerciseDisplayName」',
                      style: TextStyle(color: c.danger, fontSize: 14),
                    ),
                    onTap: () {
                      if (!takeAction(sheetContext, allowCompleted: true)) {
                        return;
                      }
                      unawaited(_dislikeCurrentExercise());
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showRestConfigSheet() {
    if (_isCurrentAccount && _protectTimer()) return;
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _exercises.isEmpty ||
        _exercise.isCardio ||
        _isCurrentSlotCompleted) {
      return;
    }
    final snapshot = _swapState;
    final targetSlot = _exerciseIndex;
    var handled = false;
    final options = restDurationOptions(_currentRest);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        final c = sheetContext.colors;
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '组间休息时长 · $_exerciseDisplayName',
                  style: TextStyle(
                    color: c.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: options.map((sec) {
                    return ChoiceChip(
                      label: Text('$sec 秒'),
                      selected: _currentRest == sec,
                      onSelected: (_) {
                        if (handled) return;
                        handled = true;
                        Navigator.pop(sheetContext);
                        if (!mounted ||
                            !_isCurrentAccount ||
                            _adjusting ||
                            _finishing ||
                            _minimizing ||
                            _requestingFinish ||
                            _setTimer != null ||
                            _exercises.isEmpty ||
                            _swapState != snapshot ||
                            _exerciseIndex != targetSlot ||
                            _exercise.isCardio ||
                            _isSlotCompleted(targetSlot)) {
                          return;
                        }
                        _updateExerciseRestSeconds(sec);
                      },
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _slotMetric(int idx) {
    final ex = _exercises[idx];

    final slotLoad = ex.isCardio
        ? 0.0
        : _isSlotCompleted(idx)
        ? _lastLoggedSetForSlot(idx)?.loadKg ??
              _loadByExercise[idx] ??
              ex.loadKg
        : _loadByExercise[idx] ?? ex.loadKg;
    final metricLabel = ex.isTimed
        ? () {
            final durationText = formatSetDuration(
              _isSlotCompleted(idx)
                  ? _lastLoggedSetForSlot(idx)?.durationSeconds ??
                        ex.timedSeconds(_repsByExercise[idx] ?? ex.initialReps)
                  : ex.timedSeconds(_repsByExercise[idx] ?? ex.initialReps),
            );
            if (!ex.isCardio && slotLoad > 0) {
              return '${_fmtWeight(slotLoad)} kg · $durationText';
            }
            return durationText;
          }()
        : slotLoad > 0
        ? '${_fmtWeight(slotLoad)} kg'
        : catalogEntryForSlug(ex.slug)?.equipment ==
              ExerciseEquipment.bodyweight
        ? '自重'
        : '未设重量';

    return metricLabel;
  }

  Widget _buildExercisePanel(AppPalette c) {
    final entry = exerciseCoverAsset(_exercise.slug) == null
        ? null
        : resolveExerciseDetailEntry(_exercise);
    final cue = _exercise.cue.trim();
    final locked = _adjusting || _finishing || _minimizing || _restFullScreen;
    return ListView.builder(
      key: const PageStorageKey('workout_exercise_panel'),
      primary: false,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: _exercises.length + 1,
      itemBuilder: (context, position) {
        if (position == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (entry != null && !_restActive)
                AnimatedExercisePreview(key: ValueKey(entry.slug), entry: entry)
              else
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: SizedBox(height: 222, child: ExerciseCover(_exercise)),
                ),
              if (cue.isNotEmpty && !_restActive)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 14, 4, 4),
                  child: Text(
                    cue,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: c.textSecondary,
                      height: 1.5,
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 18, 4, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        '训练进度',
                        style: TextStyle(
                          color: c.text,
                          fontWeight: FontWeight.w800,
                          fontSize: 19,
                        ),
                      ),
                    ),
                    Text(
                      '$_completedSets / $_totalPlannedSets 组',
                      style: TextStyle(
                        fontFeatures: AppTextStyles.tabular,
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        }
        final index = position - 1;
        final ex = _exercises[index];
        final done = _completedSetsForSlot(index);
        final selected = index == _exerciseIndex;
        final complete = done >= ex.sets;
        final skipped = !complete && _skippedIndices.contains(index);
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Material(
            color: selected ? c.accentSoft : c.panel,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: selected ? c.accent : c.line, width: .8),
              borderRadius: BorderRadius.circular(14),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: ValueKey('workout_queue_$index'),
              onTap: locked || selected ? null : () => _switchExercise(index),
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: SizedBox.square(
                        dimension: 46,
                        child: ExerciseCover(ex),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            exerciseDisplayName(ex.slug, fallbackName: ex.name),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.text,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${skipped ? "已跳过 · " : ""}$done / ${ex.sets} 组 · ${_slotMetric(index)}',
                            style: TextStyle(
                              color: c.textSecondary,
                              fontSize: 13,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (complete || selected)
                      Icon(
                        complete
                            ? Icons.check_circle_rounded
                            : Icons.play_arrow_rounded,
                        color: complete ? c.sage : c.accent,
                        size: 20,
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  void _showExerciseList() {
    if (!_isCurrentAccount || _adjusting || _finishing || _minimizing) return;
    AppHaptics.selection();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .86,
      ),
      builder: (sheetContext) {
        final c = sheetContext.colors;
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(18, 6, 18, 20),
            children: [
              Text(
                '全部动作 · $_completedSets/$_totalPlannedSets 组',
                style: TextStyle(
                  color: c.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              const SizedBox(height: 10),
              ..._exercises.indexed.map((entry) {
                final idx = entry.$1;
                final ex = entry.$2;
                final doneSets = _completedSetsForSlot(idx);
                final done = doneSets >= ex.sets;
                final metricLabel = _slotMetric(idx);
                return ListTile(
                  selected: idx == _exerciseIndex,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  leading: MediaQuery.textScalerOf(sheetContext).scale(14) > 21
                      ? null
                      : CircleAvatar(
                          backgroundColor: done ? c.sageSoft : c.panelSoft,
                          foregroundColor: done ? c.sage : c.text,
                          child: Text(done ? '✓' : '${idx + 1}'),
                        ),
                  title: Text(
                    exerciseDisplayName(ex.slug, fallbackName: ex.name),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    !done && _skippedIndices.contains(idx)
                        ? '已完成 $doneSets / ${ex.sets} 组 · $metricLabel · 已跳过'
                        : '已完成 $doneSets / ${ex.sets} 组 · $metricLabel',
                    style: const TextStyle(fontFeatures: AppTextStyles.tabular),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _switchExercise(idx);
                  },
                );
              }),
            ],
          ),
        );
      },
    );
  }

  void _increaseSet() {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _exercises.isEmpty) {
      return;
    }
    if (_protectTimer()) return;
    if (_exercise.isCardio) {
      _showFocusBanner('有氧按时长记录，直接调整时长即可');
      return;
    }
    final doneSets = _completedSetsForSlot(_exerciseIndex);
    final baseSets = math.max(_exercise.sets, doneSets);
    if (baseSets >= 8) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('单动作最多设置 8 组')));
      return;
    }
    final wasCompleted = _isSlotCompleted(_exerciseIndex);
    final updatedSets = (baseSets + 1).clamp(1, 8);
    _resetPrimaryActionCooldown();
    setState(() {
      _markStateMutated();
      _exercises[_exerciseIndex] = _exercise.copyWith(sets: updatedSets);
      _setIndexByExercise[_exerciseIndex] = (doneSets + 1).clamp(
        1,
        updatedSets,
      );
      _skippedIndices.remove(_exerciseIndex);
      if (wasCompleted) {
        _setReaction = null;
        _clearFocusBanner();
      }
    });
    unawaited(
      _store.saveExercisePreset(slug: _exercise.slug, sets: updatedSets),
    );
    unawaited(_persistSession());
    _syncNotification();
  }

  void _reduceSet() {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _exercises.isEmpty) {
      return;
    }
    if (_protectTimer()) return;
    if (_exercise.isCardio) {
      _showFocusBanner('有氧按时长记录，无需减组');
      return;
    }
    final doneSets = _completedSetsForSlot(_exerciseIndex);
    if (_exercise.sets <= 1) {
      if (doneSets >= 1) {
        _showFocusBanner('已完成 $doneSets 组，不能再减组');
      } else {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('至少保留 1 组；不需要请选“跳过本动作”')));
      }
      return;
    }
    final updatedSets = _exercise.sets - 1;
    if (updatedSets < doneSets) {
      _showFocusBanner('已完成 $doneSets 组，不能再减组');
      return;
    }
    final targetSlug = _exercise.slug;
    final slotNowCompleted = doneSets >= updatedSets;
    final nextPendingIndex = slotNowCompleted
        ? _nextPendingExerciseIndex()
        : null;
    _resetPrimaryActionCooldown();
    setState(() {
      _markStateMutated();
      _exercises[_exerciseIndex] = _exercise.copyWith(sets: updatedSets);
      _setIndexByExercise[_exerciseIndex] = _nextSetIndexForSlot(
        _exerciseIndex,
      );
      if (slotNowCompleted) {
        _restoreCompletedSlotMetrics(_exerciseIndex);
        _skippedIndices.remove(_exerciseIndex);
        if (_restActive) {
          _resetRestState();
        }
        _setReaction = null;
        if (nextPendingIndex != null) {
          _exerciseIndex = nextPendingIndex;
          _selectedEffort = null;
          _clearFocusBanner();
        }
        _weightStep = _currentLoad >= 20 ? 5.0 : 2.5;
      }
    });
    unawaited(_store.saveExercisePreset(slug: targetSlug, sets: updatedSets));
    unawaited(_persistSession());
    _syncNotification();
  }

  void _endExercise({bool clearBanner = true}) {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _exercises.isEmpty) {
      return;
    }
    if (_protectTimer()) return;
    if (_isSlotCompleted(_exerciseIndex)) {
      _handleCompletedSlotPrimaryAction();
      return;
    }
    setState(() {
      _markStateMutated();
      _skippedIndices.add(_exerciseIndex);
      if (_restActive) {
        _resetRestState();
      }
    });
    final nextIndex = _nextPendingExerciseIndex();
    if (nextIndex != null) {
      _switchExercise(nextIndex, clearBanner: clearBanner);
    } else {
      unawaited(_persistSession());
      _syncNotification();
      unawaited(_requestFinish());
    }
  }

  Future<void> _dislikeCurrentExercise() async {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _exercises.isEmpty) {
      return;
    }
    if (_protectTimer()) return;
    final current = _exercise;
    final currentName = exerciseDisplayName(
      current.slug,
      fallbackName: current.name,
    );
    final snapshot = _swapState;
    final confirmation = '已屏蔽 $currentName，后续不再为你规划';
    final prefs = await _store.setDislikedExercise(current.slug, true);
    // The explicit preference outlives the current exercise, but a late
    // response must never replace completed work or a different slot.
    bool canApply() {
      if (!mounted || !_isCurrentAccount || _finishing || _minimizing) {
        return false;
      }
      if (_canReplace(snapshot)) return true;
      _showFocusBanner(confirmation);
      return false;
    }

    if (!canApply()) return;
    final profile = await _store.loadProfile();
    if (!canApply()) return;
    final memories = await _store.confirmedMemories();
    if (!canApply()) return;
    final presets = await _store.loadExercisePresets();
    if (!mounted || !canApply()) return;
    final constraints = collectProfileConstraints(profile, memories);
    final exclude = {..._exercises.map((e) => e.slug), ...prefs.dislikedSlugs};
    final replacement = const LocalWorkoutPlanner().pickReplacementExercise(
      plan: _plan.copyWith(exercises: _exercises),
      current: current,
      excludeSlugs: exclude,
      frequentSlugs: prefs.frequentSlugs,
      constraints: constraints,
      capabilities: _capabilities,
      exercisePresets: presets,
      homeOnly: isHomeTrainingEnvironment(profile.defaultEnvironment),
      avoidRunning: hasAvoidRunningPreference(profile, memories),
    );
    if (replacement != null) {
      setState(() {
        _markStateMutated();
        _resetPrimaryActionCooldown();
        _exercises[_exerciseIndex] = replacement;
        _setIndexByExercise[_exerciseIndex] = 1;
        _completedSetsBySlot.remove(_exerciseIndex);
        _lastLogIndexBySlot.remove(_exerciseIndex);
        _skippedIndices.remove(_exerciseIndex);
        _loadByExercise[_exerciseIndex] = replacement.loadKg;
        _repsByExercise[_exerciseIndex] = replacement.initialReps;
        _restByExercise[_exerciseIndex] = replacement.restSeconds;
        _selectedEffort = null;
        _setReaction = null;
        _weightStep = replacement.loadKg >= 20 ? 5.0 : 2.5;
      });
      unawaited(_persistSession());
      _syncNotification();
      _showFocusBanner(
        '已屏蔽 $currentName，换为 ${exerciseDisplayName(replacement.slug, fallbackName: replacement.name)}',
      );
    } else {
      _showFocusBanner(confirmation);
      _endExercise(clearBanner: false);
    }
  }

  int _completedSetsForSlot(int index) => _completedSetsBySlot[index] ?? 0;

  int _nextSetIndexForSlot(int index) {
    if (index < 0 || index >= _exercises.length) return 1;
    final target = _exercises[index].sets;
    if (target <= 0) return 1;
    final done = _completedSetsForSlot(index);
    if (done >= target) return target;
    return (done + 1).clamp(1, target);
  }

  bool _isValidLastLogIndexForSlot(int slotIndex, int logIndex) {
    if (slotIndex < 0 || slotIndex >= _exercises.length) return false;
    final doneSets = _completedSetsForSlot(slotIndex);
    if (doneSets <= 0) return false;
    if (logIndex < 0 || logIndex >= _completedSetLogs.length) return false;
    final log = _completedSetLogs[logIndex];
    return log.exerciseSlug == _exercises[slotIndex].slug &&
        log.setIndex == doneSets;
  }

  int? _resolveLastLogIndexForSlot(int index) {
    if (index < 0 || index >= _exercises.length) return null;
    final doneSets = _completedSetsForSlot(index);
    if (doneSets <= 0) return null;

    final mappedIndex = _lastLogIndexBySlot[index];
    if (mappedIndex != null &&
        _isValidLastLogIndexForSlot(index, mappedIndex)) {
      return mappedIndex;
    }

    // Legacy fallback when no valid per-slot log index is stored: only safe
    // when this slug appears in a single slot and its log count matches.
    final slug = _exercises[index].slug;
    if (_exercises.where((ex) => ex.slug == slug).length != 1) {
      return null;
    }
    int? last;
    var matches = 0;
    for (var i = 0; i < _completedSetLogs.length; i++) {
      if (_completedSetLogs[i].exerciseSlug != slug) continue;
      matches++;
      last = i;
    }
    return matches == doneSets &&
            last != null &&
            _isValidLastLogIndexForSlot(index, last)
        ? last
        : null;
  }

  CompletedSetLog? _lastLoggedSetForSlot(int index) {
    final logIndex = _resolveLastLogIndexForSlot(index);
    if (logIndex == null) return null;
    return _completedSetLogs[logIndex];
  }

  void _restoreCompletedSlotMetrics(int index) {
    if (!_isSlotCompleted(index)) return;
    final lastLog = _lastLoggedSetForSlot(index);
    if (lastLog == null) return;
    final ex = _exercises[index];
    if (!ex.isCardio && lastLog.loadKg.isFinite && lastLog.loadKg >= 0) {
      _loadByExercise[index] = lastLog.loadKg.clamp(0.0, 500.0).toDouble();
    }
    if ((!ex.isTimed || lastLog.durationSeconds == null) && lastLog.reps > 0) {
      _repsByExercise[index] = lastLog.reps.clamp(1, 180);
    }
  }

  void _normalizeSlotProgressState() {
    _completedSetsBySlot.removeWhere(
      (idx, count) => idx < 0 || idx >= _exercises.length || count <= 0,
    );
    _lastLogIndexBySlot.removeWhere(
      (idx, logIdx) => !_isValidLastLogIndexForSlot(idx, logIdx),
    );
    for (var i = 0; i < _exercises.length; i++) {
      _setIndexByExercise[i] = _nextSetIndexForSlot(i);
      if (!_lastLogIndexBySlot.containsKey(i)) {
        final resolvedLogIdx = _resolveLastLogIndexForSlot(i);
        if (resolvedLogIdx != null) {
          _lastLogIndexBySlot[i] = resolvedLogIdx;
        }
      }
      if (_isSlotCompleted(i)) {
        _skippedIndices.remove(i);
        _restoreCompletedSlotMetrics(i);
      }
    }
  }

  int? _nextPendingExerciseIndex({int? fromIndex}) {
    final count = _exercises.length;
    if (count <= 1) return null;
    final start = fromIndex ?? _exerciseIndex;
    for (var offset = 1; offset < count; offset++) {
      final candidate = (start + offset) % count;
      if (!_isSlotCompleted(candidate) &&
          !_skippedIndices.contains(candidate)) {
        return candidate;
      }
    }
    return null;
  }

  bool _isSlotCompleted(int index, {List<WorkoutExercise>? exercises}) {
    final list = exercises ?? _exercises;
    if (index < 0 || index >= list.length) return false;
    final targetSets = list[index].sets;
    return targetSets > 0 && _completedSetsForSlot(index) >= targetSets;
  }

  static WorkoutExercise _withLiveTargets(
    WorkoutExercise exercise, {
    double? loadKg,
    int? restSeconds,
  }) {
    final nextLoad = loadKg ?? exercise.loadKg;
    final nextRest = restSeconds ?? exercise.restSeconds;
    if (nextLoad == exercise.loadKg && nextRest == exercise.restSeconds) {
      return exercise;
    }
    return exercise.copyWith(loadKg: nextLoad, restSeconds: nextRest);
  }

  Future<void> _applyLiveAdjustment({
    required String type,
    int? remainingMinutes,
    String? avoidArea,
    String? rawText,
  }) async {
    if (!_isCurrentAccount ||
        _adjusting ||
        _finishing ||
        _minimizing ||
        _requestingFinish ||
        _exercises.isEmpty) {
      return;
    }
    if (_protectTimer()) return;
    final requestId = ++_adjustmentRequestId;
    final startVersion = _stateVersion;
    setState(() => _adjusting = true);
    final baseExercises = ensureUniqueWorkoutItemIds(_exercises);
    final oldExerciseIndex = _exerciseIndex.clamp(0, baseExercises.length - 1);
    final oldCompletedIndices = <int>{};
    final completedItemIds = <String>[];
    for (var i = 0; i < baseExercises.length; i++) {
      if (_isSlotCompleted(i, exercises: baseExercises)) {
        oldCompletedIndices.add(i);
        final id = baseExercises[i].itemId;
        if (id != null && id.isNotEmpty) completedItemIds.add(id);
      }
    }

    final sentExercises = <WorkoutExercise>[
      for (var i = 0; i < baseExercises.length; i++)
        if (oldCompletedIndices.contains(i))
          baseExercises[i]
        else
          _withLiveTargets(
            baseExercises[i],
            loadKg: _loadByExercise[i],
            restSeconds: _restByExercise[i],
          ),
    ];
    final oldCompletedSetsBySlot = Map<int, int>.from(_completedSetsBySlot);
    final oldLastLogIndexBySlot = Map<int, int>.from(_lastLogIndexBySlot);
    final oldSetIndexByExercise = Map<int, int>.from(_setIndexByExercise);
    final oldLoadByExercise = Map<int, double>.from(_loadByExercise);
    final oldRepsByExercise = Map<int, int>.from(_repsByExercise);
    final oldRestByExercise = Map<int, int>.from(_restByExercise);
    final oldSkippedIndices = Set<int>.from(_skippedIndices);

    final currentPlan = _plan.copyWith(exercises: sentExercises);
    WorkoutPlan adjusted;
    try {
      adjusted = await _apiClient.adjustPlan(
        currentPlan,
        type: type,
        remainingMinutes: remainingMinutes,
        avoidArea: avoidArea,
        targetItemId: sentExercises[oldExerciseIndex].itemId,
        rawText: rawText,
        completedItemIds: completedItemIds,
        completedExerciseIndices: oldCompletedIndices,
      );
    } catch (error) {
      if (!mounted ||
          !_isCurrentAccount ||
          _finishing ||
          _minimizing ||
          requestId != _adjustmentRequestId) {
        return;
      }
      setState(() => _adjusting = false);
      final message = error is ApiException && error.statusCode == 401
          ? error.message
          : '调整失败，请稍后重试';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
      return;
    }
    if (!mounted ||
        !_isCurrentAccount ||
        _finishing ||
        _minimizing ||
        requestId != _adjustmentRequestId) {
      return;
    }
    if (_stateVersion != startVersion) {
      // Never let a late adjustment overwrite newer user edits made while waiting.
      setState(() => _adjusting = false);
      _showFocusBanner('等待期间有新操作，已保留当前修改');
      return;
    }
    if (adjusted.exercises.isEmpty) {
      setState(() => _adjusting = false);
      final message = adjusted.coachMessage.trim().isNotEmpty
          ? adjusted.coachMessage
          : '当前条件下暂无可替换的安全动作，建议结束本次训练。';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
      return;
    }

    final reconciled = reconcileLiveAdjustment(
      sentExercises: sentExercises,
      adjustedExercises: adjusted.exercises,
      isLocalFallback: adjusted.source == 'local_fallback',
      oldExerciseIndex: oldExerciseIndex,
      oldCompletedIndices: oldCompletedIndices,
      oldCompletedSetsBySlot: oldCompletedSetsBySlot,
      oldLastLogIndexBySlot: oldLastLogIndexBySlot,
      oldSetIndexByExercise: oldSetIndexByExercise,
      oldLoadByExercise: oldLoadByExercise,
      oldRepsByExercise: oldRepsByExercise,
      oldRestByExercise: oldRestByExercise,
      oldSkippedIndices: oldSkippedIndices,
    );

    setState(() {
      _markStateMutated();
      _resetPrimaryActionCooldown();
      _plan = adjusted;
      _exercises = reconciled.exercises;
      _exerciseIndex = reconciled.exerciseIndex;
      _setIndexByExercise = reconciled.setIndexByExercise;
      _completedSetsBySlot = reconciled.completedSetsBySlot;
      _lastLogIndexBySlot = reconciled.lastLogIndexBySlot;
      _loadByExercise = reconciled.loadByExercise;
      _repsByExercise = reconciled.repsByExercise;
      _restByExercise = reconciled.restByExercise;
      _skippedIndices = reconciled.skippedIndices;
      _normalizeSlotProgressState();
      _weightStep = _currentLoad >= 20 ? 5.0 : 2.5;
      if (reconciled.currentExerciseChanged) {
        _selectedEffort = null;
        _setReaction = null;
        if (_restActive) {
          _resetRestState();
        }
      }
      _adjusting = false;
    });
    unawaited(_persistSession());
    _syncNotification();
    _showFocusBanner(
      adjusted.coachMessage.trim().isEmpty
          ? '已调整剩余训练'
          : adjusted.coachMessage.trim(),
    );
  }

  void _openCurrentExerciseDetail() {
    if (!mounted || !_isCurrentAccount || _finishing || _minimizing) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ExerciseDetailScreen(
          entry: resolveExerciseDetailEntry(_exercise),
          store: _store,
          closeLabel: '返回训练',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _page(context, constraints.maxWidth),
  );

  Widget _page(BuildContext context, double viewportWidth) {
    final c = context.colors;

    if (_exercises.isEmpty) {
      return Scaffold(
        backgroundColor: c.focusBackground,
        appBar: AppBar(backgroundColor: c.focusBackground),
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '当前计划暂无可执行动作',
                    style: TextStyle(
                      color: c.text,
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '请返回调整训练偏好或时间后再开始训练。',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: c.textSecondary,
                      fontSize: 13.5,
                      height: 1.5,
                    ),
                  ),
                  const SizedBox(height: 18),
                  FilledButton(
                    key: const ValueKey('workout_empty_back_button'),
                    onPressed: () => Navigator.of(context).maybePop(),
                    child: const Text('返回'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final showFullScreenRest = _restActive && _restFullScreen;
    final activeStageKey = showFullScreenRest
        ? const ValueKey('workout_rest_fullscreen')
        : const ValueKey('workout_focus_view');

    final panels = TrainingPanels.resolve(context, viewportWidth);
    final contentInset = EdgeInsets.symmetric(
      horizontal: panels == null
          ? ((viewportWidth - 720) / 2).clamp(0.0, double.infinity)
          : 0,
    );
    final stage = AnimatedSwitcher(
      duration: disableAnimations ? Duration.zero : AppMotion.medium,
      reverseDuration: disableAnimations ? Duration.zero : AppMotion.short,
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      // A tap intended for the fading rest controls must not hit
      // a newly exposed set action underneath.
      layoutBuilder: (current, previous) => AbsorbPointer(
        absorbing:
            !disableAnimations && !showFullScreenRest && previous.isNotEmpty,
        child: AnimatedSwitcher.defaultLayoutBuilder(current, previous),
      ),
      transitionBuilder: (child, animation) {
        final isExiting = child.key != activeStageKey;
        final body = disableAnimations
            ? child
            : FadeTransition(
                opacity: animation,
                child: ScaleTransition(
                  scale: Tween<double>(
                    begin: isExiting ? 0.985 : 0.97,
                    end: 1.0,
                  ).animate(animation),
                  child: child,
                ),
              );
        return IgnorePointer(
          ignoring: isExiting,
          child: ExcludeSemantics(excluding: isExiting, child: body),
        );
      },
      child: showFullScreenRest
          ? _buildFullScreenRest(c, disableAnimations: disableAnimations)
          : _buildFocusSetView(
              c,
              disableAnimations: disableAnimations,
              paneWidth: panels?.right,
            ),
    );
    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !_isCurrentAccount) return;
        if (_restActive && _restFullScreen) {
          _collapseRestToMiniBar();
        } else {
          _minimizeWorkout();
        }
      },
      child: Scaffold(
        backgroundColor: c.focusBackground,
        body: SafeArea(
          minimum: contentInset,
          child: panels == null
              ? stage
              : Builder(
                  builder: (context) => panels.layout(
                    context,
                    key: const ValueKey('workout_wide_layout'),
                    first: _buildExercisePanel(c),
                    second: stage,
                  ),
                ),
        ),
      ),
    );
  }

  // --- B3 Single-Set Focus Canvas ---

  Widget _buildFocusSetView(
    AppPalette c, {
    required bool disableAnimations,
    double? paneWidth,
  }) {
    final cap = _capabilities[_exercise.slug];
    final note = _plan.trainingStyle != null && _exercise.blockType == 'core'
        ? _exercise.cue.trim()
        : _exercise.courseNote;
    final currentSet = _currentSetIndex;
    final currentLoad = _currentLoad;
    final currentReps = _currentReps;
    final completedSetsInSlot = _completedSetsForSlot(_exerciseIndex);
    final isCompletedSlot = _isCurrentSlotCompleted;
    final nextPendingIndex = isCompletedSlot
        ? _nextPendingExerciseIndex()
        : null;
    final completedActionLabel = nextPendingIndex != null
        ? '已完成 · 继续训练'
        : '已完成 · 结束训练';
    final isWeightedStrength =
        !_exercise.isTimed &&
        catalogEntryForSlug(_exercise.slug)?.equipment !=
            ExerciseEquipment.bodyweight;
    final showQuickWeightStarters = isWeightedStrength && currentLoad == 0;
    final showCollapsedRest = _restActive && !_restFullScreen;
    final activeBottomKey = showCollapsedRest
        ? const ValueKey('collapsed_rest_bar')
        : const ValueKey('workout_bottom_action_strip');
    final bannerKey = _focusBannerText == null
        ? const ValueKey('focus_banner_empty')
        : ValueKey('focus_banner_$_focusBannerRevision');
    final timed = _exercise.isTimed && !isCompletedSlot;
    // Derive compact portrait docking from MediaQuery so showing/hiding the
    // temporary rest-ready banner never flips layout modes.
    final mediaSize = MediaQuery.sizeOf(context);
    final mediaPadding = MediaQuery.paddingOf(context);
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final safeHeight =
        mediaSize.height - mediaPadding.top - mediaPadding.bottom;
    final isPortrait = mediaSize.height > (paneWidth ?? mediaSize.width);
    // Leave enough vertical space for scrolling on tiny displays and in
    // split-screen mode. On phones the action must stay clear of the tool row
    // even while the next-set banner takes up a line.
    final preferDockedStrengthAction =
        !isCompletedSlot &&
        !timed &&
        isPortrait &&
        safeHeight >= 440 &&
        (safeHeight < 740 || textScale > 1.1);
    // On the shortest screens the editor needs to scroll. Keep the exact
    // values being submitted visible on the button throughout the edit.
    final repeatSetValues = safeHeight < 540 || textScale >= 1.4;
    final minDockedBodyHeight =
        176.0 + (textScale - 1.0).clamp(0.0, 3.0) * 36.0;
    final completedLoadForHeader = _exercise.isCardio
        ? 0.0
        : _lastLoggedSetForSlot(_exerciseIndex)?.loadKg ?? currentLoad;
    final setSubtitle = isCompletedSlot
        ? (_exercise.isTimed && _exercise.sets == 1 && completedSetsInSlot == 1
              ? (completedLoadForHeader > 0
                    ? '已完成 · ${_fmtWeight(completedLoadForHeader)} kg · $_timedLabel'
                    : '已完成 · $_timedLabel')
              : '已完成 $completedSetsInSlot / ${_exercise.sets} 组')
        : _exercise.isCardio
        ? (_exercise.sets == 1
              ? '有氧 · $_timedLabel'
              : '有氧 · 第 $currentSet 组 / 共 ${_exercise.sets} 组')
        : '第 $currentSet 组 / 共 ${_exercise.sets} 组';

    return GestureDetector(
      key: const ValueKey('workout_focus_view'),
      behavior: HitTestBehavior.translucent,
      onHorizontalDragEnd: _adjusting
          ? null
          : (details) {
              final v = details.primaryVelocity ?? 0;
              if (v < -350 && _exerciseIndex < _exercises.length - 1) {
                _switchExercise(_exerciseIndex + 1);
              } else if (v > 350 && _exerciseIndex > 0) {
                _switchExercise(_exerciseIndex - 1);
              }
            },
      child: Column(
        children: [
          // Top Minimal Focus Header
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 12, 0),
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('workout_minimize_button'),
                  tooltip: '收起训练',
                  onPressed: _minimizeWorkout,
                  icon: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 28,
                    color: c.text,
                  ),
                ),
                Text(
                  _formatElapsed(_elapsedSeconds),
                  style: TextStyle(
                    color: c.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    fontFeatures: AppTextStyles.tabular,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: GestureDetector(
                    onTap: _adjusting ? null : _showExerciseList,
                    child: Text(
                      '$_exerciseDisplayName · ${_exerciseIndex + 1}/${_exercises.length}',
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.muted,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                TextButton(
                  onPressed: _requestFinish,
                  style: TextButton.styleFrom(
                    foregroundColor: c.accent,
                    minimumSize: const Size(48, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Text(
                    '结束',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),

          // Segmented Set Progress Bar
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
            child: Row(
              children: [
                for (var i = 0; i < _exercise.sets; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: AnimatedContainer(
                      duration: disableAnimations
                          ? Duration.zero
                          : AppMotion.short,
                      height: 4,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(2),
                        color: i < completedSetsInSlot
                            ? c.sage
                            : (!isCompletedSlot && (i + 1) == currentSet)
                            ? c.accent
                            : c.line,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),

          // Temporary feedback stays clear of interactive workout controls.
          IgnorePointer(
            ignoring: true,
            child: AnimatedSwitcher(
              duration: disableAnimations ? Duration.zero : AppMotion.short,
              reverseDuration: disableAnimations
                  ? Duration.zero
                  : AppMotion.short,
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              transitionBuilder: (child, animation) {
                final isExiting = child.key != bannerKey;
                final body = disableAnimations
                    ? child
                    : FadeTransition(
                        opacity: animation,
                        child: SlideTransition(
                          position: Tween<Offset>(
                            begin: const Offset(0, -0.18),
                            end: Offset.zero,
                          ).animate(animation),
                          child: child,
                        ),
                      );
                return ExcludeSemantics(excluding: isExiting, child: body);
              },
              child: _focusBannerText == null
                  ? const SizedBox.shrink(key: ValueKey('focus_banner_empty'))
                  : Padding(
                      key: bannerKey,
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                      child: Semantics(
                        liveRegion: true,
                        child: Container(
                          key: _focusBannerIsRestReady
                              ? const ValueKey('rest_ready_banner')
                              : null,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: c.sageSoft,
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                            border: _focusBannerIsRestReady
                                ? Border.all(
                                    color: c.sage.withValues(alpha: 0.35),
                                  )
                                : null,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_focusBannerIsRestReady) ...[
                                Icon(
                                  Icons.play_arrow_rounded,
                                  size: 15,
                                  color: c.sage,
                                ),
                                const SizedBox(width: 4),
                              ],
                              Flexible(
                                child: Text(
                                  _focusBannerText!,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: c.sage,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    fontFeatures: AppTextStyles.tabular,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
          ),

          // Scrollable center focus content (docks primary action on compact portrait strength)
          Expanded(
            child: LayoutBuilder(
              builder: (context, constraints) => _buildFocusBodyShell(
                constraints: constraints,
                preferDock: preferDockedStrengthAction,
                minDockedBodyHeight: minDockedBodyHeight,
                primaryActionBuilder: (compact) => !timed
                    ? _buildPrimaryActionControl(
                        c,
                        isCompletedSlot: isCompletedSlot,
                        completedActionLabel: completedActionLabel,
                        disableAnimations: disableAnimations,
                        compact: compact,
                        setValues: compact && repeatSetValues
                            ? '${_fmtWeight(currentLoad)} kg × $currentReps 次'
                            : null,
                      )
                    : null,
                bodyBuilder: (minHeight, compact, action) => ConstrainedBox(
                  constraints: BoxConstraints(minHeight: minHeight),
                  child: Column(
                    mainAxisAlignment: compact
                        ? MainAxisAlignment.center
                        : MainAxisAlignment.spaceEvenly,
                    children: [
                      // Exercise identity pill (thumbnail tappable -> demo)
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Semantics(
                                button: true,
                                label: '查看$_exerciseDisplayName动作详情',
                                child: Tooltip(
                                  message: '查看$_exerciseDisplayName动作详情',
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(10),
                                    child: SizedBox(
                                      width: 42,
                                      height: 42,
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          ColoredBox(
                                            color: Colors.white,
                                            child: SizedBox.square(
                                              dimension: 42,
                                              child: ExerciseCover(_exercise),
                                            ),
                                          ),
                                          Positioned.fill(
                                            child: Material(
                                              type: MaterialType.transparency,
                                              child: InkWell(
                                                onTap:
                                                    _openCurrentExerciseDetail,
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
                              Flexible(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _exerciseDisplayName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: c.text,
                                        fontSize: 18,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    AnimatedSwitcher(
                                      duration: disableAnimations
                                          ? Duration.zero
                                          : AppMotion.short,
                                      reverseDuration: disableAnimations
                                          ? Duration.zero
                                          : AppMotion.short,
                                      switchInCurve: Curves.easeOutCubic,
                                      switchOutCurve: Curves.easeInCubic,
                                      layoutBuilder:
                                          (currentChild, previousChildren) =>
                                              Stack(
                                                alignment: Alignment.centerLeft,
                                                children: [
                                                  ...previousChildren,
                                                  ?currentChild,
                                                ],
                                              ),
                                      transitionBuilder: (child, animation) =>
                                          disableAnimations
                                          ? child
                                          : FadeTransition(
                                              opacity: animation,
                                              child: SlideTransition(
                                                position: Tween<Offset>(
                                                  begin: const Offset(0, 0.14),
                                                  end: Offset.zero,
                                                ).animate(animation),
                                                child: child,
                                              ),
                                            ),
                                      child: Text(
                                        setSubtitle,
                                        key: ValueKey(setSubtitle),
                                        style: TextStyle(
                                          color: isCompletedSlot
                                              ? c.sage
                                              : c.muted,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          fontFeatures: AppTextStyles.tabular,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          // On wide screens the same note sits under the demo.
                          if (note.isNotEmpty &&
                              (paneWidth == null || _restActive)) ...[
                            SizedBox(height: compact ? 6 : 8),
                            Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: compact ? 4 : 5,
                              ),
                              decoration: BoxDecoration(
                                color: c.panelSoft,
                                borderRadius: BorderRadius.circular(
                                  AppRadius.md,
                                ),
                              ),
                              child: Text(
                                note,
                                textAlign: TextAlign.center,
                                maxLines: compact ? 2 : 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: c.textSecondary,
                                  fontSize: compact ? 12 : 12.5,
                                  height: 1.35,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),

                      SizedBox(height: compact ? 8 : 16),

                      // Read-only summary for completed slots; full weight editor when active.
                      if (isCompletedSlot)
                        _buildCompletedSetSummary(
                          c,
                          currentLoad: currentLoad,
                          currentReps: currentReps,
                          completedSetsInSlot: completedSetsInSlot,
                        )
                      else if (timed)
                        _SetTimerControls(
                          key: ValueKey(
                            'timed_${_exercise.itemId}_$currentSet',
                          ),
                          timer: _currentTimer,
                          started: _setTimer != null,
                          now: _nowMs,
                          onToggle: _toggleTimer,
                          onAdjust: _adjustTimedTarget,
                          onEdit: _openRepsInputSheet,
                          onReset: () => _confirmTimedAction(reset: true),
                          onLog: _confirmTimedAction,
                          onEffort: _openEffortPicker,
                          enabled: !_adjusting && !_finishing && !_minimizing,
                          compact: constraints.maxHeight < 570,
                          loadLabel: _exercise.isCardio
                              ? null
                              : currentLoad > 0
                              ? '负重 ${_fmtWeight(currentLoad)} kg'
                              : '自重',
                          loadSemanticsLabel: _exercise.isCardio
                              ? null
                              : currentLoad > 0
                              ? '负重 ${_fmtWeight(currentLoad)} kg${_setTimer == null ? '，点按修改重量' : ''}'
                              : '自重${_setTimer == null ? '，点按设置负重' : ''}',
                          onEditLoad: _exercise.isCardio
                              ? null
                              : _openWeightInputSheet,
                        )
                      else ...[
                        AdjustmentScrubber(
                          key: const ValueKey('workout_weight_display'),
                          onStep: _adjusting
                              ? null
                              : (direction) {
                                  final before = _currentLoad;
                                  _setLoad(before + direction * _weightStep);
                                  return before != _currentLoad;
                                },
                          onTap: _adjusting ? null : _openWeightInputSheet,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.baseline,
                              textBaseline: TextBaseline.alphabetic,
                              children: [
                                AnimatedValueText(
                                  _fmtWeight(currentLoad),
                                  slideOffset: 4,
                                  style: TextStyle(
                                    color: c.text,
                                    fontSize: compact ? 56 : 78,
                                    height: 1.0,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: compact ? -2.4 : -3,
                                    fontFeatures: AppTextStyles.tabular,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'kg',
                                  style: TextStyle(
                                    color: c.muted,
                                    fontSize: compact ? 18 : 20,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        SizedBox(height: compact ? 6 : 10),
                        // CNC Machined Rotary Weight Dial flanked by 56dp Repeat Steppers
                        LayoutBuilder(
                          builder: (context, dialBox) {
                            final textScale =
                                MediaQuery.textScalerOf(context).scale(14) / 14;
                            final showDial =
                                (!compact ||
                                    (paneWidth != null && safeHeight >= 630)) &&
                                dialBox.maxWidth >= 248 &&
                                textScale <= 1.35;
                            final dialSize = (dialBox.maxWidth - 136).clamp(
                              112.0,
                              compact ? 112.0 : 142.0,
                            );
                            return Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                _RepeatableCircleButton(
                                  key: const ValueKey('weight_minus_button'),
                                  icon: Icons.remove_rounded,
                                  tooltip: '减少重量',
                                  size: 56,
                                  onStep: _adjusting
                                      ? null
                                      : () => _setLoad(
                                          _currentLoad - _weightStep,
                                        ),
                                ),
                                SizedBox(width: showDial ? 12 : 16),
                                if (showDial)
                                  InstrumentRotaryDial(
                                    key: const ValueKey('workout_rotary_dial'),
                                    size: dialSize,
                                    stepLabel: _fmtWeight(_weightStep),
                                    enabled: !_adjusting,
                                    canStep: (dir) =>
                                        _isCurrentAccount &&
                                        (dir > 0
                                            ? _currentLoad < 500
                                            : _currentLoad > 0),
                                    onStepDelta: (dir) {
                                      if (!_isCurrentAccount) return;
                                      _setLoad(
                                        _currentLoad + dir * _weightStep,
                                      );
                                    },
                                  )
                                else
                                  Flexible(
                                    child: Text(
                                      cap != null && cap.lastLoadKg > 0
                                          ? '上次 ${_fmtWeight(cap.lastLoadKg)} × ${cap.lastReps}'
                                          : '滑动或点按数字',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: c.muted,
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        fontFeatures: AppTextStyles.tabular,
                                      ),
                                    ),
                                  ),
                                SizedBox(width: showDial ? 12 : 16),
                                _RepeatableCircleButton(
                                  key: const ValueKey('weight_plus_button'),
                                  icon: Icons.add_rounded,
                                  tooltip: '增加重量',
                                  size: 56,
                                  onStep: _adjusting
                                      ? null
                                      : () => _setLoad(
                                          _currentLoad + _weightStep,
                                        ),
                                ),
                              ],
                            );
                          },
                        ),
                        SizedBox(height: compact ? 2 : 8),
                        Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 10,
                          runSpacing: 4,
                          children: [
                            if (!compact)
                              Text(
                                cap != null && cap.lastLoadKg > 0
                                    ? '上次 ${_fmtWeight(cap.lastLoadKg)} × ${cap.lastReps}'
                                    : '左右滑动数字或转动旋钮',
                                style: TextStyle(
                                  color: c.muted,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: AppTextStyles.tabular,
                                ),
                              ),
                            GestureDetector(
                              onTap: () {
                                if (!_isCurrentAccount) return;
                                AppHaptics.selection();
                                setState(() {
                                  _weightStep = _weightStep == 5.0
                                      ? 2.5
                                      : _weightStep == 2.5
                                      ? 1.0
                                      : 5.0;
                                });
                              },
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: compact ? 2 : 4,
                                ),
                                decoration: BoxDecoration(
                                  color: c.panelSoft,
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.pill,
                                  ),
                                  border: Border.all(color: c.line),
                                ),
                                child: Text(
                                  '步进 ±${_fmtWeight(_weightStep)} kg',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: c.textSecondary,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    fontFeatures: AppTextStyles.tabular,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (showQuickWeightStarters) ...[
                          SizedBox(height: compact ? 8 : 10),
                          Wrap(
                            spacing: 6,
                            alignment: WrapAlignment.center,
                            children: [10.0, 20.0, 30.0, 40.0].map((w) {
                              return GestureDetector(
                                onTap: _adjusting
                                    ? null
                                    : () {
                                        if (!_isCurrentAccount) return;
                                        AppHaptics.selection();
                                        _setLoad(w);
                                      },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: c.panel,
                                    borderRadius: BorderRadius.circular(
                                      AppRadius.pill,
                                    ),
                                    border: Border.all(color: c.line),
                                  ),
                                  child: Text(
                                    '${w.toInt()} kg',
                                    style: TextStyle(
                                      color: c.textSecondary,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      fontFeatures: AppTextStyles.tabular,
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ],
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 32,
                            vertical: compact ? 7 : 16,
                          ),
                          child: Divider(height: 1, color: c.line),
                        ),
                      ],

                      // Strength repetitions
                      if (!isCompletedSlot && !timed)
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _RepeatableCircleButton(
                              icon: Icons.remove_rounded,
                              tooltip: '减少次数',
                              size: 46,
                              onStep: _adjusting
                                  ? null
                                  : () => _setReps(currentReps - 1),
                            ),
                            const SizedBox(width: 24),
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: GestureDetector(
                                  onTap: _adjusting
                                      ? null
                                      : _openRepsInputSheet,
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.baseline,
                                    textBaseline: TextBaseline.alphabetic,
                                    children: [
                                      AnimatedValueText(
                                        '$currentReps',
                                        slideOffset: 4,
                                        style: TextStyle(
                                          color: c.text,
                                          fontSize: compact ? 40 : 52,
                                          height: 1.0,
                                          fontWeight: FontWeight.w800,
                                          fontFeatures: AppTextStyles.tabular,
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        '次',
                                        style: TextStyle(
                                          color: c.muted,
                                          fontSize: compact ? 16 : 17,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 24),
                            _RepeatableCircleButton(
                              key: const ValueKey('reps_plus_button'),
                              icon: Icons.add_rounded,
                              tooltip: '增加次数',
                              size: 46,
                              onStep: _adjusting
                                  ? null
                                  : () => _setReps(currentReps + 1),
                            ),
                          ],
                        ),

                      if (action != null) ...[
                        const SizedBox(height: 20),
                        action,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Live Collapsed Rest Bar <-> Bottom Action Strip
          AnimatedSwitcher(
            duration: disableAnimations ? Duration.zero : AppMotion.short,
            reverseDuration: disableAnimations
                ? Duration.zero
                : AppMotion.short,
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            // A tap intended for the fading rest controls must not hit
            // a newly exposed set action underneath.
            layoutBuilder: (current, previous) => AbsorbPointer(
              absorbing:
                  !disableAnimations &&
                  !showCollapsedRest &&
                  previous.isNotEmpty,
              child: AnimatedSwitcher.defaultLayoutBuilder(current, previous),
            ),
            transitionBuilder: (child, animation) {
              final isExiting = child.key != activeBottomKey;
              final body = disableAnimations
                  ? child
                  : FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, 0.12),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    );
              return IgnorePointer(
                ignoring: isExiting,
                child: ExcludeSemantics(excluding: isExiting, child: body),
              );
            },
            child: showCollapsedRest
                ? _buildCollapsedRestBar(c)
                : _buildBottomActionStrip(c),
          ),
        ],
      ),
    );
  }

  Widget _buildFocusBodyShell({
    required BoxConstraints constraints,
    required bool preferDock,
    required double minDockedBodyHeight,
    required Widget? Function(bool compact) primaryActionBuilder,
    required Widget Function(
      double minBodyHeight,
      bool compact,
      Widget? inlinePrimaryAction,
    )
    bodyBuilder,
  }) {
    final dockPrimaryAction =
        preferDock && constraints.maxHeight >= minDockedBodyHeight;
    final primaryAction = primaryActionBuilder(dockPrimaryAction);

    if (dockPrimaryAction && primaryAction != null) {
      return Column(
        children: [
          Expanded(
            child: LayoutBuilder(
              builder: (context, bodyConstraints) {
                const topPad = 4.0;
                const bottomPad = 6.0;
                final minBodyHeight =
                    (bodyConstraints.maxHeight - topPad - bottomPad).clamp(
                      0.0,
                      2000.0,
                    );
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, topPad, 20, bottomPad),
                  child: bodyBuilder(minBodyHeight, true, null),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
            child: primaryAction,
          ),
        ],
      );
    }

    const topPad = 8.0;
    const bottomPad = 12.0;
    final minBodyHeight = (constraints.maxHeight - topPad - bottomPad).clamp(
      0.0,
      2000.0,
    );
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, topPad, 20, bottomPad),
      child: bodyBuilder(minBodyHeight, false, primaryAction),
    );
  }

  /// Primary action (check for active set, arrow for completed slot)
  /// paired with its helper label.
  Widget _buildPrimaryActionControl(
    AppPalette c, {
    required bool isCompletedSlot,
    required String completedActionLabel,
    required bool disableAnimations,
    required bool compact,
    required String? setValues,
  }) {
    final icon = Icon(
      _adjusting
          ? Icons.hourglass_top_rounded
          : isCompletedSlot
          ? Icons.arrow_forward_rounded
          : Icons.check_rounded,
      size: setValues != null
          ? 26
          : compact
          ? 36
          : 42,
      color: isCompletedSlot ? c.onAccent : const Color(0xFF0E0D0C),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          button: true,
          enabled: !_adjusting,
          label: isCompletedSlot
              ? completedActionLabel
              : _isFinalSetOfWorkout
              ? '完成最后一组'
              : _exercise.isCardio
              ? '完成有氧'
              : '完成本组',
          child: TactilePress(
            haptic: false,
            pressedScale: 0.92,
            enabled: !_adjusting,
            child: GestureDetector(
              key: const ValueKey('complete_set_button'),
              onTap: _adjusting
                  ? null
                  : isCompletedSlot
                  ? _handleCompletedSlotPrimaryAction
                  : _completeSet,
              onLongPress: _adjusting
                  ? null
                  : isCompletedSlot
                  ? () => _showFocusBanner('这个动作已完成，记录已保留。')
                  : _openEffortPicker,
              child: AnimatedContainer(
                key: ValueKey(setValues != null),
                duration: disableAnimations ? Duration.zero : AppMotion.short,
                curve: Curves.easeOutCubic,
                width: setValues != null
                    ? null
                    : compact
                    ? 68
                    : 84,
                height: compact ? 68 : 84,
                decoration: BoxDecoration(
                  shape: setValues == null
                      ? BoxShape.circle
                      : BoxShape.rectangle,
                  borderRadius: setValues == null
                      ? null
                      : BorderRadius.circular(34),
                  color: isCompletedSlot
                      ? (_adjusting
                            ? c.accent.withValues(alpha: 0.4)
                            : c.accent)
                      : (_adjusting ? c.sage.withValues(alpha: 0.4) : c.sage),
                  boxShadow: [
                    BoxShadow(
                      color: (isCompletedSlot ? c.accent : c.sage).withValues(
                        alpha: 0.28,
                      ),
                      blurRadius: compact ? 16 : 24,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: setValues == null
                    ? icon
                    : Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              icon,
                              const SizedBox(width: 8),
                              Text(
                                setValues,
                                key: const ValueKey('complete_set_values'),
                                style: const TextStyle(
                                  color: Color(0xFF0E0D0C),
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: AppTextStyles.tabular,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
              ),
            ),
          ),
        ),
        SizedBox(height: compact ? 6 : 10),
        Semantics(
          liveRegion: _adjusting,
          child: Text(
            _adjusting
                ? '正在重排剩余训练…'
                : isCompletedSlot
                ? completedActionLabel
                : _isFinalSetOfWorkout
                ? '完成最后一组'
                : _setReaction ??
                      (_exercise.isCardio ? '完成有氧 · 长按标记体感' : '完成本组 · 长按标记体感'),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _adjusting
                  ? c.text
                  : isCompletedSlot
                  ? c.sage
                  : c.muted,
              fontSize: 12.5,
              fontWeight: isCompletedSlot ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBottomActionStrip(AppPalette c) {
    return Padding(
      key: const ValueKey('workout_bottom_action_strip'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: <Widget>[
          _FocusToolChip(
            icon: Icons.play_circle_outline_rounded,
            label: '演示',
            onTap: _openCurrentExerciseDetail,
          ),
          _FocusToolChip(
            icon: Icons.swap_horiz_rounded,
            label: '换动作',
            onTap: _adjusting ? null : _openQuickSwapSheet,
          ),
          _FocusToolChip(
            icon: Icons.format_list_numbered_rounded,
            label: '全部',
            onTap: _adjusting ? null : _showExerciseList,
          ),
          _FocusToolChip(
            key: const ValueKey('workout_adjust_button'),
            icon: _adjusting ? Icons.close_rounded : Icons.tune_rounded,
            label: _adjusting ? '取消重排' : '调整',
            onTap: _adjusting ? _cancelLiveAdjustment : _showUnifiedAdjustSheet,
          ),
        ].map((action) => Expanded(child: action)).toList(),
      ),
    );
  }

  List<InlineSpan> _buildCompletedDurationSpans({
    required int seconds,
    required TextStyle numberStyle,
    required TextStyle unitStyle,
  }) {
    final safeSeconds = seconds < 0 ? 0 : seconds;
    final minutes = safeSeconds ~/ 60;
    final rest = safeSeconds % 60;
    if (minutes == 0) {
      return [
        TextSpan(text: '$rest', style: numberStyle),
        TextSpan(text: ' 秒', style: unitStyle),
      ];
    }
    if (rest == 0) {
      return [
        TextSpan(text: '$minutes', style: numberStyle),
        TextSpan(text: ' 分钟', style: unitStyle),
      ];
    }
    return [
      TextSpan(text: '$minutes', style: numberStyle),
      TextSpan(text: ' 分 ', style: unitStyle),
      TextSpan(text: '$rest', style: numberStyle),
      TextSpan(text: ' 秒', style: unitStyle),
    ];
  }

  Widget _buildCompletedSetSummary(
    AppPalette c, {
    required double currentLoad,
    required int currentReps,
    required int completedSetsInSlot,
  }) {
    final isCardio = _exercise.isCardio;
    final isTimed = _exercise.isTimed;
    final completedSeconds = isTimed ? _completedTimedSeconds : 0;
    final completedLoad = isCardio
        ? 0.0
        : _lastLoggedSetForSlot(_exerciseIndex)?.loadKg ?? currentLoad;
    final hasCompoundDuration =
        isTimed && completedSeconds >= 60 && completedSeconds % 60 != 0;
    final canAddSet =
        !isCardio && math.max(_exercise.sets, completedSetsInSlot) < 8;
    final caption = isTimed && _exercise.sets == 1 && completedLoad <= 0
        ? '已完成时长'
        : '最后一组';
    final numberStyle = TextStyle(
      color: c.text,
      fontSize: hasCompoundDuration || completedLoad > 0 ? 58 : 68,
      height: 1.0,
      fontWeight: FontWeight.w800,
      letterSpacing: -1.5,
      fontFeatures: AppTextStyles.tabular,
    );
    final unitStyle = TextStyle(
      color: c.muted,
      fontSize: 20,
      fontWeight: FontWeight.w600,
    );
    final multiplierStyle = TextStyle(
      color: c.muted,
      fontSize: 26,
      fontWeight: FontWeight.w600,
    );

    return Padding(
      key: const ValueKey('workout_completed_summary'),
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            caption,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: c.muted,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text.rich(
                TextSpan(
                  children: isTimed
                      ? [
                          if (completedLoad > 0) ...[
                            TextSpan(
                              text: _fmtWeight(completedLoad),
                              style: numberStyle,
                            ),
                            TextSpan(text: ' kg', style: unitStyle),
                            TextSpan(text: ' × ', style: multiplierStyle),
                          ],
                          ..._buildCompletedDurationSpans(
                            seconds: completedSeconds,
                            numberStyle: numberStyle,
                            unitStyle: unitStyle,
                          ),
                        ]
                      : completedLoad > 0
                      ? [
                          TextSpan(
                            text: _fmtWeight(completedLoad),
                            style: numberStyle,
                          ),
                          TextSpan(text: ' kg', style: unitStyle),
                          TextSpan(text: ' × ', style: multiplierStyle),
                          TextSpan(text: '$currentReps', style: numberStyle),
                          TextSpan(text: ' 次', style: unitStyle),
                        ]
                      : [
                          TextSpan(text: '$currentReps', style: numberStyle),
                          TextSpan(text: ' 次', style: unitStyle),
                        ],
                ),
                maxLines: 1,
                softWrap: false,
              ),
            ),
          ),
          if (canAddSet) ...[
            const SizedBox(height: 16),
            Text(
              '需要加练？点下方「调整」',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: c.muted,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCollapsedRestBar(AppPalette c) {
    return Padding(
      key: const ValueKey('collapsed_rest_bar'),
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
      child: Material(
        color: c.panel,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: InkWell(
          onTap: () {
            if (!_isCurrentAccount ||
                !_restActive ||
                _finishing ||
                _minimizing) {
              return;
            }
            AppHaptics.selection();
            setState(() => _restFullScreen = true);
          },
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: c.accent.withValues(alpha: 0.55)),
            ),
            child: LayoutBuilder(
              builder: (context, bounds) {
                final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
                final stack = bounds.maxWidth < 76 + 178 * scale;
                final time = Row(
                  children: [
                    Icon(Icons.timer_rounded, color: c.accent, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '休息中 · ${_formatClock(_restRemainingSeconds)}',
                              style: TextStyle(
                                color: c.text,
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                fontFeatures: AppTextStyles.tabular,
                              ),
                            ),
                          ),
                          if (!stack)
                            Text(
                              '点击展开全屏倒计时',
                              style: TextStyle(color: c.muted, fontSize: 11.5),
                            ),
                        ],
                      ),
                    ),
                    if (stack) Icon(Icons.expand_less_rounded, color: c.muted),
                  ],
                );
                final controls = <Widget>[
                  TextButton(
                    onPressed: () => _adjustRestBy(15),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    child: const Text('+15', semanticsLabel: '增加 15 秒'),
                  ),
                  FilledButton(
                    onPressed: _skipRest,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(60, 44),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      shape: const StadiumBorder(),
                    ),
                    child: const Text('跳过', style: TextStyle(fontSize: 13)),
                  ),
                ];
                if (!stack) {
                  return Row(
                    children: [
                      Expanded(child: time),
                      ...controls,
                    ],
                  );
                }
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    time,
                    const SizedBox(height: 6),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      children: controls,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  // --- B4 Full-Screen Rest Countdown View ---

  Widget _buildFullScreenRest(AppPalette c, {required bool disableAnimations}) {
    final isFinal = _restRemainingSeconds > 0 && _restRemainingSeconds <= 3;
    final ringColor = isFinal ? c.danger : c.accent;
    final companionPrompt = _restCompanionPrompt();
    final nextWeight = _currentLoad > 0
        ? '${_fmtWeight(_currentLoad)} kg × '
        : '';

    return GestureDetector(
      key: const ValueKey('workout_rest_fullscreen'),
      behavior: HitTestBehavior.opaque,
      onTap: _skipRest,
      onVerticalDragEnd: (details) {
        if ((details.primaryVelocity ?? 0) > 300) {
          _collapseRestToMiniBar();
        }
      },
      child: Column(
        children: [
          // Top controls (prevent tap-anywhere from firing on buttons)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('rest_collapse_button'),
                  constraints: const BoxConstraints(
                    minWidth: 64,
                    minHeight: 48,
                  ),
                  tooltip: '收起休息计时',
                  onPressed: _collapseRestToMiniBar,
                  icon: Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 28,
                    color: c.textSecondary,
                  ),
                ),
                Expanded(
                  child: Text(
                    '休息 · 点击任意处跳过',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: c.muted,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Tooltip(
                  message: _tickSoundEnabled ? '关闭滴答声' : '开启滴答声',
                  child: TextButton.icon(
                    onPressed: _toggleTickSound,
                    style: TextButton.styleFrom(
                      foregroundColor: _tickSoundEnabled ? c.text : c.muted,
                      minimumSize: const Size(64, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                    ),
                    icon: AnimatedSwitcher(
                      duration: disableAnimations
                          ? Duration.zero
                          : AppMotion.short,
                      child: Icon(
                        _tickSoundEnabled
                            ? Icons.volume_up_rounded
                            : Icons.volume_off_rounded,
                        key: ValueKey(_tickSoundEnabled),
                        size: 19,
                      ),
                    ),
                    label: const Text('滴答', style: TextStyle(fontSize: 12)),
                  ),
                ),
              ],
            ),
          ),

          Expanded(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 228dp Giant Circular Progress Ring (Direction B4!)
                    SizedBox(
                      width: 228,
                      height: 228,
                      child: AnimatedBuilder(
                        animation: _arcController,
                        builder: (context, child) => CustomPaint(
                          painter: _FocusRestRingPainter(
                            progress: _arcController.value,
                            activeColor: ringColor,
                            trackColor: c.panelSoft,
                          ),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(23),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: child,
                              ),
                            ),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            TweenAnimationBuilder<double>(
                              key: ValueKey(
                                isFinal ? _restRemainingSeconds : 0,
                              ),
                              duration: disableAnimations
                                  ? Duration.zero
                                  : const Duration(milliseconds: 340),
                              tween: Tween(
                                begin: isFinal && !disableAnimations
                                    ? 1.07
                                    : 1.0,
                                end: 1.0,
                              ),
                              curve: Curves.easeOutCubic,
                              builder: (context, scale, child) =>
                                  Transform.scale(scale: scale, child: child),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  DotMatrixText(
                                    _formatClock(_restRemainingSeconds),
                                    dotSize: 5.5,
                                    gap: 1.8,
                                    litColor: isFinal ? c.accent : c.text,
                                    animatePop: isFinal,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    _formatClock(_restRemainingSeconds),
                                    style: TextStyle(
                                      color: isFinal ? c.accent : c.muted,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      fontFeatures: AppTextStyles.tabular,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _restCustomized
                                  ? '已记住 $_restConfiguredSeconds 秒'
                                  : '共 $_restConfiguredSeconds 秒',
                              style: TextStyle(
                                color: c.muted,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                fontFeatures: AppTextStyles.tabular,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 14),
                    AnimatedSwitcher(
                      duration: disableAnimations
                          ? Duration.zero
                          : AppMotion.short,
                      reverseDuration: disableAnimations
                          ? Duration.zero
                          : AppMotion.short,
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, animation) => disableAnimations
                          ? child
                          : FadeTransition(opacity: animation, child: child),
                      child: Text(
                        companionPrompt,
                        key: ValueKey(companionPrompt),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: c.textSecondary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(height: 20),

                    // ±15s + Quick Rest Presets (absorbs tap so it doesn't skip!)
                    GestureDetector(
                      onTap: () {},
                      child: Column(
                        children: [
                          Wrap(
                            alignment: WrapAlignment.center,
                            spacing: 12,
                            runSpacing: 8,
                            children: [
                              _RestAdjustPill(
                                label: '−15 秒',
                                onTap: () => _adjustRestBy(-15),
                              ),
                              _RestAdjustPill(
                                label: '＋15 秒',
                                onTap: () => _adjustRestBy(15),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            alignment: WrapAlignment.center,
                            children: const [60, 90, 120, 180].map((sec) {
                              return _RestPresetChip(
                                seconds: sec,
                                selected: _restConfiguredSeconds == sec,
                                onTap: () => _selectRestPreset(sec),
                              );
                            }).toList(),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // Next-Set Preview Card at Bottom (Direction B4!)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 22),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: c.panel,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Border.all(color: c.line),
              ),
              child: Row(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: ColoredBox(
                      color: Colors.white,
                      child: SizedBox.square(
                        dimension: 44,
                        child: ExerciseCover(_exercise),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '下一组 · 第 $_currentSetIndex / ${_exercise.sets} 组',
                          style: TextStyle(
                            color: c.muted,
                            fontSize: 12,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                        const SizedBox(height: 2),
                        DefaultTextStyle.merge(
                          style: TextStyle(
                            color: c.text,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                          child: Wrap(
                            spacing: 5,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                _exerciseDisplayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  _exercise.isTimed
                                      ? '${!_exercise.isCardio ? nextWeight : ''}$_timedLabel'
                                      : '$nextWeight$_currentReps 次',
                                  key: const Key('rest_next_metrics'),
                                  maxLines: 1,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _restCompanionPrompt() {
    if (_restRemainingSeconds <= 3) return '3、2、1，稳住呼吸准备上！';
    if (_restRemainingSeconds <= 15) return '深吸一口气，准备回到器械前';
    return '喝口水，抖抖手臂放松一下';
  }

  String _buildSetReaction({
    required int completedInExercise,
    required int totalInExercise,
  }) {
    if (completedInExercise >= totalInExercise) return '这个动作稳稳收尾，换下一项！';
    if (completedInExercise == totalInExercise - 1) return '只剩最后一组，稳住节奏！';
    if (completedInExercise == 1) return '开局很稳，抖抖手臂准备第二组。';
    return '节奏很好，继续保持。';
  }
}

/// 56dp/46dp tactile circular stepper supporting BOTH single tap AND
/// long-press continuous repeat with gentle haptic feedback.
class _RepeatableCircleButton extends StatefulWidget {
  const _RepeatableCircleButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.size,
    required this.onStep,
  });

  final IconData icon;
  final String tooltip;
  final double size;
  final VoidCallback? onStep;

  @override
  State<_RepeatableCircleButton> createState() =>
      _RepeatableCircleButtonState();
}

class _RepeatableCircleButtonState extends State<_RepeatableCircleButton> {
  Timer? _repeatTimer;
  bool _pressed = false;

  void _startRepeat() {
    final onStep = widget.onStep;
    if (onStep == null) return;
    _repeatTimer?.cancel();
    setState(() => _pressed = true);
    AppHaptics.selection();
    onStep();
    _repeatTimer = Timer.periodic(const Duration(milliseconds: 110), (_) {
      final step = widget.onStep;
      if (step == null) {
        _stopRepeat();
        return;
      }
      AppHaptics.selection();
      step();
    });
  }

  void _stopRepeat() {
    _repeatTimer?.cancel();
    _repeatTimer = null;
    if (_pressed && mounted) setState(() => _pressed = false);
  }

  @override
  void didUpdateWidget(covariant _RepeatableCircleButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onStep == null && (_repeatTimer != null || _pressed)) {
      _stopRepeat();
    }
  }

  @override
  void dispose() {
    _repeatTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = widget.onStep != null;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.tooltip,
      child: GestureDetector(
        onTap: enabled
            ? () {
                AppHaptics.selection();
                widget.onStep?.call();
              }
            : null,
        onLongPressStart: enabled ? (_) => _startRepeat() : null,
        onLongPressEnd: enabled ? (_) => _stopRepeat() : null,
        onLongPressCancel: _stopRepeat,
        child: AnimatedScale(
          scale: _pressed ? 0.90 : 1.0,
          duration: disableAnimations ? Duration.zero : AppMotion.instant,
          child: Container(
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _pressed ? c.lineStrong : c.panelSoft,
              border: Border.all(color: c.line),
            ),
            alignment: Alignment.center,
            child: Icon(
              widget.icon,
              size: widget.size * 0.46,
              color: enabled ? c.text : c.text.withValues(alpha: 0.32),
            ),
          ),
        ),
      ),
    );
  }
}

class _FocusToolChip extends StatelessWidget {
  const _FocusToolChip({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = onTap != null;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 20,
              color: enabled
                  ? c.textSecondary
                  : c.textSecondary.withValues(alpha: 0.35),
            ),
            const SizedBox(height: 3),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: enabled ? c.muted : c.muted.withValues(alpha: 0.35),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Keep the controller alive through the bottom sheet's exit transition.
class _AdjustmentPrompt extends StatefulWidget {
  const _AdjustmentPrompt({required this.onRecord, required this.onSubmit});

  final Future<String?> Function(BuildContext context) onRecord;
  final ValueChanged<String> onSubmit;

  @override
  State<_AdjustmentPrompt> createState() => _AdjustmentPromptState();
}

class _AdjustmentPromptState extends State<_AdjustmentPrompt> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _text,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(hintText: '或输入其他现场变化…'),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              tooltip: '语音输入',
              style: IconButton.styleFrom(
                backgroundColor: c.accentSoft,
                foregroundColor: c.accent,
              ),
              onPressed: () async {
                final transcript = (await widget.onRecord(context))?.trim();
                if (mounted && transcript != null && transcript.isNotEmpty) {
                  _text.text = transcript;
                }
              },
              icon: const Icon(Icons.mic_rounded),
            ),
          ],
        ),
        const SizedBox(height: 12),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _text,
          builder: (context, value, child) {
            final text = value.text.trim();
            return FilledButton(
              onPressed: text.isEmpty ? null : () => widget.onSubmit(text),
              child: child!,
            );
          },
          child: const Text('重排剩余训练'),
        ),
      ],
    );
  }
}

class _RestAdjustPill extends StatelessWidget {
  const _RestAdjustPill({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TactilePress(
      child: Material(
        color: c.panelSoft,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 96),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),

            child: Center(
              widthFactor: 1,
              heightFactor: 1,
              child: Text(
                label,
                style: TextStyle(
                  color: c.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RestPresetChip extends StatelessWidget {
  const _RestPresetChip({
    required this.seconds,
    required this.selected,
    required this.onTap,
  });

  final int seconds;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TactilePress(
      child: Material(
        color: selected ? c.text : Colors.transparent,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(color: selected ? c.text : c.line),
            ),
            child: Text(
              '${seconds}s',
              style: TextStyle(
                color: selected ? c.onText : c.muted,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                fontFeatures: AppTextStyles.tabular,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FocusRestRingPainter extends CustomPainter {
  const _FocusRestRingPainter({
    required this.progress,
    required this.activeColor,
    required this.trackColor,
  });

  final double progress;
  final Color activeColor;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 10;
    const stroke = 10.0;

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = trackColor,
    );

    final remainingFraction = (1.0 - progress).clamp(0.0, 1.0);
    if (remainingFraction > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        remainingFraction * 2 * math.pi,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..color = activeColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _FocusRestRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.trackColor != trackColor;
}

String _fmtWeight(double value) =>
    value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);

String _formatElapsed(int seconds) {
  final m = seconds ~/ 60;
  final r = seconds % 60;
  return '${m.toString().padLeft(2, '0')}:${r.toString().padLeft(2, '0')}';
}

class _DirectNumberSheet<T extends num> extends StatefulWidget {
  const _DirectNumberSheet({
    required this.title,
    this.fieldKey,
    required this.initialText,
    this.hintText,
    required this.suffixText,
    required this.decimal,
    required this.fallbackValue,
    required this.parse,
    required this.presets,
  });

  final String title;
  final Key? fieldKey;
  final String initialText;
  final String? hintText;
  final String suffixText;
  final bool decimal;
  final T fallbackValue;
  final T? Function(String) parse;
  final List<({String label, T value})> presets;

  @override
  State<_DirectNumberSheet<T>> createState() => _DirectNumberSheetState<T>();
}

class _DirectNumberSheetState<T extends num>
    extends State<_DirectNumberSheet<T>> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.title,
                style: TextStyle(
                  color: c.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: widget.fieldKey,
                controller: _controller,
                autofocus: true,
                keyboardType: widget.decimal
                    ? const TextInputType.numberWithOptions(decimal: true)
                    : TextInputType.number,
                textInputAction: TextInputAction.done,
                onSubmitted: (raw) => Navigator.pop(context, widget.parse(raw)),
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: c.text,
                  fontFeatures: AppTextStyles.tabular,
                ),
                decoration: InputDecoration(
                  hintText: widget.hintText,
                  suffixText: widget.suffixText,
                ),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: widget.presets.map((p) {
                  return ActionChip(
                    label: Text(p.label),
                    onPressed: () => Navigator.pop(context, p.value),
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),
              FilledButton(
                onPressed: () => Navigator.pop(
                  context,
                  widget.parse(_controller.text) ?? widget.fallbackValue,
                ),
                child: const Text('确定'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String _formatClock(int seconds) {
  final s = seconds.clamp(0, 600);
  final m = s ~/ 60;
  final r = s % 60;
  return '$m:${r.toString().padLeft(2, '0')}';
}
