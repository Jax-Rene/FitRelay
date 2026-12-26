import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/exercise_catalog.dart';
import '../models/set_timer.dart';
import '../models/workout_record.dart';
import 'account_preferences.dart';
import 'update_service.dart';

/// App-wide coordinator for:
/// 1. Tracking active / minimized workouts so Back minimizes into a persistent
///    mini-bar instead of abruptly ending the session.
/// 2. Syncing live workout & rest countdown state to Android persistent notifications.
/// 3. Holding non-modal update availability without interrupting active workouts.
class ActiveWorkoutCoordinator extends ChangeNotifier {
  ActiveWorkoutCoordinator._() {
    // This process-wide singleton owns the native notification channel.
    AccountPreferences.epochChanges.addListener(_onAccountChanged);
  }

  void _onAccountChanged() {
    if (_isWorkoutScreenOpen || _minimizedSession != null) {
      clearWorkout();
    }
  }

  static final ActiveWorkoutCoordinator instance = ActiveWorkoutCoordinator._();

  static const _notifChannel = MethodChannel(
    'ai.suilian.suilian_ai/workout_notification',
  );
  static const _notifEvents = EventChannel(
    'ai.suilian.suilian_ai/workout_notif_events',
  );
  @visibleForTesting
  static const notificationPermissionAskedKey =
      'workout_notif_permission_asked_v1';

  bool _isWorkoutScreenOpen = false;
  ActiveWorkoutSession? _minimizedSession;
  Future<void> Function(ActiveWorkoutSession)? _persistMinimized;
  int? _minimizedEpoch;
  int? _restTotalSeconds;
  UpdateCheckResult? _pendingUpdate;
  StreamSubscription<dynamic>? _notifEventSub;
  bool _notifPermissionAsked = false;
  bool _notifPermissionRequesting = false;

  final _actionController = StreamController<String>.broadcast();

  /// Stream of notification action strings: `'add_15s'`, `'skip_rest'`, `'open_workout'`.
  Stream<String> get notificationActions => _actionController.stream;

  bool get isWorkoutScreenOpen => _isWorkoutScreenOpen;
  ActiveWorkoutSession? get minimizedSession =>
      _minimizedEpoch == AccountPreferences.currentEpoch
      ? _minimizedSession
      : null;
  int? get restTotalSeconds => _restTotalSeconds;
  UpdateCheckResult? get pendingUpdate => _pendingUpdate;

  bool get hasLiveWorkout => _isWorkoutScreenOpen || minimizedSession != null;

  void ensureEventStreamAttached() {
    if (_notifEventSub != null) return;
    try {
      _notifEventSub = _notifEvents.receiveBroadcastStream().listen((event) {
        if (event is String && event.isNotEmpty) {
          _handleNotificationAction(event);
        }
      }, onError: (_) {});
    } catch (_) {
      // Ignore in widget tests / unsupported platforms.
    }
  }

  void _handleNotificationAction(String action) {
    final session = _minimizedSession;
    if (session != null && !_isWorkoutScreenOpen) {
      final now = clock.now().millisecondsSinceEpoch;
      if (_minimizedEpoch != AccountPreferences.currentEpoch) return;
      if (action == 'add_15s' || action == 'skip_rest') {
        final end = session.restEndsAtMs;
        // Ignore stale controls after the timer has already switched sets.
        if (end == null || end <= now) return;
        final extend = action == 'add_15s';
        final next = session.copyWith(
          restEndsAtMs: extend
              ? now + (end - now + 15000).clamp(1, 600000)
              : null,
          clearRestEndsAt: !extend,
          updatedAtMs: now,
        );
        _minimizedSession = next;
        _restTotalSeconds = !extend
            ? null
            : ((_restTotalSeconds ?? 0) + 15).clamp(15, 600);
        unawaited(_persistMinimized?.call(next));
        final index = next.currentExerciseIndex.clamp(
          0,
          next.plan.exercises.length - 1,
        );
        final exercise = next.plan.exercises[index];
        final reps = next.perExerciseReps[index] ?? exercise.initialReps;
        unawaited(
          syncNotification(
            exerciseName: exerciseDisplayName(
              exercise.slug,
              fallbackName: exercise.name,
            ),
            currentSet: next.perExerciseSetIndex[index] ?? 1,
            totalSets: exercise.sets,
            loadKg: next.perExerciseLoadKg[index] ?? exercise.loadKg,
            reps: reps,
            startedAtMs: next.startedAtMs,
            restEndsAtMs: next.restEndsAtMs,
            timedLabel: exercise.isTimed
                ? '目标 ${formatSetDuration(exercise.timedSeconds(reps))}'
                : null,
          ),
        );
        _safeNotify();
        return;
      }
    }
    _actionController.add(action);
  }

