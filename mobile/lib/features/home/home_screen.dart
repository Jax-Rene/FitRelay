import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';

import '../../models/coach_memory.dart';
import '../../models/course_pack.dart';
import '../../models/exercise_catalog.dart';
import '../../models/exercise_preset.dart';
import '../../models/training_intent.dart';
import '../../models/training_time_zone.dart';
import '../../models/user_profile.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_record.dart';
import '../../services/account_preferences.dart';
import '../../services/active_workout_coordinator.dart';
import '../../services/api_client.dart';
import '../../services/checkin_parser.dart';
import '../../services/environment_service.dart';
import '../../services/health_connect_service.dart';
import '../../services/local_planner.dart';
import '../../services/local_store.dart';
import '../../services/update_service.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/coach_companion.dart';
import '../../widgets/course_pack_cover.dart';
import '../../widgets/exercise_cover.dart';
import '../../widgets/kimo_floating_chat.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/plan_thinking_sheet.dart';
import '../../widgets/update_dialog.dart';
import '../account/account_screen.dart';
import '../course_packs/course_packs_screen.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../history/history_screen.dart';
import '../plan/plan_screen.dart';
import '../summary/summary_screen.dart';
import '../workout/workout_screen.dart';
import 'today_board.dart';
import 'today_plan.dart';

