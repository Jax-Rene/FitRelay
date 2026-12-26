import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/workout_record.dart';
import 'update_service.dart';

/// App-wide coordinator for:
/// 1. Tracking active / minimized workouts so Back minimizes into a persistent
///    mini-bar instead of abruptly ending the session.
/// 2. Syncing live workout & rest countdown state to Android persistent notifications.
/// 3. Holding non-modal update availability without interrupting active workouts.
class ActiveWorkoutCoordinator extends ChangeNotifier {
  ActiveWorkoutCoordinator._();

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
  int? _restTotalSeconds;
  UpdateCheckResult? _pendingUpdate;
  StreamSubscription<dynamic>? _notifEventSub;
  bool _notifPermissionAsked = false;
  bool _notifPermissionRequesting = false;

  final _actionController = StreamController<String>.broadcast();

  /// Stream of notification action strings: `'add_15s'`, `'skip_rest'`, `'open_workout'`.
  Stream<String> get notificationActions => _actionController.stream;

  bool get isWorkoutScreenOpen => _isWorkoutScreenOpen;
  ActiveWorkoutSession? get minimizedSession => _minimizedSession;
  int? get restTotalSeconds => _restTotalSeconds;
  UpdateCheckResult? get pendingUpdate => _pendingUpdate;

  bool get hasLiveWorkout => _isWorkoutScreenOpen || _minimizedSession != null;

  void ensureEventStreamAttached() {
    if (_notifEventSub != null) return;
    try {
      _notifEventSub = _notifEvents.receiveBroadcastStream().listen(
        (event) {
          if (event is String && event.isNotEmpty) {
            _handleNotificationAction(event);
          }
        },
        onError: (_) {},
      );
    } catch (_) {
      // Ignore in widget tests / unsupported platforms.
    }
  }

  void _handleNotificationAction(String action) {
    final session = _minimizedSession;
    if (session != null && !_isWorkoutScreenOpen) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (action == 'add_15s' && session.restEndsAtMs != null) {
        final nextEnd = (session.restEndsAtMs! > now
                ? session.restEndsAtMs!
                : now) +
            15000;
        _minimizedSession = ActiveWorkoutSession(
          sessionId: session.sessionId,
          plan: session.plan,
          startedAtMs: session.startedAtMs,
          currentExerciseIndex: session.currentExerciseIndex,
          perExerciseSetIndex: session.perExerciseSetIndex,
          perExerciseLoadKg: session.perExerciseLoadKg,
          perExerciseReps: session.perExerciseReps,
          perExerciseRestSeconds: session.perExerciseRestSeconds,
          completedSetLogs: session.completedSetLogs,
          skippedExerciseIndices: session.skippedExerciseIndices,
          restEndsAtMs: nextEnd,
          updatedAtMs: now,
        );
        if (_restTotalSeconds != null) {
          _restTotalSeconds = _restTotalSeconds! + 15;
        }
        notifyListeners();
      } else if (action == 'skip_rest') {
        _minimizedSession = ActiveWorkoutSession(
          sessionId: session.sessionId,
          plan: session.plan,
          startedAtMs: session.startedAtMs,
          currentExerciseIndex: session.currentExerciseIndex,
          perExerciseSetIndex: session.perExerciseSetIndex,
          perExerciseLoadKg: session.perExerciseLoadKg,
          perExerciseReps: session.perExerciseReps,
          perExerciseRestSeconds: session.perExerciseRestSeconds,
          completedSetLogs: session.completedSetLogs,
          skippedExerciseIndices: session.skippedExerciseIndices,
          restEndsAtMs: null,
          updatedAtMs: now,
        );
        notifyListeners();
      }
    }
    _actionController.add(action);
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
    _safeNotify();
  }

  void minimizeWorkout(
    ActiveWorkoutSession session, {
    int? restTotalSeconds,
  }) {
    if (session.plan.exercises.isEmpty) {
      clearWorkout();
      return;
    }
    _isWorkoutScreenOpen = false;
    _minimizedSession = session;
    _restTotalSeconds = restTotalSeconds;
    _safeNotify();
  }

  void clearWorkout() {
    _isWorkoutScreenOpen = false;
    _minimizedSession = null;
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
    _isWorkoutScreenOpen = false;
    _minimizedSession = null;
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