  /// Reuse the existing mini-bar heartbeat. Publish only the transition to
  /// ready rather than rebuilding Home on every second of a long workout.
  void reconcileMinimizedTimer() {
    final session = minimizedSession;
    if (session == null || _isWorkoutScreenOpen) return;
    final now = clock.now().millisecondsSinceEpoch;
    final timer = session.setTimer;
    final rest = session.restEndsAtMs;
    final endedRest = rest != null && rest <= now;
    final done = timer != null && timer.isRunning && timer.isDoneAt(now);
    if (!endedRest && !done) return;
    final next = session.copyWith(
      clearRestEndsAt: endedRest,
      setTimer: done ? timer.pause(now) : timer,
      updatedAtMs: now,
    );
    _minimizedSession = next;
    unawaited(_persistMinimized?.call(next));
    _safeNotify();
  }

  void _safeNotify() {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => notifyListeners());
    } else {
      notifyListeners();
    }
  }

  void markWorkoutOpened() {
    ensureEventStreamAttached();
    _isWorkoutScreenOpen = true;
    _minimizedSession = null;
    _persistMinimized = null;
    _minimizedEpoch = null;
    _safeNotify();
  }

  void minimizeWorkout(
    ActiveWorkoutSession session, {
    int? restTotalSeconds,
    Future<void> Function(ActiveWorkoutSession)? persist,
  }) {
    if (session.plan.exercises.isEmpty) {
      clearWorkout();
      return;
    }
    _isWorkoutScreenOpen = false;
    _minimizedSession = session;
    _persistMinimized = persist;
    _minimizedEpoch = AccountPreferences.currentEpoch;
    _restTotalSeconds = restTotalSeconds;
    _safeNotify();
  }

  void clearWorkout() {
    _isWorkoutScreenOpen = false;
    _minimizedSession = null;
    _persistMinimized = null;
    _minimizedEpoch = null;
    _restTotalSeconds = null;
    unawaited(stopNotification());
    _safeNotify();
  }

  void setPendingUpdate(UpdateCheckResult? result) {
    _pendingUpdate = result;
    _safeNotify();
  }

  void dismissPendingUpdate() {
    if (_pendingUpdate == null) return;
    _pendingUpdate = null;
    _safeNotify();
  }

  @visibleForTesting
  void resetForTest() {
    unawaited(_notifEventSub?.cancel());
    _notifEventSub = null;
    _isWorkoutScreenOpen = false;
    _minimizedSession = null;
    _persistMinimized = null;
    _minimizedEpoch = null;
    _restTotalSeconds = null;
    _pendingUpdate = null;
    _notifPermissionAsked = false;
    _notifPermissionRequesting = false;
  }

  Future<void> requestNotificationPermission() async {
    if (_notifPermissionAsked || _notifPermissionRequesting) return;
    _notifPermissionRequesting = true;
    try {
      SharedPreferences? prefs;
      try {
        prefs = await SharedPreferences.getInstance();
      } on MissingPluginException {
        prefs = null;
      } on PlatformException {
        prefs = null;
      }
      if (prefs?.getBool(notificationPermissionAskedKey) == true) {
        _notifPermissionAsked = true;
        return;
      }
      // Persist asked-once before prompting so force-stop or reopening a
      // session never triggers an automatic repeat OS permission dialog.
      _notifPermissionAsked = true;
      if (prefs != null) {
        await prefs.setBool(notificationPermissionAskedKey, true);
      }
      await _notifChannel.invokeMethod<void>('requestPermission');
    } on MissingPluginException {
      // Ignore in widget tests / unsupported platforms.
    } on PlatformException {
      // Best-effort permission request.
    } finally {
      _notifPermissionRequesting = false;
    }
  }

  Future<void> syncNotification({
    required String exerciseName,
    required int currentSet,
    required int totalSets,
    required double loadKg,
    required int reps,
    required int startedAtMs,
    int? restEndsAtMs,
    int? setEndsAtMs,
    String? timedLabel,
    String? timedStatus,
  }) async {
    try {
      await _notifChannel.invokeMethod<void>('updateWorkoutNotification', {
        'exercise_name': exerciseName,
        'current_set': currentSet,
        'total_sets': totalSets,
        'load_kg': loadKg,
        'reps': reps,
        'started_at_ms': startedAtMs,
        'rest_ends_at_ms': restEndsAtMs,
        'set_ends_at_ms': ?setEndsAtMs,
        'timed_label': ?timedLabel,
        'timed_status': ?timedStatus,
      });
    } on MissingPluginException {
      // Ignore in widget tests / unsupported platforms.
    } on PlatformException {
      // Best-effort notification sync.
    }
  }

  Future<void> stopNotification() async {
    try {
      await _notifChannel.invokeMethod<void>('stopWorkoutNotification');
    } on MissingPluginException {
      // Ignore in widget tests / unsupported platforms.
    } on PlatformException {
      // Best-effort cleanup.
    }
  }
}