/// A live plan while ready, with existing recovery and completion states.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.date,
    this.onLogout,
    this.environmentService,
    this.healthService,
    this.initialHealthSnapshot,
    this.apiClient,
    this.voiceInputService,
    this.updateService,
    this.autoCheckUpdate = true,
    this.autoUpdateCooldown = const Duration(seconds: 60),
    this.store,
    this.embeddedInShell = false,
    this.onSwitchTab,
    this.onRestoreWorkout,
  });

  final DateTime? date;
  final Future<void> Function()? onLogout;
  final EnvironmentService? environmentService;
  final HealthConnectService? healthService;
  final HealthSnapshot? initialHealthSnapshot;
  final ApiClient? apiClient;
  final VoiceInputService? voiceInputService;
  final UpdateService? updateService;
  final bool autoCheckUpdate;
  final Duration autoUpdateCooldown;
  final FitRelayStore? store;
  final bool embeddedInShell;
  final ValueChanged<int>? onSwitchTab;
  final ValueChanged<String>? onRestoreWorkout;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  TrainingTimeZone _zone = const TrainingTimeZone.system();
  DateTime get _today => _zone.at(widget.date ?? clock.now());
  Timer? _midnightTimer;
  int? _dayStartMs;
  Duration? _dayOffset;

  bool _calendarChanged(TrainingTimeZone zone) =>
      _dayStartMs != null &&
      (zone != _zone ||
          zone.todayStartMs != _dayStartMs ||
          zone.now().timeZoneOffset != _dayOffset);

  void _watchDayBoundary() {
    _midnightTimer?.cancel();
    if (widget.date != null) return;
    final now = clock.now();
    // The next regional midnight may be less or more than 24 hours away.
    final delay = _zone.midnight(now, addDays: 1).difference(now);
    _midnightTimer = Timer(delay, () {
      if (mounted) FitRelayStore.revision.value++;
    });
  }

  bool _loading = false;
  WorkoutPlanningContext? _planning;
  List<WorkoutRecord> _records = const [];
  List<WorkoutCoursePack> _coursePacks = const [];
  late final List<WorkoutCoursePack> _starterPacks = buildStarterCoursePacks();
  ActiveWorkoutSession? _activeSession;
  WorkoutPlan? _todayCachedPlan;
  EnvironmentSnapshot? _environment;
  HealthConnectStatus? _healthStatus;
  HealthSnapshot? _healthSnapshot;
  CoachGreetingResult? _coachGreeting;
  String? _lastGreetingCacheKey;
  bool _greetingFetching = false;
  bool _restoringGreeting = true;
  bool _authorizingHealth = false;
  int _localStateSeq = 0;
  int _environmentCheckSeq = 0;
  int _environmentLoadSeq = 0;
  int _environmentLoadedEpoch = -1;
  bool? _lastWeatherSyncEnabled;
  bool _pendingPermissionRecheck = false;
  bool _environmentLoading = false;
  bool _environmentRetryOnResume = false;
  int _healthLoadSeq = 0;
  int _healthLoadedEpoch = -1;
  int _greetingSeq = 0;
  int _accountEpoch = AccountPreferences.currentEpoch;
  int _memoryCount = 0;

  late final EnvironmentService _environmentService =
      widget.environmentService ?? LiveEnvironmentService();
  late final HealthConnectService _healthService =
      widget.healthService ?? const MethodChannelHealthConnectService();
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late final ApiClient _apiClient =
      widget.apiClient ?? ApiClient(store: _store);
  late final VoiceInputService _voiceInputService =
      widget.voiceInputService ?? const MethodChannelVoiceInputService();
  late final UpdateService _updateService =
      widget.updateService ?? UpdateService(baseUrl: _apiClient.baseUrl);

  bool _wasPaused = false;
  bool _checkingAutoUpdate = false;
  bool _updateDialogVisible = false;
  bool _launchingCoursePack = false;
  DateTime? _lastUpdateCheckAt;
  bool _coordinatorHadLiveWorkout = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.initialHealthSnapshot != null) {
      _healthSnapshot = widget.initialHealthSnapshot;
    }
    final coordinator = ActiveWorkoutCoordinator.instance;
    _coordinatorHadLiveWorkout = coordinator.hasLiveWorkout;
    FitRelayStore.revision.addListener(_onStoreChanged);
    coordinator.addListener(_onCoordinatorChanged);
    _restore();
    if (widget.autoCheckUpdate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _checkForUpdateSilently();
        }
      });
    }
  }

  bool _tabActive = true;
  bool _warmingImages = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    if (active && !_warmingImages) {
      _warmingImages = true;
      for (final asset in const ['cover', 'panorama', 'studio', 'kimo']) {
        unawaited(
          precacheImage(AssetImage('assets/today/$asset.webp'), context),
        );
      }
    }
    final becameActive = active && !_tabActive;
    _tabActive = active;
    // Permissions or per-account consent can change in a different tab.
    if (becameActive) {
      unawaited(_loadLocalState());
      unawaited(_loadHealthData().then((_) => _refreshCoachGreeting()));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _wasPaused = true;
    } else if (state == AppLifecycleState.resumed) {
      if (_calendarChanged(_zone)) {
        FitRelayStore.revision.value++;
      } else {
        _watchDayBoundary();
        unawaited(_loadHealthData().then((_) => _refreshCoachGreeting()));
      }
      unawaited(_syncEnvironmentForState(recheckPermission: true));
      if (widget.autoCheckUpdate && _wasPaused) {
        _wasPaused = false;
        _checkForUpdateSilently(fromResume: true);
      }
    }
  }

  bool _resetForAccountEpochChange() {
    final epoch = AccountPreferences.currentEpoch;
    if (_accountEpoch == epoch) return false;
    _accountEpoch = epoch;
    _restoringGreeting = false;
    _localStateSeq++;
    _environmentCheckSeq++;
    _environmentLoadSeq++;
    _environmentLoadedEpoch = -1;
    _lastWeatherSyncEnabled = null;
    _environmentLoading = false;
    _environmentRetryOnResume = false;
    _pendingPermissionRecheck = false;
    _healthLoadSeq++;
    _healthLoadedEpoch = -1;
    _greetingSeq++;
    _greetingFetching = false;
    _lastGreetingCacheKey = null;
    _coordinatorHadLiveWorkout =
        ActiveWorkoutCoordinator.instance.hasLiveWorkout;
    void clearVisibleState() {
      _zone = const TrainingTimeZone.system();
      _dayStartMs = null;
      _midnightTimer?.cancel();
      _coachGreeting = null;
      _environment = null;
      _records = const [];
      _planning = null;
      _loading = false;
      _coursePacks = const [];
      _activeSession = null;
      _todayCachedPlan = null;
      _memoryCount = 0;
      if (widget.initialHealthSnapshot == null) {
        _healthStatus = null;
        _healthSnapshot = null;
      }
    }

    if (mounted) {
      setState(clearVisibleState);
    } else {
      clearVisibleState();
    }
    return true;
  }

  void _onStoreChanged() {
    if (!mounted) return;
    final epochChanged = _resetForAccountEpochChange();
    if (AccountPreferences.isTransitioning) return;
    unawaited(_loadLocalState());
    unawaited(_syncEnvironmentForState());
    if (epochChanged || _healthLoadedEpoch != _accountEpoch) {
      unawaited(_loadHealthData());
    }
  }

  ActiveWorkoutSession? get _currentMinimizedSession =>
      ActiveWorkoutCoordinator.instance.minimizedSession;

  ActiveWorkoutSession? get _currentPersistedActiveSession {
    if (AccountPreferences.isTransitioning ||
        _accountEpoch != AccountPreferences.currentEpoch) {
      return null;
    }
    final session = _activeSession;
    if (session == null || session.plan.exercises.isEmpty) return null;
    return session;
  }

  void _onCoordinatorChanged() {
    if (!mounted) return;
    final epochChanged = _resetForAccountEpochChange();
    final coordinator = ActiveWorkoutCoordinator.instance;
    final isNowLive = coordinator.hasLiveWorkout;
    final endedLiveWorkout = _coordinatorHadLiveWorkout && !isNowLive;
    _coordinatorHadLiveWorkout = isNowLive;

    if (epochChanged) {
      // Stale UI state is already cleared; avoid reading storage mid-transition
      // and let the post-switch store revision reload the settled account.
      return;
    }

    if (AccountPreferences.isTransitioning) {
      setState(() {});
      return;
    }

    if (endedLiveWorkout) {
      // Clear cached active session before reloading so restoring and finishing
      // a workout from the tab shell mini-bar never shows stale recovery UI.
      setState(() {
        _activeSession = null;
      });
      unawaited(_loadLocalState());
      return;
    }

    setState(() {});
  }

  @override
  void dispose() {
    _midnightTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    FitRelayStore.revision.removeListener(_onStoreChanged);
    ActiveWorkoutCoordinator.instance.removeListener(_onCoordinatorChanged);
    super.dispose();
  }

  Future<void> _checkForUpdateSilently({bool fromResume = false}) async {
    if (_checkingAutoUpdate || _updateDialogVisible) return;
    if (ActiveWorkoutCoordinator.instance.isWorkoutScreenOpen) return;
    final lastCheck = _lastUpdateCheckAt;
    if (fromResume &&
        lastCheck != null &&
        DateTime.now().difference(lastCheck) < widget.autoUpdateCooldown) {
      return;
    }
    _checkingAutoUpdate = true;
    try {
      final result = await _updateService.checkForUpdate();
      if (result != null) {
        _lastUpdateCheckAt = DateTime.now();
      }
      if (!mounted || result == null || !result.hasUpdate) return;
      ActiveWorkoutCoordinator.instance.setPendingUpdate(result);
    } catch (_) {
      // Ignore offline/transient failures.
    } finally {
      _checkingAutoUpdate = false;
    }
  }

  Future<void> _restore() async {
    // Wait for one consistent local snapshot, instead of first requesting a
    // greeting without health data and then discarding it on every tab visit.
    final epoch = AccountPreferences.currentEpoch;
    try {
      await Future.wait([
        _loadLocalState(),
        _syncEnvironmentForState(),
        _loadHealthData(),
      ]);
    } finally {
      _restoringGreeting = false;
    }
    if (!mounted || epoch != AccountPreferences.currentEpoch) return;
    // The app already starts a sync when restoring or signing in. A fast
    // response can finish before the embedded home completes local reads.
    if (!widget.embeddedInShell && _store.hasRemoteSync) {
      unawaited(_store.syncWithRemote());
    }
    unawaited(_refreshCoachGreeting());
  }

  Future<void> _loadLocalState() async {
    if (AccountPreferences.isTransitioning) return;
    final epoch = AccountPreferences.currentEpoch;
    final requestSeq = ++_localStateSeq;
    final now = widget.date ?? clock.now();
    final results = await Future.wait([
      _store.loadRecords(),
      _store.loadActiveSession(),
      _store.loadLastIntent(),
      _store.loadCoursePacks(),
      _store.loadProfile(),
      _store.loadMuscleStates(),
      _store.loadTodayCachedPlan(now: now),
      _store.loadMemories(),
      _store.loadCapabilities(),
      _store.loadExercisePresets(),
      _store.loadTrainingTimeZone(),
    ]);
    if (!mounted ||
        AccountPreferences.isTransitioning ||
        epoch != AccountPreferences.currentEpoch ||
        requestSeq != _localStateSeq) {
      return;
    }
    final loadedSession = results[1] as ActiveWorkoutSession?;
    final validSession =
        loadedSession != null && loadedSession.plan.exercises.isNotEmpty
        ? loadedSession
        : null;
    if (loadedSession != null && validSession == null) {
      unawaited(_store.clearActiveSession());
    }
    final loadedIntent = results[2] as TrainingIntent?;
    final loadedCachedPlan = results[6] as WorkoutPlan?;
    final validCachedPlan =
        loadedCachedPlan != null && loadedCachedPlan.exercises.isNotEmpty
        ? loadedCachedPlan
        : null;
    final records = results[0] as List<WorkoutRecord>;
    final memories = results[7] as List<CoachMemory>;
    final preferences = await _store.loadExercisePreferences(records: records);
    if (!mounted ||
        AccountPreferences.isTransitioning ||
        epoch != AccountPreferences.currentEpoch ||
        requestSeq != _localStateSeq) {
      return;
    }
    final zone = results[10] as TrainingTimeZone;
    final calendarChanged = _calendarChanged(zone);
    setState(() {
      if (calendarChanged) {
        _greetingSeq++;
        _coachGreeting = null;
        _lastGreetingCacheKey = null;
        _greetingFetching = false;
        _healthSnapshot = widget.initialHealthSnapshot;
      }
      _zone = zone;
      _dayStartMs = zone.todayStartMs;
      _dayOffset = zone.now().timeZoneOffset;
      _records = records;
      _activeSession = validSession;
      _coursePacks = results[3] as List<WorkoutCoursePack>;
      _todayCachedPlan = validCachedPlan;
      _memoryCount = memories.length;
      _planning = WorkoutPlanningContext(
        profile: results[4] as UserProfile,
        parsedCheckIn: TodayOptions(
          minutes: loadedIntent?.availableMinutes ?? 40,
          energy: loadedIntent?.energyLevel ?? 3,
        ).checkIn,
        daysSinceLastWorkout: records.firstOrNull?.daysSinceCompletion(
          now,
          zone: zone,
        ),
        memories: memories.where((m) => m.status == 'confirmed').toList(),
        capabilities: results[8] as Map<String, ExerciseCapability>,
        exercisePresets: results[9] as Map<String, ExerciseTrainingPreset>,
        muscleStates: results[5] as List<MuscleState>,
        frequentSlugs: preferences.frequentSlugs,
        dislikedSlugs: preferences.dislikedSlugs,
      );
    });

    _watchDayBoundary();
    if (calendarChanged) await _loadHealthData();
    unawaited(_refreshCoachGreeting());
  }

  Future<({bool allowed, bool explicitlyEnabled})> _weatherSyncState() async {
    final prefs = await AccountPreferences.resolve();
    if (prefs.isSignedOut) {
      return (allowed: false, explicitlyEnabled: false);
    }
    final explicit = prefs.getBool(FitRelayStore.weatherSyncEnabledKey);
    if (explicit != null) {
      return (allowed: explicit, explicitlyEnabled: explicit);
    }
    final legacyTestAllowed =
        widget.environmentService != null &&
        prefs.mode == AccountStorageMode.unscopedLegacy;
    return (allowed: legacyTestAllowed, explicitlyEnabled: false);
  }

  bool _clearEnvironmentState({
    required int epoch,
    required bool epochChanged,
    required bool? wasEnabled,
  }) {
    _environmentLoadSeq++;
    _environmentLoadedEpoch = epoch;
    _lastWeatherSyncEnabled = false;
    _environmentLoading = false;
    _environmentRetryOnResume = false;
    final shouldReset =
        _environment != null ||
        wasEnabled == true ||
        (epochChanged &&
            (_coachGreeting != null || _lastGreetingCacheKey != null));
    if (shouldReset) {
      setState(() {
        _environment = null;
        _coachGreeting = null;
        _lastGreetingCacheKey = null;
        _greetingSeq++;
      });
    }
    return shouldReset;
  }

  Future<void> _handleRevokedWeatherPermission({
    required int epoch,
    required bool epochChanged,
    required bool? wasEnabled,
    required bool explicitlyEnabled,
  }) async {
    final shouldReset = _clearEnvironmentState(
      epoch: epoch,
      epochChanged: epochChanged,
      wasEnabled: wasEnabled,
    );
    if (explicitlyEnabled) {
      await _store.saveWeatherSyncEnabled(false, expectedEpoch: epoch);
    }
    if (!mounted ||
        AccountPreferences.isTransitioning ||
        epoch != AccountPreferences.currentEpoch) {
      return;
    }
    if (shouldReset && !_restoringGreeting) {
      unawaited(_refreshCoachGreeting());
    }
  }

  /// Never auto-triggers the OS location permission dialog on startup.
  /// Only loads or refreshes weather when opted in (or in legacy isolated
  /// widget tests with an injected EnvironmentService and unset preference).
  Future<void> _syncEnvironmentForState({
    bool recheckPermission = false,
  }) async {
    if (recheckPermission) _pendingPermissionRecheck = true;
    if (AccountPreferences.isTransitioning) return;
    final needsRecheck = _pendingPermissionRecheck;
    final epoch = AccountPreferences.currentEpoch;
    final checkSeq = ++_environmentCheckSeq;
    final state = await _weatherSyncState();
    if (!mounted ||
        AccountPreferences.isTransitioning ||
        epoch != AccountPreferences.currentEpoch ||
        checkSeq != _environmentCheckSeq) {
      return;
    }

    final epochChanged = _environmentLoadedEpoch != epoch;
    final wasEnabled = _lastWeatherSyncEnabled;

    if (!state.allowed) {
      _pendingPermissionRecheck = false;
      final shouldReset = _clearEnvironmentState(
        epoch: epoch,
        epochChanged: epochChanged,
        wasEnabled: wasEnabled,
      );
      if (shouldReset && !_restoringGreeting) {
        unawaited(_refreshCoachGreeting());
      }
      return;
    }

    final alreadyLoaded = !epochChanged && wasEnabled == true;
    // Avoid re-locating on unrelated store revisions for the same account.
    if (alreadyLoaded && !needsRecheck) return;

    final envService = _environmentService;
    if (envService is LiveEnvironmentService) {
      final revoked = await envService.isPermissionExplicitlyRevoked();
      if (!mounted ||
          AccountPreferences.isTransitioning ||
          epoch != AccountPreferences.currentEpoch ||
          checkSeq != _environmentCheckSeq) {
        return;
      }
      _pendingPermissionRecheck = false;
      if (revoked) {
        await _handleRevokedWeatherPermission(
          epoch: epoch,
          epochChanged: epochChanged,
          wasEnabled: wasEnabled,
          explicitlyEnabled: state.explicitlyEnabled,
        );
        return;
      }
    } else {
      _pendingPermissionRecheck = false;
    }
    // Retry once on foreground resume only when the previous attempt failed
    // for a non-revocation reason and no usable snapshot is available.
    final shouldRetryOnResume =
        needsRecheck &&
        _environmentRetryOnResume &&
        _environment == null &&
        !_environmentLoading;
    if (alreadyLoaded && !shouldRetryOnResume) return;

    final requestSeq = ++_environmentLoadSeq;
    _environmentLoadedEpoch = epoch;
    _lastWeatherSyncEnabled = true;
    _environmentLoading = true;
    _environmentRetryOnResume = false;
    if (epochChanged && _environment != null) {
      setState(() => _environment = null);
    }

    bool isStale() =>
        !mounted ||
        AccountPreferences.isTransitioning ||
        epoch != AccountPreferences.currentEpoch ||
        requestSeq != _environmentLoadSeq;

    try {
      EnvironmentSnapshot? cached;
      try {
        cached = await envService.cached();
      } catch (_) {
        cached = null;
      }
      if (isStale() || !(await _weatherSyncState()).allowed || isStale()) {
        return;
      }
      if (cached != null) {
        setState(() => _environment = cached);
        if (!_restoringGreeting) unawaited(_refreshCoachGreeting());
      }
      try {
        final fresh = await envService.refresh();
        if (isStale() || !(await _weatherSyncState()).allowed || isStale()) {
          return;
        }
        setState(() => _environment = fresh);
        if (!_restoringGreeting) unawaited(_refreshCoachGreeting());
      } on EnvironmentException catch (error) {
        if (isStale()) return;
        if (!error.permissionRevoked) {
          if (_environment == null) {
            _environmentRetryOnResume = true;
          }
          return;
        }
        final latestState = await _weatherSyncState();
        if (isStale() || !latestState.allowed) return;
        await _handleRevokedWeatherPermission(
          epoch: epoch,
          epochChanged: false,
          wasEnabled: true,
          explicitlyEnabled: latestState.explicitlyEnabled,
        );
      } catch (_) {
        // Quietly ignore; never spam SnackBars across tabs.
        if (!isStale() && _environment == null) {
          _environmentRetryOnResume = true;
        }
      }
    } finally {
      if (requestSeq == _environmentLoadSeq) {
        _environmentLoading = false;
      }
    }
  }

  HealthSnapshot? get _authorizedHealthSnapshot {
    final snapshot = _healthSnapshot;
    if (snapshot == null || !snapshot.hasAnyData) return null;
    if (widget.initialHealthSnapshot != null) return snapshot;
    final status = _healthStatus;
    if (status == null || !status.isAvailable || !status.granted) return null;
    return snapshot;
  }

  bool get _isHealthPartial {
    final status = _healthStatus;
    return status != null &&
        status.isAvailable &&
        status.granted &&
        !status.grantedAll;
  }

  bool get _isHealthPendingAccountConsent {
    final status = _healthStatus;
    return status != null &&
        status.isAvailable &&
        !status.granted &&
        status.needsAccountConsent;
  }

  String _healthSnapshotSignature(HealthSnapshot? snapshot) {
    if (snapshot == null || !snapshot.hasAnyData) return 'none';
    final sleepBucket = snapshot.sleep == null
        ? 'ns'
        : '${snapshot.sleep!.totalMinutes ~/ 60}';
    return '${sleepBucket}_${snapshot.stepsToday ?? 'x'}_${snapshot.workoutsLast7DaysCount}_${snapshot.restingHeartRateBpm ?? 'x'}_${snapshot.activeCaloriesToday ?? 'x'}';
  }

  Future<void> _loadHealthData() async {
    if (widget.initialHealthSnapshot != null ||
        AccountPreferences.isTransitioning) {
      return;
    }
    final epoch = AccountPreferences.currentEpoch;
    final requestSeq = ++_healthLoadSeq;
    _healthLoadedEpoch = epoch;
    final previousSig = _healthSnapshotSignature(_authorizedHealthSnapshot);
    final previousStatus = _healthStatus;

    HealthConnectStatus status;
    try {
      status = await _healthService.getStatus();
    } catch (_) {
      status = HealthConnectStatus.unavailable;
    }
    if (!mounted ||
        AccountPreferences.isTransitioning ||
        epoch != AccountPreferences.currentEpoch ||
        requestSeq != _healthLoadSeq) {
      if (_healthLoadedEpoch == epoch &&
          (AccountPreferences.isTransitioning ||
              epoch != AccountPreferences.currentEpoch)) {
        _healthLoadedEpoch = -1;
      }
      return;
    }

    if (!status.isAvailable || !status.granted) {
      final hadData = _healthSnapshot != null;
      setState(() {
        _healthStatus = status;
        _healthSnapshot = null;
        if (hadData) {
          _coachGreeting = null;
          _lastGreetingCacheKey = null;
          _greetingSeq++;
        }
      });
      if (hadData) {
        unawaited(_store.clearCachedCoachGreeting());
        unawaited(_refreshCoachGreeting());
      }
      return;
    }

    // Clear previous snapshot immediately if permissions narrowed so revoked
    // metrics do not linger while fresh authorized metrics are fetched.
    final narrowed =
        previousStatus != null &&
        previousStatus.granted &&
        !status.grantedAll &&
        (previousStatus.grantedAll ||
            (previousStatus.grantedPermissions?.any(
                  (permission) => !status.allowsPermission(permission),
                ) ??
                false));
    setState(() {
      _healthStatus = status;
      if (narrowed) {
        _healthSnapshot = null;
        _coachGreeting = null;
        _lastGreetingCacheKey = null;
        _greetingSeq++;
      }
    });
    if (narrowed) {
      unawaited(_store.clearCachedCoachGreeting());
    }

    HealthSnapshot? fresh;
    try {
      fresh = await _healthService.readRecentSummary();
    } catch (_) {
      fresh = null;
    }
    if (!mounted ||
        AccountPreferences.isTransitioning ||
        epoch != AccountPreferences.currentEpoch ||
        requestSeq != _healthLoadSeq) {
      if (_healthLoadedEpoch == epoch &&
          (AccountPreferences.isTransitioning ||
              epoch != AccountPreferences.currentEpoch)) {
        _healthLoadedEpoch = -1;
      }
      return;
    }

    final nextSnapshot = (fresh != null && fresh.hasAnyData) ? fresh : null;
    final nextSig = _healthSnapshotSignature(nextSnapshot);
    final changed = narrowed || previousSig != nextSig;
    setState(() {
      _healthStatus = status;
      _healthSnapshot = nextSnapshot;
      if (changed) {
        _coachGreeting = null;
        _lastGreetingCacheKey = null;
        _greetingSeq++;
      }
    });
    if (changed && !_restoringGreeting) {
      // The persisted entry already includes the health scope in its key.
      // Do not delete a matching same-account entry on the initial read.
      await _store.clearCachedCoachGreeting();
      if (mounted &&
          !AccountPreferences.isTransitioning &&
          epoch == AccountPreferences.currentEpoch) {
        unawaited(_refreshCoachGreeting());
      }
    }
  }

  Future<void> _connectHealth() async {
    if (_authorizingHealth) return;
    AppHaptics.selection();
    _authorizingHealth = true;
    try {
      await authorizeHealthConnectWithConsent(
        context: context,
        healthService: _healthService,
        onRefresh: _loadHealthData,
        getCurrentStatus: () => _healthStatus,
      );
    } finally {
      _authorizingHealth = false;
    }
  }

  Future<void> _refreshCoachGreeting() async {
    if (_restoringGreeting || !mounted || !_tabActive) return;
    if (_resetForAccountEpochChange()) {
      if (AccountPreferences.isTransitioning) return;
      unawaited(_loadLocalState());
      unawaited(_syncEnvironmentForState());
      unawaited(_loadHealthData());
      return;
    }
    if (AccountPreferences.isTransitioning) return;
    final epoch = AccountPreferences.currentEpoch;
    final zone = _zone;
    final today = _today;
    final latest = _records.firstOrNull;
    final hasToday =
        latest != null &&
        DateUtils.isSameDay(_zone.at(latest.completedAt), today);
    final bucket = today.hour ~/ 4;
    final health = _authorizedHealthSnapshot;
    final cloudHealthEnabled = await _store.loadHealthCloudSharingEnabled();
    final weatherEnabled = await _store.loadWeatherSyncEnabled();
    if (!mounted ||
        AccountPreferences.isTransitioning ||
        epoch != AccountPreferences.currentEpoch ||
        zone != _zone) {
      return;
    }
    final healthSig = _healthSnapshotSignature(health);
    final cacheHealthKey = cloudHealthEnabled ? 'hc1_$healthSig' : 'hc0';
    final effectiveWeather = weatherEnabled ? _environment?.weatherLabel : null;
    final cacheWeatherKey = weatherEnabled
        ? 'w1_${effectiveWeather ?? "none"}'
        : 'w0';
    final noteKey = latest?.selfNote?.trim() ?? '';
    final cacheKey =
        '${today.year}-${today.month}-${today.day}_b${bucket}_${latest?.id ?? "none"}_${hasToday ? 1 : 0}_${cacheHealthKey}_${cacheWeatherKey}_${noteKey.hashCode}';

    if (_lastGreetingCacheKey == cacheKey &&
        (_coachGreeting != null || _greetingFetching)) {
      return;
    }
    final requestSeq = ++_greetingSeq;
    final keyChanged =
        _lastGreetingCacheKey != null && _lastGreetingCacheKey != cacheKey;
    _lastGreetingCacheKey = cacheKey;
    if (keyChanged && _coachGreeting != null) {
      setState(() => _coachGreeting = null);
    }

    final cached = await _store.loadCachedCoachGreeting(cacheKey);
    if (!mounted ||
        AccountPreferences.isTransitioning ||
        epoch != AccountPreferences.currentEpoch ||
        requestSeq != _greetingSeq) {
      return;
    }
    if (cached != null) {
      final parsed = CoachGreetingResult.fromJson(cached);
      if (parsed.greeting.isNotEmpty) {
        setState(() => _coachGreeting = parsed);
        return;
      }
    }

    if (!_store.hasRemoteSync && widget.apiClient == null) return;
    _greetingFetching = true;
    try {
      final daysSince = latest?.daysSinceCompletion(today, zone: _zone);
      final top = _topLiftFromRecord(latest);
      final healthCtx = health?.toApiContext();
      final lastWorkout = latest == null
          ? null
          : <String, dynamic>{
              if (latest.planTitle != null && latest.planTitle!.isNotEmpty)
                'title': latest.planTitle,
              'completed_sets': latest.completedSets,
              if (latest.moodTag != null && latest.moodTag!.isNotEmpty)
                'mood_tag': latest.moodTag,
              if (latest.selfNote != null && latest.selfNote!.isNotEmpty)
                'self_note': latest.selfNote,
              if (top != null) 'top_exercise': top.$1,
              if (top != null) 'top_load_kg': top.$2,
            };
      final result = await _apiClient.fetchCoachGreeting(
        localHour: today.hour,
        hasTodayWorkout: hasToday,
        daysSinceLastWorkout: daysSince,
        weather: effectiveWeather,
        healthContext: healthCtx,
        lastWorkout: lastWorkout,
        healthService: widget.initialHealthSnapshot != null
            ? null
            : _healthService,
      );
      bool stale() =>
          !mounted ||
          AccountPreferences.isTransitioning ||
          epoch != AccountPreferences.currentEpoch ||
          requestSeq != _greetingSeq;
      if (stale() ||
          await _store.loadWeatherSyncEnabled() != weatherEnabled ||
          stale()) {
        return;
      }
      setState(() => _coachGreeting = result);
      if (result.source == 'ai' &&
          await _store.loadHealthCloudSharingEnabled() == cloudHealthEnabled &&
          await _store.loadWeatherSyncEnabled() == weatherEnabled &&
          !stale()) {
        await _store.saveCachedCoachGreeting(cacheKey, result.toJson());
      }
    } finally {
      if (requestSeq == _greetingSeq) {
        _greetingFetching = false;
      }
    }
  }

  (String, double)? _topLiftFromRecord(WorkoutRecord? record) {
    if (record == null || record.setLogs.isEmpty) return null;
    CompletedSetLog? best;
    for (final log in record.setLogs) {
      if (log.loadKg <= 0) continue;
      if (best == null || log.loadKg > best.loadKg) best = log;
    }
    if (best == null) return null;
    final name = exerciseDisplayName(
      best.exerciseSlug,
      fallbackName: best.exerciseName,
    );
    return (name, best.loadKg);
  }

  Future<void> _saveIntent(ParsedCheckIn input) => _store.saveLastIntent(
    TrainingIntent(
      rawText: input.rawText,
      summary: input.toSummaryText(),
      availableMinutes: input.availableMinutes,
      energyLevel: input.energyLevel,
      wantedFocus: input.wantedFocus,
      avoidedFocus: input.avoidedFocus,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    ),
  );

  Future<void> _startPreview(WorkoutPlan plan, ParsedCheckIn input) async {
    if (_loading ||
        _launchingCoursePack ||
        input.isHighRisk ||
        plan.exercises.isEmpty) {
      return;
    }
    final epoch = _accountEpoch;
    final planning = _planning;
    bool active() =>
        mounted &&
        _tabActive &&
        !AccountPreferences.isTransitioning &&
        epoch == AccountPreferences.currentEpoch &&
        ModalRoute.isCurrentOf(context) == true;
    if (!active()) return;
    setState(() => _loading = true);
    try {
      final conflict = await checkWorkoutStartCardioConflict(plan, _store);
      if (!active() || !mounted || _planning != planning) return;
      if (conflict != WorkoutStartCardioConflict.none) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(workoutStartCardioConflictMessage(conflict))),
        );
        return;
      }
      if (await offerExistingWorkout(context, _store, _apiClient)) return;
      if (!active() || _planning != planning) return;
      await _saveIntent(input);
      if (!active() || !mounted || _planning != planning) return;
      AppHaptics.setComplete();
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) =>
              WorkoutScreen(plan: plan, store: _store, apiClient: _apiClient),
        ),
      );
      if (mounted && epoch == AccountPreferences.currentEpoch) {
        await _loadLocalState();
      }
    } finally {
      if (mounted && epoch == AccountPreferences.currentEpoch) {
        setState(() => _loading = false);
      }
    }
  }

  Future<PlanGenerationResult> _buildInstantLocalPlan(
    ParsedCheckIn snapshot,
  ) async {
    final profile = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    final capabilities = await _store.loadCapabilities();
    final presets = await _store.loadExercisePresets();
    final muscleStates = await _store.loadMuscleStates();
    final records = await _store.loadRecords();
    final prefs = await _store.loadExercisePreferences(records: records);
    final daysSince = records.firstOrNull?.daysSinceCompletion(
      _today,
      zone: _zone,
    );
    return const LocalWorkoutPlanner().generate(
      WorkoutPlanningContext(
        profile: profile,
        parsedCheckIn: snapshot,
        daysSinceLastWorkout: daysSince,
        memories: memories,
        capabilities: capabilities,
        muscleStates: muscleStates,
        exercisePresets: presets,
        frequentSlugs: prefs.frequentSlugs,
        dislikedSlugs: prefs.dislikedSlugs,
        fallbackNotice: '已快速切换离线方案，训练数据同样完整记录。',
      ),
    );
  }

  void _showActiveWorkoutGuardNotice({required bool isMinimized}) {
    final message = isMinimized ? '请从底部继续当前训练，结束后再开练' : '请先继续或放弃上次训练';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _generate([ParsedCheckIn? input]) async {
    if (_loading ||
        _launchingCoursePack ||
        !_tabActive ||
        AccountPreferences.isTransitioning ||
        _accountEpoch != AccountPreferences.currentEpoch) {
      return;
    }
    final minimized = _currentMinimizedSession;
    if (minimized != null || _currentPersistedActiveSession != null) {
      _showActiveWorkoutGuardNotice(isMinimized: minimized != null);
      return;
    }
    AppHaptics.selection();
    // Freeze the check-in intent at tap/submit time so thinking UI, API,
    // offline fallback, and saved lastIntent never diverge across awaits.
    final snapshot = input ?? _planning!.parsedCheckIn;
    final recentWorkoutCount = _records.length;

    final epoch = AccountPreferences.currentEpoch;
    setState(() => _loading = true);
    try {
      final cloudHealthEnabled = await _store.loadHealthCloudSharingEnabled();
      if (!mounted) return;
      if (epoch != AccountPreferences.currentEpoch ||
          !_tabActive ||
          ModalRoute.isCurrentOf(context) != true) {
        setState(() => _loading = false);
        return;
      }
      final authorizedHealth = _authorizedHealthSnapshot;
      final result = await showPlanThinkingSheet(
        context,
        minutes: snapshot.availableMinutes,
        requestText: input?.rawText,
        energyLevel: snapshot.energyLevel,
        healthSnapshot: cloudHealthEnabled ? authorizedHealth : null,
        recentWorkoutCount: recentWorkoutCount,
        fallbackTask: () => _buildInstantLocalPlan(snapshot),
        task: () => _apiClient.generatePlanResult(
          snapshot.rawText,
          overrideMinutes: snapshot.availableMinutes,
          overrideEnergy: snapshot.energyLevel,
          avoidedFocus: snapshot.avoidedFocus.isEmpty
              ? null
              : snapshot.avoidedFocus,
          healthSnapshot: authorizedHealth,
          healthService: widget.initialHealthSnapshot != null
              ? null
              : _healthService,
        ),
      );
      if (!mounted) return;
      setState(() => _loading = false);
      if (result == null || epoch != AccountPreferences.currentEpoch) return;

      switch (result) {
        case StopGuidanceResult(:final message):
          await showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('今天先休息'),
              content: Text(message),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('知道了'),
                ),
              ],
            ),
          );
        case WorkoutPlanResult(:final plan):
          await _saveIntent(snapshot);
          if (!mounted || epoch != AccountPreferences.currentEpoch) return;
          if (plan.exercises.isNotEmpty) {
            await _store.saveTodayCachedPlan(plan, now: widget.date);
          }
          if (!mounted || epoch != AccountPreferences.currentEpoch) return;
          await _openPlan(plan);
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('计划生成失败，请稍后重试')));
    }
  }

  Future<void> _openPlan(WorkoutPlan plan) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            PlanScreen(plan: plan, store: _store, apiClient: _apiClient),
      ),
    );
    await _loadLocalState();
  }

  Future<void> _resumeActiveSession() async {
    final epoch = AccountPreferences.currentEpoch;
    if (epoch != _accountEpoch) return;
    if (_currentMinimizedSession != null) {
      _showActiveWorkoutGuardNotice(isMinimized: true);
      return;
    }
    final session = _currentPersistedActiveSession;
    if (session == null) {
      if (_activeSession != null && _accountEpoch == epoch) {
        ActiveWorkoutCoordinator.instance.clearWorkout();
        await _store.clearActiveSession();
        if (mounted && epoch == AccountPreferences.currentEpoch) {
          await _loadLocalState();
        }
      }
      return;
    }
    AppHaptics.selection();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WorkoutScreen(
          plan: session.plan,
          resumeSession: session,
          store: _store,
          apiClient: _apiClient,
        ),
      ),
    );
    if (mounted && epoch == AccountPreferences.currentEpoch) {
      await _loadLocalState();
    }
  }

  Future<void> _cancelTodayPlan(WorkoutPlan plan) async {
    final epoch = _accountEpoch;
    bool current() =>
        mounted &&
        epoch == AccountPreferences.currentEpoch &&
        !AccountPreferences.isTransitioning &&
        !_loading &&
        !ActiveWorkoutCoordinator.instance.hasLiveWorkout &&
        _currentPersistedActiveSession == null &&
        _todayCachedPlan?.id == plan.id;
    if (!current()) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('取消今日计划？'),
        content: Text('移除「${plan.title}」后，可以重新安排今天的训练。课程包和训练记录都会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('保留计划'),
          ),
          TextButton(
            key: const ValueKey('confirm_cancel_today_plan'),
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: context.colors.danger),
            child: const Text('取消今日计划'),
          ),
        ],
      ),
    );
    if (confirm != true || !current()) return;
    final removed = await _store.cancelTodayPlan(plan, now: widget.date);
    if (!mounted || epoch != AccountPreferences.currentEpoch) return;
    await _loadLocalState();
    if (!mounted || epoch != AccountPreferences.currentEpoch) return;
    // Leave the fixed start button reachable while the result is announced.
    final media = MediaQuery.of(context);
    final panels = TrainingPanels.resolve(context, media.size.width);
    final right = panels?.hinged == true
        ? media.padding.right + panels!.right + panels.gap + 16
        : 16.0;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          margin: EdgeInsets.fromLTRB(16, 0, right, 80),
          duration: const Duration(seconds: 2),
          content: Text(removed ? '已取消今日计划' : '计划已更新，请重新确认'),
        ),
      );
  }

  Future<void> _discardActiveSession() async {
    final epoch = AccountPreferences.currentEpoch;
    final expected = _currentPersistedActiveSession;
    if (expected == null ||
        epoch != _accountEpoch ||
        _currentMinimizedSession != null) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃未完成的训练？'),
        content: const Text('放弃后将清空当前恢复进度。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('放弃', style: TextStyle(color: context.colors.danger)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      if (!mounted ||
          epoch != AccountPreferences.currentEpoch ||
          _currentMinimizedSession != null ||
          ActiveWorkoutCoordinator.instance.isWorkoutScreenOpen ||
          _currentPersistedActiveSession?.sessionId != expected.sessionId) {
        return;
      }
      ActiveWorkoutCoordinator.instance.clearWorkout();
      await _store.clearActiveSession();
      if (mounted && epoch == AccountPreferences.currentEpoch) {
        await _loadLocalState();
      }
    }
  }

  Future<void> _openRecord(WorkoutRecord record) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SummaryScreen.fromRecord(
          record,
          store: _store,
          apiClient: _apiClient,
        ),
      ),
    );
    await _loadLocalState();
  }

  Future<void> _launchCoursePack(
    WorkoutCoursePack pack, {
    required bool startImmediately,
  }) async {
    if (_launchingCoursePack) return;
    final minimized = _currentMinimizedSession;
    if (startImmediately &&
        (minimized != null || _currentPersistedActiveSession != null)) {
      AppHaptics.selection();
      _showActiveWorkoutGuardNotice(isMinimized: minimized != null);
      return;
    }
    _launchingCoursePack = true;
    final epoch = AccountPreferences.currentEpoch;
    try {
      AppHaptics.selection();
      final presets = await _store.loadExercisePresets();
      final capabilities = await _store.loadCapabilities();
      if (!mounted ||
          epoch != AccountPreferences.currentEpoch ||
          (startImmediately &&
              (_currentMinimizedSession != null ||
                  _currentPersistedActiveSession != null))) {
        return;
      }
      final plan = pack.toWorkoutPlan(
        presets: presets,
        capabilities: capabilities,
      );
      await openCoursePackPlan(
        context: context,
        pack: pack,
        plan: plan,
        store: _store,
        apiClient: _apiClient,
        startImmediately: startImmediately,
      );
      if (mounted && epoch == AccountPreferences.currentEpoch) {
        await _loadLocalState();
      }
    } finally {
      _launchingCoursePack = false;
    }
  }

  Future<void> _openUpdateDialog(UpdateCheckResult result) async {
    if (_updateDialogVisible) return;
    _updateDialogVisible = true;
    try {
      await showUpdateDialog(
        context,
        result: result,
        updateService: _updateService,
      );
      ActiveWorkoutCoordinator.instance.dismissPendingUpdate();
    } finally {
      _updateDialogVisible = false;
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _page(context, constraints.maxWidth),
  );

  Widget _page(BuildContext context, double viewportWidth) {
    final c = context.colors;
    final today = _today;
    final latest = _records.firstOrNull;
    final todayRecord =
        latest != null &&
            DateUtils.isSameDay(_zone.at(latest.completedAt), today)
        ? latest
        : null;
    final hasTodayRecord = todayRecord != null;
    final minimizedSession = _currentMinimizedSession;
    final activeSession = minimizedSession ?? _currentPersistedActiveSession;
    final isMinimizedActive = minimizedSession != null;
    final activeStatus = activeSession == null
        ? null
        : _activeSessionStatus(c, activeSession);

    final daysSince = latest?.daysSinceCompletion(today, zone: _zone);
    const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    final weekday = weekdays[today.weekday - 1];
    final topMeta = isMinimizedActive
        ? '$weekday · 动作 ${(minimizedSession.currentExerciseIndex + 1).clamp(1, minimizedSession.plan.exercises.length)}/${minimizedSession.plan.exercises.length}'
        : activeSession != null
        ? '$weekday · 已保存训练进度'
        : daysSince == null
        ? '$weekday · 开启首次训练'
        : daysSince == 0
        ? '$weekday · 今日已记录'
        : '$weekday · 距上次训练 $daysSince 天';

    final pendingUpdate = ActiveWorkoutCoordinator.instance.pendingUpdate;
    final ready = activeSession == null && !hasTodayRecord;
    final usingCustomPacks = _coursePacks.isNotEmpty;
    final displayPacks = usingCustomPacks
        ? _coursePacks.take(3).toList()
        : _starterPacks.take(3).toList();
    final authorizedHealth = _authorizedHealthSnapshot;
    final healthSummaryParts = <String>[
      if (authorizedHealth?.sleep != null)
        '睡眠 ${authorizedHealth!.sleep!.formattedDuration}',
      if (authorizedHealth?.stepsToday != null)
        '今日 ${authorizedHealth!.stepsToday} 步',
      if (authorizedHealth != null &&
          authorizedHealth.workoutsLast7DaysCount > 0)
        '近 7 天运动 ${authorizedHealth.workoutsLast7DaysCount} 次',
      if (authorizedHealth?.restingHeartRateBpm != null)
        '静息心率 ${authorizedHealth!.restingHeartRateBpm} bpm',
    ];

    // Keep the same workout state as the device folds and unfolds.
    final width = viewportWidth - MediaQuery.paddingOf(context).horizontal;
    final panels = TrainingPanels.resolve(context, viewportWidth);
    final split = panels != null;
    final inset = ((width - 680) / 2).clamp(20.0, double.infinity);
    final hero = activeSession != null
        ? _buildResumeHero(
            c,
            activeSession,
            status: activeStatus!,
            isMinimized: isMinimizedActive,
          )
        : hasTodayRecord
        ? _buildCompletedHero(c, todayRecord)
        : const SizedBox.shrink();
    final training = activeSession != null && !isMinimizedActive
        ? _CancelSwipe(
            key: ValueKey('discard_${activeSession.sessionId}'),
            label: '放弃本次进度',
            onCancel: _discardActiveSession,
            child: ColoredBox(color: c.background, child: hero),
          )
        : hero;
    final libraryEntry = <Widget>[
      const SizedBox(height: 18),
      // Exercise Library single clean row
      InkWell(
        onTap: () => Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => ExerciseLibraryScreen(store: _store),
          ),
        ),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            color: c.panel,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: c.line),
          ),
          child: Row(
            children: [
              Icon(Icons.menu_book_outlined, size: 20, color: c.muted),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '动作库',
                      style: TextStyle(
                        color: c.text,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      '${exerciseCatalog.length} 个动作演示与个人重量记忆',
                      style: TextStyle(
                        color: c.muted,
                        fontSize: 12,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: c.muted),
            ],
          ),
        ),
      ),
    ];
    final utilities = <Widget>[
      // Quick course packs row
      Row(
        children: [
          Text(
            usingCustomPacks ? '我的课程包' : '常用训练',
            style: TextStyle(
              color: c.text,
              fontSize: split && ready ? 16 : 15,
              fontWeight: split && ready ? FontWeight.w800 : FontWeight.w700,
            ),
          ),
          const Spacer(),
          TextButton(
            onPressed: () async {
              if (widget.embeddedInShell && widget.onSwitchTab != null) {
                widget.onSwitchTab!(1);
                return;
              }
              await Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) =>
                      CoursePacksScreen(store: _store, apiClient: _apiClient),
                ),
              );
              await _loadLocalState();
            },
            style: TextButton.styleFrom(
              foregroundColor: c.muted,
              minimumSize: const Size(48, 36),
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
            child: const Text('全部 ›', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
      const SizedBox(height: 8),
      if (split)
        Column(
          key: const ValueKey('home_pack_list'),
          children: [
            for (final (index, pack) in displayPacks.indexed) ...[
              if (index > 0) const SizedBox(height: 10),
              _WidePackTile(
                apiClient: _store.hasRemoteSync ? _apiClient : widget.apiClient,
                key: ValueKey('home_pack_tile_$index'),
                index: index,
                pack: pack,
                onOpen: () => _launchCoursePack(pack, startImmediately: false),
                onStart: pack.exercises.isEmpty
                    ? null
                    : () => _launchCoursePack(pack, startImmediately: true),
              ),
            ],
          ],
        )
      else
        LayoutBuilder(
          builder: (context, constraints) {
            const tileGap = 10.0;
            final availableWidth = constraints.maxWidth;
            final textScale = (MediaQuery.textScalerOf(context).scale(14) / 14)
                .clamp(1.0, 3.0);
            final safeMax = availableWidth > 0
                ? availableWidth.floorToDouble()
                : 0.0;
            // Show two complete tiles across common 360-460dp phones while
            // preserving readability on very narrow displays or large text.
            final twoUpWidth = ((availableWidth - tileGap) / 2).floorToDouble();
            final minReadableWidth = textScale > 1.35 ? 168.0 : 148.0;
            final tileWidth = twoUpWidth
                .clamp(minReadableWidth, 212.0)
                .clamp(0.0, safeMax)
                .toDouble();
            final tileHeight = 128.0 + 74.0 * textScale;
            return SizedBox(
              height: tileHeight,
              child: ListView.separated(
                key: const ValueKey('home_pack_list'),
                scrollDirection: Axis.horizontal,
                itemCount: displayPacks.length,
                separatorBuilder: (_, _) => const SizedBox(width: tileGap),
                itemBuilder: (context, index) {
                  final pack = displayPacks[index];
                  return _CompactPackTile(
                    apiClient: _store.hasRemoteSync
                        ? _apiClient
                        : widget.apiClient,
                    key: ValueKey('home_pack_tile_$index'),
                    openKey: ValueKey('home_pack_open_$index'),
                    startKey: ValueKey('home_pack_start_$index'),
                    width: displayPacks.length == 1
                        ? availableWidth
                        : tileWidth,
                    pack: pack,
                    onTap: () =>
                        _launchCoursePack(pack, startImmediately: false),
                    onStart: pack.exercises.isEmpty
                        ? null
                        : () => _launchCoursePack(pack, startImmediately: true),
                  );
                },
              ),
            );
          },
        ),

      if (!split) ...libraryEntry,

      if (latest != null && !hasTodayRecord) ...[
        const SizedBox(height: 18),
        Row(
          children: [
            Text(
              '最近一次',
              style: TextStyle(
                color: c.text,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            const Spacer(),
            TextButton(
              onPressed: () {
                if (widget.embeddedInShell && widget.onSwitchTab != null) {
                  widget.onSwitchTab!(2);
                  return;
                }
                Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => HistoryScreen(
                      records: _records,
                      store: _store,
                      apiClient: _apiClient,
                    ),
                  ),
                );
              },
              style: TextButton.styleFrom(
                foregroundColor: c.muted,
                minimumSize: const Size(48, 36),
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              child: const Text('全部 ›', style: TextStyle(fontSize: 13)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        _RecentSessionTile(
          record: latest,
          date: _zone.at(latest.completedAt),
          onTap: () => _openRecord(latest),
        ),
      ],
    ];

    final banner = pendingUpdate == null
        ? null
        : _UpdateBanner(
            result: pendingUpdate,
            onTap: () => _openUpdateDialog(pendingUpdate),
            onDismiss: ActiveWorkoutCoordinator.instance.dismissPendingUpdate,
          );
    final status = LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final topMetaStyle = TextStyle(
          color: split && ready ? c.text : c.muted,
          fontSize: split && ready ? 14 : 12.5,
          height: split && ready ? 1.5 : 1.35,
          fontWeight: FontWeight.w600,
          fontFeatures: AppTextStyles.tabular,
        );
        final metaSubStyle = TextStyle(
          color: c.muted,
          fontSize: split && ready ? 13 : 11.5,
          height: split && ready ? 1.5 : 1.35,
          fontFeatures: AppTextStyles.tabular,
        );
        final healthActionStyle = TextStyle(
          color: c.accent,
          fontSize: 11.5,
          height: 1.35,
          fontWeight: FontWeight.w600,
        );
        final kimoLabelStyle = TextStyle(
          color: c.text,
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
        );

        final envParts = _environment == null
            ? const <String>[]
            : <String>[
                    _environment!.locationLabel,
                    _environment!.weatherLabel,
                    _environment!.humidityLabel,
                  ]
                  .map((part) => part.trim())
                  .where((part) => part.isNotEmpty)
                  .toList();
        final showHealthConnect =
            _healthStatus != null &&
            _healthStatus!.isAvailable &&
            !_healthStatus!.granted;
        final healthConnectParts = _isHealthPendingAccountConsent
            ? const ['本设备已授权健康数据', '确认当前账号读取']
            : const ['连接 Android 健康'];
        const healthPartialParts = ['已开启部分健康权限', '补充授权'];

        final kimoButton = Semantics(
          button: true,
          excludeSemantics: true,
          label: '打开 Kimo 教练对话',
          child: InkWell(
            key: const ValueKey('home_kimo_button'),
            onTap: () {
              AppHaptics.selection();
              showKimoChatSheet(context, store: _store, apiClient: _apiClient);
            },
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: c.panel,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: c.line),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CoachCompanionAvatar(
                    mood: _coachGreeting?.mood ?? CoachMood.wave,
                    size: 26,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'Kimo',
                    maxLines: 1,
                    softWrap: false,
                    style: kimoLabelStyle,
                  ),
                  if (_memoryCount > 0) ...[
                    const SizedBox(width: 5),
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: c.sage,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );

        Widget buildAccountButton() => IconButton(
          tooltip: '个人中心',
          onPressed: () async {
            await Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => AccountScreen(
                  onLogout: widget.onLogout ?? () async {},
                  healthService: _healthService,
                  updateService: _updateService,
                  store: _store,
                  apiClient: _apiClient,
                ),
              ),
            );
            if (mounted) {
              unawaited(_loadHealthData());
            }
          },
          icon: const Icon(Icons.person_outline_rounded, size: 22),
        );

        final actions = Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!ready) kimoButton,
            if (!widget.embeddedInShell) buildAccountButton(),
          ],
        );
        final heading = Text(topMeta, style: topMetaStyle);
        final healthAction = showHealthConnect
            ? healthConnectParts
            : _isHealthPartial
            ? healthPartialParts
            : const <String>[];

        // Keep related readings together when wrapping at large font sizes.
        Widget status(List<String> parts, TextStyle style) => Text(
          AppTextStyles.groupedLines(context, parts, style, maxWidth),
          style: style,
        );
        final secondary = <Widget>[
          if (envParts.isNotEmpty) status(envParts, metaSubStyle),
          if (healthSummaryParts.isNotEmpty)
            status(healthSummaryParts, metaSubStyle),
          if (healthAction.isNotEmpty)
            Semantics(
              button: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _connectHealth,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: status(healthAction, healthActionStyle),
                ),
              ),
            ),
        ];

        // Let Flutter measure the actual date and actions. Longer health
        // and weather rows can use the entire width below the heading.
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            OverflowBar(
              alignment: MainAxisAlignment.spaceBetween,
              spacing: 8,
              overflowSpacing: 8,
              children: [heading, actions],
            ),
            for (final line in secondary) ...[
              SizedBox(height: split && ready ? 6 : 2),
              line,
            ],
          ],
        );
      },
    );
    if (ready) {
      final planning = _planning;
      if (planning == null) {
        // Clear all account-specific content during an account handoff.
        // The next store revision supplies the newly selected profile.
        return const Scaffold(
          body: Center(
            child: CoachCompanionAvatar(size: 72, semanticLabel: '正在准备训练'),
          ),
        );
      }
      final companion =
          _coachGreeting ??
          buildLocalCoachGreeting(
            localHour: today.hour,
            hasTodayWorkout: false,
            daysSinceLastWorkout: daysSince,
            weather: _environment?.weatherLabel,
            sleepMinutes: _authorizedHealthSnapshot?.sleep?.totalMinutes,
            lastSelfNote: latest?.selfNote,
          );
      final limitation = planning.profile.limitation;
      final recencyLabel = daysSince == null
          ? '首次训练'
          : daysSince == 0
          ? '今日已练'
          : '距上次训练 $daysSince 天';
      final envSummary = _environment == null
          ? ''
          : <String>[
              _environment!.locationLabel.trim(),
              _environment!.weatherLabel.trim(),
            ].where((part) => part.isNotEmpty).join(' ');
      final healthBrief = authorizedHealth?.sleep != null
          ? '睡眠 ${authorizedHealth!.sleep!.formattedDuration}'
          : authorizedHealth?.stepsToday != null
          ? '今日 ${authorizedHealth!.stepsToday} 步'
          : authorizedHealth?.restingHeartRateBpm != null
          ? '静息心率 ${authorizedHealth!.restingHeartRateBpm} bpm'
          : '';
      final coverMeta = <String>[
        recencyLabel,
        if (envSummary.isNotEmpty) envSummary,
        if (healthBrief.isNotEmpty) healthBrief,
      ];
      final showHealthConnect =
          _healthStatus != null &&
          _healthStatus!.isAvailable &&
          !_healthStatus!.granted;
      final healthActionParts = showHealthConnect
          ? (_isHealthPendingAccountConsent
                ? const ['本设备已授权健康数据', '确认当前账号读取']
                : const ['连接 Android 健康'])
          : _isHealthPartial
          ? const ['已开启部分健康权限', '补充授权']
          : const <String>[];
      final hasLimitation = limitation.isNotEmpty && limitation != '暂无';
      final hasInfoHeader =
          healthActionParts.isNotEmpty ||
          !widget.embeddedInShell ||
          hasLimitation;
      return TodayBoard(
        key: ValueKey(_accountEpoch),
        planning: planning,
        saved: _todayCachedPlan,
        api: _apiClient,
        store: _store,
        voice: _voiceInputService,
        date: today,
        meta: coverMeta,
        // A single margin for the banner, posters and both lower columns.
        panels: panels?.inset(width < 640 ? 10 : 16),
        busy: _loading,
        onStart: _startPreview,
        onGenerate: _generate,
        onOpenPlan: _openPlan,
        onCancelSaved: _cancelTodayPlan,
        onCalendar: () {
          if (widget.onSwitchTab != null) {
            widget.onSwitchTab!(2);
          } else {
            Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => HistoryScreen(
                  records: _records,
                  store: _store,
                  apiClient: _apiClient,
                ),
              ),
            );
          }
        },
        banner: banner,
        utilities: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: utilities,
        ),
        information: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!widget.embeddedInShell)
              Align(
                alignment: Alignment.centerRight,
                child: IconButton(
                  tooltip: '个人中心',
                  onPressed: () async {
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => AccountScreen(
                          onLogout: widget.onLogout ?? () async {},
                          healthService: _healthService,
                          updateService: _updateService,
                          store: _store,
                          apiClient: _apiClient,
                        ),
                      ),
                    );
                    if (mounted) {
                      unawaited(_loadHealthData());
                    }
                  },
                  icon: const Icon(Icons.person_outline_rounded, size: 22),
                ),
              ),
            if (healthActionParts.isNotEmpty)
              LayoutBuilder(
                builder: (context, constraints) {
                  final style = TextStyle(
                    color: c.accent,
                    fontSize: 11.5,
                    height: 1.35,
                    fontWeight: FontWeight.w600,
                  );
                  return Semantics(
                    button: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _connectHealth,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          AppTextStyles.groupedLines(
                            context,
                            healthActionParts,
                            style,
                            constraints.maxWidth,
                          ),
                          style: style,
                        ),
                      ),
                    ),
                  );
                },
              ),
            if (hasLimitation)
              Text(
                '需留意的部位：$limitation。',
                style: TextStyle(color: c.textSecondary),
              ),
            if (companion.greeting.isNotEmpty) ...[
              if (hasInfoHeader) const SizedBox(height: 12),
              if (companion.tag.isNotEmpty) ...[
                Text(
                  companion.tag,
                  style: TextStyle(
                    fontSize: split ? 13 : 12,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
                if (split) const SizedBox(height: 4),
              ],
              Text(
                companion.greeting,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.55,
                  color: c.textSecondary,
                ),
              ),
            ],
            if (split) ...libraryEntry,
          ],
        ),
      );
    }

    final current = <Widget>[
      if (banner != null) ...[banner, const SizedBox(height: 12)],
      status,
      const SizedBox(height: 18),
      training,
    ];
    return Scaffold(
      body: SafeArea(
        child: panels == null
            ? ListView(
                padding: EdgeInsets.fromLTRB(inset, 14, inset, 32),
                children: [
                  ...current,
                  const SizedBox(height: 28),
                  Divider(height: 1, color: c.line),
                  const SizedBox(height: 18),
                  ...utilities,
                ],
              )
            : SingleChildScrollView(
                key: const ValueKey('home_wide_layout'),
                padding: const EdgeInsets.fromLTRB(0, 18, 0, 32),
                child: Column(
                  children: [
                    panels.layout(
                      context,
                      alignment: CrossAxisAlignment.center,
                      first: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: current,
                        ),
                      ),
                      second: _sessionPortrait(c, activeSession, todayRecord),
                    ),
                    const SizedBox(height: 26),
                    SizedBox(
                      width: panels.width - 24,
                      child: Divider(height: 1, color: c.line),
                    ),
                    panels.layout(
                      context,
                      alignment: CrossAxisAlignment.start,
                      first: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: libraryEntry,
                        ),
                      ),
                      second: Padding(
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: utilities,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  // One photo from the current session. Only show a completed exercise
  // when we have a log for it, including after an early finish.
  Widget _sessionPortrait(
    AppPalette c,
    ActiveWorkoutSession? session,
    WorkoutRecord? record,
  ) {
    final moves = session?.plan.exercises;
    final index = session?.currentExerciseIndex;
    final current = moves != null && index != null && moves.isNotEmpty
        ? moves[index.clamp(0, moves.length - 1)]
        : null;
    final last = record?.setLogs.lastOrNull;
    final slug = current?.slug ?? last?.exerciseSlug;
    final asset = slug == null ? null : exerciseCoverAsset(slug);
    final name = slug == null
        ? (record?.planTitle ?? '今日训练')
        : exerciseDisplayName(
            slug,
            fallbackName: current?.name ?? last?.exerciseName ?? '',
          );
    final label = current != null
        ? '当前动作'
        : last != null
        ? '最后完成'
        : '训练回顾';
    final total = moves?.fold<int>(0, (n, e) => n + e.sets) ?? 0;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: LayoutBuilder(
        builder: (context, box) => ClipRRect(
          key: const ValueKey('home_session_portrait'),
          borderRadius: BorderRadius.circular(20),
          child: SizedBox(
            height: (box.maxWidth * .81).clamp(245.0, 350.0),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (asset != null)
                  ExercisePhoto(asset, alignment: const Alignment(.25, -.35))
                else
                  Image.asset(
                    'assets/today/panorama.webp',
                    fit: BoxFit.cover,
                    alignment: const Alignment(.25, -.35),
                    excludeFromSemantics: true,
                  ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black87],
                      stops: [.28, 1],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Text(
                        label,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        name,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 2,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 22,
                          height: 1.2,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (total > 0 && session != null) ...[
                        const SizedBox(height: 16),
                        LinearProgressIndicator(
                          value: (session.completedSets / total).clamp(
                            0.0,
                            1.0,
                          ),
                          color: c.accent,
                          backgroundColor: Colors.white24,
                          borderRadius: BorderRadius.circular(8),
                          semanticsLabel: '整场完成进度',
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  ({String label, Color color, Color softColor, IconData icon})
  _activeSessionStatus(AppPalette c, ActiveWorkoutSession session) {
    final idx = session.currentExerciseIndex.clamp(
      0,
      session.plan.exercises.length - 1,
    );
    final exercise = session.plan.exercises[idx];
    final nowMs = clock.now().millisecondsSinceEpoch;
    final isResting =
        session.restEndsAtMs != null && session.restEndsAtMs! > nowMs;
    if (isResting) {
      return (
        label: '组间休息中',
        color: c.accent,
        softColor: c.accentSoft,
        icon: Icons.timer_outlined,
      );
    }
    final timer = session.setTimer;
    if (timer != null) {
      if (timer.isDoneAt(nowMs)) {
        return (
          label: exercise.isCardio ? '有氧 · 已达目标' : '力量 · 已达目标',
          color: c.sage,
          softColor: c.sageSoft,
          icon: Icons.check_circle_outline_rounded,
        );
      }
      if (timer.isRunning) {
        return (
          label: exercise.isCardio ? '有氧 · 计时中' : '力量 · 计时中',
          color: c.sage,
          softColor: c.sageSoft,
          icon: Icons.timer_outlined,
        );
      }
      return (
        label: exercise.isCardio ? '有氧 · 已暂停' : '力量 · 已暂停',
        color: c.amber,
        softColor: c.amberSoft,
        icon: Icons.pause_circle_outline_rounded,
      );
    }
    if (exercise.isCardio) {
      return (
        label: '有氧训练中',
        color: c.sage,
        softColor: c.sageSoft,
        icon: Icons.directions_run_rounded,
      );
    }
    return (
      label: '力量训练中',
      color: c.accent,
      softColor: c.accentSoft,
      icon: Icons.fitness_center_rounded,
    );
  }

  Widget _buildResumeHero(
    AppPalette c,
    ActiveWorkoutSession session, {
    required ({String label, Color color, Color softColor, IconData icon})
    status,
    required bool isMinimized,
  }) {
    final idx = session.currentExerciseIndex.clamp(
      0,
      session.plan.exercises.length - 1,
    );
    final exercise = session.plan.exercises[idx];
    final exName = exerciseDisplayName(
      exercise.slug,
      fallbackName: exercise.name,
    );
    final totalSets = exercise.sets < 1 ? 1 : exercise.sets;
    final rawSet = session.perExerciseSetIndex[idx] ?? 1;
    final currentSet = rawSet.clamp(1, totalSets);
    final completedInSlot = session.completedSetsBySlot?[idx] ?? 0;
    final isSlotCompleted = completedInSlot >= totalSets || rawSet > totalSets;
    final setLabel = isSlotCompleted
        ? '本动作 $totalSets/$totalSets 组已完成'
        : '第 $currentSet/$totalSets 组';
    final progressParts = <String>[
      '当前动作：$exName',
      setLabel,
      if (session.completedSets > 0 || !isMinimized)
        '已完成 ${session.completedSets} 组',
    ];
    final timer = session.setTimer;
    final recoveryStatus = timer == null
        ? '还在进行中'
        : timer.isDoneAt(clock.now().millisecondsSinceEpoch)
        ? '待记录'
        : timer.isRunning
        ? '还在进行中'
        : '已暂停';
    final planName = session.plan.title.trim().isEmpty
        ? '当前训练'
        : session.plan.title.trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (isMinimized)
          Text(
            planName,
            key: const ValueKey('live_plan_title'),
            style: TextStyle(
              color: c.text,
              fontSize: 30,
              height: 1.22,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.6,
            ),
          )
        else
          Text.rich(
            TextSpan(
              text: '上次训练\n',
              style: TextStyle(
                color: c.text,
                fontSize: 30,
                height: 1.22,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.6,
              ),
              children: [
                TextSpan(
                  text: recoveryStatus,
                  style: TextStyle(color: c.accent),
                ),
                const TextSpan(text: '。'),
              ],
            ),
          ),
        const SizedBox(height: 12),
        Container(
          key: ValueKey(
            isMinimized
                ? 'home_minimized_workout_card'
                : 'home_resume_workout_card',
          ),
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: c.panel,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(
              color: (isMinimized ? status.color : c.accent).withValues(
                alpha: 0.45,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    key: const ValueKey('home_active_workout_status'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: status.softColor,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(status.icon, size: 14, color: status.color),
                        const SizedBox(width: 5),
                        Text(
                          status.label,
                          style: TextStyle(
                            color: status.color,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (!isMinimized)
                Text(
                  planName,
                  style: TextStyle(
                    color: c.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              const SizedBox(height: 4),
              Text(
                progressParts.join(' · '),
                style: TextStyle(
                  color: isMinimized ? c.text : c.textSecondary,
                  fontWeight: isMinimized ? FontWeight.w600 : FontWeight.normal,
                  fontSize: isMinimized ? 15 : 13.5,
                  height: 1.4,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              if (isMinimized) ...[
                if (widget.onRestoreWorkout != null) ...[
                  const SizedBox(height: 14),
                  TactilePress(
                    child: FilledButton.icon(
                      key: const ValueKey('home_restore_live'),
                      onPressed: () =>
                          widget.onRestoreWorkout?.call(session.sessionId),
                      icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                      label: Text(
                        session.setTimer?.isDoneAt(
                                  clock.now().millisecondsSinceEpoch,
                                ) ==
                                true
                            ? '返回并记录本组'
                            : '返回训练',
                      ),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(0, 48),
                        shape: const StadiumBorder(),
                      ),
                    ),
                  ),
                ],
              ] else ...[
                const SizedBox(height: 16),
                TactilePress(
                  haptic: true,
                  child: FilledButton(
                    onPressed: _resumeActiveSession,
                    style: FilledButton.styleFrom(shape: const StadiumBorder()),
                    child: const Text('继续训练  →'),
                  ),
                ),
                const SizedBox(height: 8),
                Center(
                  child: TextButton(
                    onPressed: _discardActiveSession,
                    style: TextButton.styleFrom(foregroundColor: c.muted),
                    child: const Text('放弃本次进度'),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildCompletedHero(AppPalette c, WorkoutRecord todayRecord) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text.rich(
          TextSpan(
            text: '今天\n',
            style: TextStyle(
              color: c.text,
              fontSize: 30,
              height: 1.22,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.6,
            ),
            children: [
              TextSpan(
                text: '练完了',
                style: TextStyle(color: c.sage),
              ),
              const TextSpan(text: '。'),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text(
          _coachGreeting?.greeting ?? '这一练已经稳稳落袋，剩下的时间安心吃饭休息。',
          style: TextStyle(color: c.textSecondary, fontSize: 14, height: 1.55),
        ),
        const SizedBox(height: 18),
        TactilePress(
          haptic: true,
          child: InkWell(
            key: const Key('today_record'),
            onTap: () => _openRecord(todayRecord),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: c.panel,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Border.all(color: c.sage.withValues(alpha: 0.45)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: c.sageSoft,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(Icons.check_rounded, color: c.sage, size: 24),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '今日训练已完成',
                          style: TextStyle(
                            color: c.sage,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${_durationLabel(todayRecord.durationSeconds)} · ${todayRecord.completedSets} 个有效组',
                          style: TextStyle(
                            color: c.text,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right_rounded, color: c.sage),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        OutlinedButton.icon(
          onPressed: _loading ? null : () => _generate(),
          icon: Icon(Icons.refresh_rounded, size: 18, color: c.accent),
          label: const Text('重新开练'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size.fromHeight(48),
            shape: const StadiumBorder(),
          ),
        ),
      ],
    );
  }
}

/// Only the backing action slides into view. Mutating the account store
/// removes the row, so Dismissible must never unmount it independently.
class _CancelSwipe extends StatelessWidget {
  const _CancelSwipe({
    super.key,
    required this.child,
    required this.label,
    required this.onCancel,
  });
  final Widget child;
  final String label;
  final Future<void> Function() onCancel;

  @override
  Widget build(BuildContext context) {
    final danger = context.colors.danger;
    return Dismissible(
      key: ValueKey(label),
      direction: DismissDirection.endToStart,
      dismissThresholds: const {DismissDirection.endToStart: .28},
      resizeDuration: null,
      movementDuration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppMotion.short,
      background: DecoratedBox(
        decoration: BoxDecoration(
          color: danger.withValues(alpha: .12),
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        child: Align(
          alignment: Alignment.centerRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.remove_circle_outline_rounded,
                  size: 20,
                  color: danger,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: TextStyle(fontWeight: FontWeight.w700, color: danger),
                ),
              ],
            ),
          ),
        ),
      ),
      confirmDismiss: (_) async {
        AppHaptics.selection();
        await onCancel();
        return false;
      },
      child: child,
    );
  }
}

class _UpdateBanner extends StatelessWidget {
  const _UpdateBanner({
    required this.result,
    required this.onTap,
    required this.onDismiss,
  });

  final UpdateCheckResult result;
  final VoidCallback onTap;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final labelStyle = TextStyle(
      color: c.text,
      fontSize: 13,
      height: 1.35,
      fontWeight: FontWeight.w600,
      fontFeatures: AppTextStyles.tabular,
    );
    return Material(
      color: c.panel,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: c.accent.withValues(alpha: 0.4)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(Icons.system_update_rounded, size: 18, color: c.accent),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // Wrap between version and action phrases instead of
                      // truncating the version label on narrow/large-text screens.
                      final label = AppTextStyles.groupedLines(
                        context,
                        ['发现新版本 v${result.latest.versionName}', '点击更新'],
                        labelStyle,
                        constraints.maxWidth,
                      );
                      return Text(label, style: labelStyle);
                    },
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: '忽略提示',
                onPressed: onDismiss,
                icon: Icon(Icons.close_rounded, size: 18, color: c.muted),
                style: IconButton.styleFrom(
                  minimumSize: const Size(36, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WidePackTile extends StatelessWidget {
  const _WidePackTile({
    super.key,
    required this.index,
    required this.pack,
    required this.apiClient,
    required this.onOpen,
    required this.onStart,
  });

  final int index;
  final WorkoutCoursePack pack;
  final ApiClient? apiClient;
  final VoidCallback onOpen;
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: c.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          InkWell(
            onTap: onOpen,
            child: Padding(
              padding: const EdgeInsets.only(left: 10),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox.square(
                  dimension: 60,
                  child: CoursePackCover(pack: pack, apiClient: apiClient),
                ),
              ),
            ),
          ),
          Expanded(
            child: InkWell(
              key: ValueKey('home_pack_open_$index'),
              onTap: onOpen,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 15, 4, 15),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      pack.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '${pack.exercises.length} 个动作 · 约 ${pack.estimatedMinutes} 分钟',
                      style: TextStyle(
                        color: c.muted,
                        fontSize: 13,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          CourseStartButton(
            key: ValueKey('home_pack_start_$index'),
            pack: pack,
            onStart: onStart,
          ),
          const SizedBox(width: 6),
        ],
      ),
    );
  }
}

class _CompactPackTile extends StatelessWidget {
  const _CompactPackTile({
    super.key,
    required this.width,
    required this.pack,
    required this.apiClient,
    required this.onTap,
    required this.onStart,
    this.openKey,
    this.startKey,
  });

  final double width;
  final WorkoutCoursePack pack;
  final ApiClient? apiClient;
  final VoidCallback onTap;
  final VoidCallback? onStart;
  final Key? openKey;
  final Key? startKey;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Material(
      color: c.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(color: c.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: onTap,
              child: SizedBox(
                height: 72,
                child: CoursePackCover(pack: pack, apiClient: apiClient),
              ),
            ),
            Expanded(
              child: Semantics(
                container: true,
                child: InkWell(
                  key: openKey,
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          pack.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: c.text,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Flexible(
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final metaStyle = TextStyle(
                                color: c.muted,
                                fontSize: 12,
                                height: 1.35,
                                fontFeatures: AppTextStyles.tabular,
                              );
                              final exerciseMeta =
                                  '${pack.exercises.length} 个动作';
                              final durationMeta =
                                  '约 ${pack.estimatedMinutes} 分钟';
                              final inlineMeta =
                                  '$exerciseMeta · $durationMeta';
                              final maxWidth = constraints.maxWidth;
                              final fitsInline =
                                  !maxWidth.isFinite ||
                                  AppTextStyles.singleLineWidth(
                                        context,
                                        inlineMeta,
                                        metaStyle,
                                      ) <=
                                      maxWidth - 2.0;
                              // Break between phrases instead of stranding "分钟"
                              // on a second line.
                              return Text(
                                fitsInline
                                    ? inlineMeta
                                    : '$exerciseMeta\n$durationMeta',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: metaStyle,
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Divider(height: 1, thickness: 1, color: c.line),
            Semantics(
              container: true,
              child: InkWell(
                key: startKey,
                onTap: onStart,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        '直接开练 ›',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: onStart == null ? c.muted : c.accent,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RecentSessionTile extends StatelessWidget {
  const _RecentSessionTile({
    required this.record,
    required this.date,
    required this.onTap,
  });

  final DateTime date;

  final WorkoutRecord record;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: c.panel,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: c.line),
        ),
        child: Row(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${date.month}/${date.day}',
                  style: TextStyle(
                    color: c.accent,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    fontFeatures: AppTextStyles.tabular,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    record.planTitle ?? '训练记录',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c.text,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '${_durationLabel(record.durationSeconds)} · ${record.completedSets} 组',
                    style: TextStyle(
                      color: c.muted,
                      fontSize: 12,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: c.muted),
          ],
        ),
      ),
    );
  }
}

String homeDateLabel(DateTime date) {
  const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  return '${date.month}月${date.day}日 · ${weekdays[date.weekday - 1]}';
}

String _durationLabel(int seconds) {
  if (seconds < 60) return '$seconds 秒';
  final min = seconds ~/ 60;
  final rem = seconds % 60;
  if (min < 10 && rem > 0) return '$min 分 $rem 秒';
  return '$min 分钟';
}
