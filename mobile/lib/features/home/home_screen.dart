import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/course_pack.dart';
import '../../models/exercise_catalog.dart';
import '../../models/training_intent.dart';
import '../../models/user_profile.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_record.dart';
import '../../services/account_preferences.dart';
import '../../services/active_workout_coordinator.dart';
import '../../services/api_client.dart';
import '../../services/checkin_parser.dart';
import '../../services/deep_core.dart';
import '../../services/environment_service.dart';
import '../../services/health_connect_service.dart';
import '../../services/local_planner.dart';
import '../../services/local_store.dart';
import '../../services/update_service.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/coach_companion.dart';
import '../../widgets/instrument_widgets.dart';
import '../../widgets/kimo_floating_chat.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/plan_thinking_sheet.dart';
import '../../widgets/update_dialog.dart';
import '../../widgets/voice_hold_button.dart';
import '../../widgets/voice_record_sheet.dart';
import '../account/account_screen.dart';
import '../course_packs/course_packs_screen.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../history/history_screen.dart';
import '../plan/plan_screen.dart';
import '../summary/summary_screen.dart';
import '../workout/workout_screen.dart';

/// Direction B ("专注教练" Focus Coach) Home Screen:
/// - Conclusion-first recovery hero
/// - Single-source duration & feeling pills
/// - Central Voice Orb + instant zero-typing "直接开始"
/// - Unified state machine: inProgress / completedToday / readyToTrain
/// - Zero blank first frame, zero unprompted OS location popups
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
  final _controller = TextEditingController();
  final _textInputFocusNode = FocusNode();
  bool _showTextInput = false;
  bool _loading = false;
  int _manualMinutes = 40;
  int _manualEnergy = 3;
  final Set<String> _manualAvoidedFocus = {};
  int? _textMinutes;
  int? _textEnergy;
  TrainingStyle? _textTrainingStyle;
  List<String> _textAvoidedFocus = const [];
  String? _avoidedInputNotice;
  String? _avoidedNoticeCode;
  bool _preferManualMinutes = false;
  bool _preferManualEnergy = false;
  bool _hasUserEditedMinutes = false;
  bool _hasUserEditedEnergy = false;
  bool _updatingControllerText = false;
  int _voiceInputSeq = 0;

  int get _effectiveMinutes => (!_preferManualMinutes && _textMinutes != null)
      ? _textMinutes!
      : _manualMinutes;

  int get _effectiveEnergy => (!_preferManualEnergy && _textEnergy != null)
      ? _textEnergy!
      : _manualEnergy;

  List<String> get _effectiveAvoidedFocus => <String>{
    ..._manualAvoidedFocus,
    ..._textAvoidedFocus,
  }.toList(growable: false);

  bool _isAvoidedActive(String code) =>
      _manualAvoidedFocus.contains(code) || _textAvoidedFocus.contains(code);

  String? get _effectiveAvoidedNotice {
    if (_avoidedInputNotice != null) return _avoidedInputNotice;
    final hasOverlap =
        (_manualAvoidedFocus.contains('legs') &&
            _textAvoidedFocus.contains('legs')) ||
        (_manualAvoidedFocus.contains('cardio') &&
            _textAvoidedFocus.contains('cardio'));
    if (!hasOverlap) return null;
    return '这项限制也写在下方，关闭选项后仍需修改文字';
  }

  UserProfile _profile = UserProfile();
  List<WorkoutRecord> _records = const [];
  List<MuscleState> _muscleStates = const [];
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
    _controller.addListener(_onCheckInTextChanged);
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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    final becameActive = active && !_tabActive;
    if (!active && _tabActive) {
      // Invalidate any in-flight voice transcription started before leaving.
      _voiceInputSeq++;
    }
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
      _loadHealthData();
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
    _voiceInputSeq++;
    _coordinatorHadLiveWorkout =
        ActiveWorkoutCoordinator.instance.hasLiveWorkout;
    _hasUserEditedMinutes = false;
    _hasUserEditedEnergy = false;
    _updatingControllerText = true;
    try {
      _controller.clear();
    } finally {
      _updatingControllerText = false;
    }
    void clearVisibleState() {
      _coachGreeting = null;
      _environment = null;
      _records = const [];
      _muscleStates = const [];
      _coursePacks = const [];
      _activeSession = null;
      _todayCachedPlan = null;
      _memoryCount = 0;
      _manualMinutes = 40;
      _manualEnergy = 3;
      _manualAvoidedFocus.clear();
      _textMinutes = null;
      _textEnergy = null;
      _textTrainingStyle = null;
      _textAvoidedFocus = const [];
      _avoidedInputNotice = null;
      _avoidedNoticeCode = null;
      _preferManualMinutes = false;
      _preferManualEnergy = false;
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
    _voiceInputSeq++;
    WidgetsBinding.instance.removeObserver(this);
    FitRelayStore.revision.removeListener(_onStoreChanged);
    ActiveWorkoutCoordinator.instance.removeListener(_onCoordinatorChanged);
    _controller.removeListener(_onCheckInTextChanged);
    _controller.dispose();
    _textInputFocusNode.dispose();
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
    final today = widget.date ?? DateTime.now();
    final results = await Future.wait([
      _store.loadRecords(),
      _store.loadActiveSession(),
      _store.loadLastIntent(),
      _store.loadCoursePacks(),
      _store.loadProfile(),
      _store.loadMuscleStates(),
      _store.loadTodayCachedPlan(now: today),
      _store.loadMemories(),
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
    setState(() {
      _records = results[0] as List<WorkoutRecord>;
      _activeSession = validSession;
      _coursePacks = results[3] as List<WorkoutCoursePack>;
      _profile = results[4] as UserProfile;
      _muscleStates = results[5] as List<MuscleState>;
      _todayCachedPlan = validCachedPlan;
      _memoryCount = (results[7] as List).length;
      if (loadedIntent != null && _controller.text.isEmpty) {
        if (!_hasUserEditedMinutes) {
          _manualMinutes = loadedIntent.availableMinutes.clamp(10, 180);
        }
        if (!_hasUserEditedEnergy) {
          _manualEnergy = loadedIntent.energyLevel.clamp(1, 5);
        }
      }
    });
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
    final today = widget.date ?? DateTime.now();
    final latest = _records.firstOrNull;
    final hasToday = latest != null && _isSameDay(latest.completedAt, today);
    final bucket = today.hour ~/ 4;
    final health = _authorizedHealthSnapshot;
    final cloudHealthEnabled = await _store.loadHealthCloudSharingEnabled();
    final weatherEnabled = await _store.loadWeatherSyncEnabled();
    if (!mounted ||
        AccountPreferences.isTransitioning ||
        epoch != AccountPreferences.currentEpoch) {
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
      final daysSince = latest?.daysSinceCompletion(today);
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

  /// Derives a factual, grounded conclusion-first hero recommendation.
  ({String highlight, String line1, String line2}) _heroRecommendation(
    DateTime today,
  ) {
    final latest = _records.firstOrNull;
    final constraint =
        _profile.limitation != '暂无' && _profile.limitation.isNotEmpty
        ? '需留意的部位：${_profile.limitation}。'
        : null;
    final health = _authorizedHealthSnapshot;
    final sleepLine = health?.sleep != null
        ? '昨晚睡眠 ${health!.sleep!.formattedDuration}，已纳入强度估算。'
        : null;

    if (_textTrainingStyle case final style?) {
      return (
        highlight: style.title,
        line1: '用自重动作练习躯干稳定，每组按时间跟练。',
        line2: constraint ?? sleepLine ?? '配合呼吸，留意骨盆和腰背的位置。',
      );
    }

    if (latest == null) {
      return (
        highlight: _isAvoidedActive('legs') ? '练上肢' : '全身唤醒',
        line1: '从熟悉、稳定的动作开始，每组留有余力。',
        line2: constraint ?? sleepLine ?? '说一句今天的状态，或直接开始。',
      );
    }

    // Check which muscle groups are freshest from real muscle state timestamps.
    final nowMs = today.millisecondsSinceEpoch;
    int? hoursFor(String muscle) {
      for (final s in _muscleStates) {
        if (s.muscleGroup == muscle && s.lastTrainedAtMs != null) {
          return ((nowMs - s.lastTrainedAtMs!) / 3600000).floor().clamp(0, 999);
        }
      }
      return null;
    }

    final chestH = hoursFor('胸部');
    final backH = hoursFor('背部');
    final legsH = hoursFor('腿部');

    String highlight;
    if (_isAvoidedActive('legs')) {
      highlight = '练上肢';
    } else if (legsH != null && legsH < 36) {
      highlight = '练上肢';
    } else if (chestH != null && chestH < 36 && backH != null && backH < 36) {
      highlight = '练下肢';
    } else if (_effectiveEnergy <= 2) {
      highlight = '轻松活动';
    } else {
      highlight = '练上肢';
    }

    final recoveryParts = <String>[];
    if (chestH != null && chestH >= 24) {
      recoveryParts.add('胸部已恢复 ${chestH.clamp(24, 168)} 小时');
    }
    if (backH != null && backH >= 24) {
      recoveryParts.add('背部 ${backH.clamp(24, 168)} 小时');
    }
    if (recoveryParts.isEmpty && legsH != null && legsH >= 24) {
      recoveryParts.add('下肢已恢复 ${legsH.clamp(24, 168)} 小时');
    }
    final line1 = recoveryParts.isNotEmpty
        ? '${recoveryParts.join('，')}。'
        : (_coachGreeting?.greeting ?? '按你今天的时间和精力，直接安排最省心的一练。');
    final line2 = constraint ?? sleepLine ?? '按住下方麦克风说一句，或直接开始。';
    return (highlight: highlight, line1: line1, line2: line2);
  }

  static bool _stringListEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _onCheckInTextChanged() {
    if (_updatingControllerText || !mounted) return;
    _syncTextCheckInState(_controller.text);
  }

  void _syncTextCheckInState(
    String rawText, {
    bool forceExplicitOverride = false,
    bool? showTextInput,
  }) {
    final nextMinutes = CheckInParser.parseExplicitMinutes(rawText);
    final nextEnergy = CheckInParser.parseExplicitEnergy(rawText);
    final parsed = CheckInParser.parse(
      rawText,
      overrideMinutes: nextMinutes ?? _manualMinutes,
      overrideEnergy: nextEnergy ?? _manualEnergy,
    );
    final nextAvoided = parsed.avoidedFocus;
    final nextStyle = parsed.isHighRisk || nextAvoided.contains('core')
        ? null
        : trainingStyleFor(parsed);

    final minutesChanged = nextMinutes != _textMinutes;
    final energyChanged = nextEnergy != _textEnergy;
    final avoidedChanged = !_stringListEquals(nextAvoided, _textAvoidedFocus);
    final shouldClearAvoidedNotice =
        _avoidedNoticeCode != null && !nextAvoided.contains(_avoidedNoticeCode);

    // Each dimension follows the user's latest explicit choice without
    // resetting other dimensions or leaving deleted text constraints behind.
    final nextPreferManualMinutes = nextMinutes == null
        ? false
        : (forceExplicitOverride || minutesChanged)
        ? false
        : _preferManualMinutes;
    final nextPreferManualEnergy = nextEnergy == null
        ? false
        : (forceExplicitOverride || energyChanged)
        ? false
        : _preferManualEnergy;

    final shouldUpdate =
        nextStyle != _textTrainingStyle ||
        minutesChanged ||
        energyChanged ||
        avoidedChanged ||
        shouldClearAvoidedNotice ||
        nextPreferManualMinutes != _preferManualMinutes ||
        nextPreferManualEnergy != _preferManualEnergy ||
        (showTextInput != null && showTextInput != _showTextInput);
    if (!shouldUpdate) return;

    setState(() {
      _textMinutes = nextMinutes;
      _textEnergy = nextEnergy;
      _textTrainingStyle = nextStyle;
      _textAvoidedFocus = nextAvoided;
      _preferManualMinutes = nextPreferManualMinutes;
      _preferManualEnergy = nextPreferManualEnergy;
      if (shouldClearAvoidedNotice) {
        _avoidedInputNotice = null;
        _avoidedNoticeCode = null;
      }
      if (showTextInput != null) {
        _showTextInput = showTextInput;
      }
    });
  }

  Future<void> _showSoftKeyboardIfFocused(int epoch) async {
    if (!mounted ||
        !_tabActive ||
        !_showTextInput ||
        epoch != AccountPreferences.currentEpoch ||
        !_textInputFocusNode.hasFocus) {
      return;
    }
    try {
      await SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    } on PlatformException {
      // Ignore platform errors when re-showing the soft keyboard.
    } on MissingPluginException {
      // Ignore when the text input channel is unavailable.
    }
  }

  void _focusTextInput() {
    final epoch = AccountPreferences.currentEpoch;

    void request({required bool deferKeyboardShow}) {
      if (!mounted ||
          !_tabActive ||
          !_showTextInput ||
          epoch != AccountPreferences.currentEpoch) {
        return;
      }
      final alreadyFocused = _textInputFocusNode.hasFocus;
      _textInputFocusNode.requestFocus();
      if (!alreadyFocused) return;
      // If the IME was dismissed (e.g. Android Back) while keeping focus,
      // requestFocus() alone is a no-op, so explicitly ask to show it.
      if (deferKeyboardShow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(_showSoftKeyboardIfFocused(epoch));
        });
      } else {
        unawaited(_showSoftKeyboardIfFocused(epoch));
      }
    }

    if (_textInputFocusNode.context != null) {
      request(deferKeyboardShow: true);
    } else {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => request(deferKeyboardShow: false),
      );
    }
  }

  String? _avoidedSemanticsHint(String code) {
    if (!_textAvoidedFocus.contains(code)) return null;
    if (_manualAvoidedFocus.contains(code)) {
      return '点按关闭手动选项，再修改下方文字解除限制';
    }
    return '来自文字补充，点按编辑原文';
  }

  void _toggleManualAvoided(String code) {
    AppHaptics.selection();
    final inManual = _manualAvoidedFocus.contains(code);
    final inText = _textAvoidedFocus.contains(code);
    if (!inText) {
      setState(() {
        if (inManual) {
          _manualAvoidedFocus.remove(code);
        } else {
          _manualAvoidedFocus.add(code);
        }
        _avoidedInputNotice = null;
        _avoidedNoticeCode = null;
      });
      return;
    }
    setState(() {
      if (inManual) {
        // Turn off the manual toggle while keeping text-derived protection.
        _manualAvoidedFocus.remove(code);
      }
      _showTextInput = true;
      _avoidedNoticeCode = code;
      _avoidedInputNotice = inManual
          ? '已关闭手动选项，修改下方文字才能解除限制'
          : '这项限制来自下方文字，修改后即可取消';
    });
    _focusTextInput();
  }

  Future<void> _startVoiceCheckIn() async {
    AppHaptics.selection();
    final epoch = AccountPreferences.currentEpoch;
    final voiceSeq = ++_voiceInputSeq;
    final transcript = await showVoiceRecordSheet(
      context,
      apiClient: _apiClient,
      voiceService: _voiceInputService,
      prompt: '说说今天有多少时间、状态如何、想避开哪里',
    );
    if (!mounted ||
        !_tabActive ||
        epoch != AccountPreferences.currentEpoch ||
        voiceSeq != _voiceInputSeq) {
      return;
    }
    final cleaned = transcript?.trim() ?? '';
    if (cleaned.isEmpty) return;
    _applyVoiceTranscript(cleaned);
  }

  void _applyVoiceTranscript(String cleaned) {
    if (!mounted || cleaned.isEmpty) return;
    _updatingControllerText = true;
    try {
      _controller.value = TextEditingValue(
        text: cleaned,
        selection: TextSelection.collapsed(offset: cleaned.length),
      );
    } finally {
      _updatingControllerText = false;
    }
    _syncTextCheckInState(
      cleaned,
      forceExplicitOverride: true,
      showTextInput: true,
    );
  }

  String _composeEffectiveRawText({
    required int minutes,
    required int energy,
    required List<String> avoidedFocus,
  }) {
    final energyText = energy <= 2
        ? '有点累'
        : energy >= 4
        ? '状态很好'
        : '状态正常';
    final avoidParts = <String>[
      if (avoidedFocus.contains('legs')) '不想练腿',
      if (avoidedFocus.contains('cardio')) '不做有氧',
    ];
    final suffix = avoidParts.isEmpty ? '' : '，${avoidParts.join('，')}';
    return '今天有 $minutes 分钟，$energyText$suffix。';
  }

  ParsedCheckIn _buildCheckInSnapshot({
    String? rawTextOverride,
    int? minutesOverride,
  }) {
    final trimmedOverride = rawTextOverride?.trim() ?? '';
    final hasOverrideText = trimmedOverride.isNotEmpty;
    final typedText = _controller.text.trim();
    final resolvedMinutes =
        (minutesOverride ??
                (hasOverrideText
                    ? CheckInParser.parseExplicitMinutes(trimmedOverride) ??
                          _effectiveMinutes
                    : _effectiveMinutes))
            .clamp(10, 180);
    final resolvedEnergy =
        (hasOverrideText
                ? CheckInParser.parseExplicitEnergy(trimmedOverride) ??
                      _effectiveEnergy
                : _effectiveEnergy)
            .clamp(1, 5);
    final avoided = List<String>.unmodifiable(_effectiveAvoidedFocus);
    final rawText = hasOverrideText
        ? trimmedOverride
        : typedText.isNotEmpty
        ? typedText
        : _composeEffectiveRawText(
            minutes: resolvedMinutes,
            energy: resolvedEnergy,
            avoidedFocus: avoided,
          );
    return CheckInParser.parse(
      rawText,
      overrideMinutes: resolvedMinutes,
      overrideEnergy: resolvedEnergy,
      overrideAvoided: avoided.isEmpty ? null : avoided,
    );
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
    final now = widget.date ?? DateTime.now();
    final daysSince = records.isEmpty
        ? null
        : records.first.daysSinceCompletion(now);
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

  Future<void> _generate({
    String? rawTextOverride,
    int? minutesOverride,
  }) async {
    if (_loading) return;
    final minimized = _currentMinimizedSession;
    if (minimized != null || _currentPersistedActiveSession != null) {
      _showActiveWorkoutGuardNotice(isMinimized: minimized != null);
      return;
    }
    AppHaptics.selection();
    // Freeze the check-in intent at tap/submit time so thinking UI, API,
    // offline fallback, and saved lastIntent never diverge across awaits.
    final snapshot = _buildCheckInSnapshot(
      rawTextOverride: rawTextOverride,
      minutesOverride: minutesOverride,
    );
    final recentWorkoutCount = _records.length;

    final epoch = AccountPreferences.currentEpoch;
    setState(() => _loading = true);
    try {
      final cloudHealthEnabled = await _store.loadHealthCloudSharingEnabled();
      if (!mounted) return;
      if (epoch != AccountPreferences.currentEpoch) {
        setState(() => _loading = false);
        return;
      }
      final authorizedHealth = _authorizedHealthSnapshot;
      final result = await showPlanThinkingSheet(
        context,
        minutes: snapshot.availableMinutes,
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
          await _store.saveLastIntent(
            TrainingIntent(
              rawText: snapshot.rawText,
              summary: snapshot.toSummaryText(),
              availableMinutes: snapshot.availableMinutes,
              energyLevel: snapshot.energyLevel,
              wantedFocus: snapshot.wantedFocus,
              avoidedFocus: snapshot.avoidedFocus,
              updatedAtMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );
          if (!mounted || epoch != AccountPreferences.currentEpoch) return;
          if (plan.exercises.isNotEmpty) {
            await _store.saveTodayCachedPlan(plan, now: widget.date);
          }
          if (!mounted) return;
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

  Future<void> _discardActiveSession() async {
    final epoch = AccountPreferences.currentEpoch;
    if (epoch != _accountEpoch || _currentMinimizedSession != null) return;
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
          _currentMinimizedSession != null) {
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
    final today = widget.date ?? DateTime.now();
    final latest = _records.firstOrNull;
    final todayRecord = latest != null && _isSameDay(latest.completedAt, today)
        ? latest
        : null;
    final hasTodayRecord = todayRecord != null;
    final minimizedSession = _currentMinimizedSession;
    final activeSession = minimizedSession ?? _currentPersistedActiveSession;
    final isMinimizedActive = minimizedSession != null;
    final activeStatus = activeSession == null
        ? null
        : _activeSessionStatus(c, activeSession);

    final daysSince = latest?.daysSinceCompletion(today);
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
    final hero = _heroRecommendation(today);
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
    final split =
        width >= 740 && MediaQuery.textScalerOf(context).scale(14) <= 18.2;
    final inset = ((width - (split ? 1120 : 680)) / 2).clamp(
      20.0,
      double.infinity,
    );
    final training = activeSession != null
        ? _buildResumeHero(
            c,
            activeSession,
            status: activeStatus!,
            isMinimized: isMinimizedActive,
          )
        : hasTodayRecord
        ? _buildCompletedHero(c, todayRecord)
        : _buildReadyHero(c, hero, today, latest, daysSince);
    final utilities = <Widget>[
      // Quick course packs row
      Row(
        children: [
          Text(
            usingCustomPacks ? '我的课程包' : '常用训练',
            style: TextStyle(
              color: c.text,
              fontSize: 15,
              fontWeight: FontWeight.w700,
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
            final tileHeight = 56.0 + 74.0 * textScale;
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
                    key: ValueKey('home_pack_tile_$index'),
                    openKey: ValueKey('home_pack_open_$index'),
                    startKey: ValueKey('home_pack_start_$index'),
                    width: tileWidth,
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
        _RecentSessionTile(record: latest, onTap: () => _openRecord(latest)),
      ],
    ];

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: EdgeInsets.fromLTRB(inset, 14, inset, 32),
          children: [
            // Non-modal update banner (never blocks login or active workout)
            if (pendingUpdate != null) ...[
              _UpdateBanner(
                result: pendingUpdate,
                onTap: () => _openUpdateDialog(pendingUpdate),
                onDismiss:
                    ActiveWorkoutCoordinator.instance.dismissPendingUpdate,
              ),
              const SizedBox(height: 12),
            ],

            // Minimalist top status + Kimo Coach entry
            LayoutBuilder(
              builder: (context, constraints) {
                final maxWidth = constraints.maxWidth;
                final topMetaStyle = TextStyle(
                  color: c.muted,
                  fontSize: 12.5,
                  height: 1.35,
                  fontWeight: FontWeight.w600,
                  fontFeatures: AppTextStyles.tabular,
                );
                final metaSubStyle = TextStyle(
                  color: c.muted,
                  fontSize: 11.5,
                  height: 1.35,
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
                      showKimoChatSheet(
                        context,
                        store: _store,
                        apiClient: _apiClient,
                      );
                    },
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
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
                    kimoButton,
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
                      const SizedBox(height: 2),
                      line,
                    ],
                  ],
                );
              },
            ),

            const SizedBox(height: 18),

            if (split)
              Row(
                key: const ValueKey('home_wide_layout'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: Semantics(container: true, child: training)),
                  const SizedBox(width: 32),
                  Expanded(
                    child: Semantics(
                      container: true,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: utilities,
                      ),
                    ),
                  ),
                ],
              )
            else ...[
              training,
              const SizedBox(height: 28),
              Divider(height: 1, color: c.line),
              const SizedBox(height: 18),
              ...utilities,
            ],
          ],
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

  Widget _buildReadyHero(
    AppPalette c,
    ({String highlight, String line1, String line2}) hero,
    DateTime today,
    WorkoutRecord? latest,
    int? daysSince,
  ) {
    final cachedPlan = _todayCachedPlan;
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
    final showCompanionNote =
        companion.tag == '深夜陪练' || companion.tag == '上次纸条';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Conclusion-first Direction B Headline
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
                text: hero.highlight,
                style: TextStyle(color: c.accent),
              ),
              if (_textTrainingStyle == null) const TextSpan(text: '正合适。'),
            ],
          ),
        ),
        const SizedBox(height: 10),
        if (showCompanionNote)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: c.panel,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: c.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  companion.tag,
                  style: TextStyle(
                    color: c.accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  companion.greeting,
                  style: TextStyle(
                    color: c.textSecondary,
                    fontSize: 13.5,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          )
        else
          Text(
            '${hero.line1}\n${hero.line2}',
            style: TextStyle(
              color: c.textSecondary,
              fontSize: 14,
              height: 1.55,
            ),
          ),

        // Cached today's plan strip (zero wait if user came back from PlanScreen)
        if (cachedPlan != null) ...[
          const SizedBox(height: 14),
          TactilePress(
            haptic: true,
            child: InkWell(
              key: const ValueKey('cached_today_plan_banner'),
              onTap: () => _openPlan(cachedPlan),
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: c.panel,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  border: Border.all(color: c.accent.withValues(alpha: 0.45)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.bolt_rounded, color: c.accent, size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final titleStyle = TextStyle(
                                color: c.text,
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              );
                              final label = AppTextStyles.groupedLines(
                                context,
                                ['继续今日计划', cachedPlan.title],
                                titleStyle,
                                constraints.maxWidth,
                              );
                              return Text(
                                label,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: titleStyle,
                              );
                            },
                          ),
                          Text(
                            '${cachedPlan.estimatedMinutes} 分钟 · ${cachedPlan.exercises.length} 个动作',
                            style: TextStyle(
                              color: c.muted,
                              fontSize: 12,
                              fontFeatures: AppTextStyles.tabular,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right_rounded, color: c.accent),
                  ],
                ),
              ),
            ),
          ),
        ],

        const SizedBox(height: 18),

        // Instrument Telemetry Readout: Dot-Matrix Duration + Segmented Readiness LED Bar
        InstrumentModule(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      "TODAY'S PROGRAM",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.muted,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _effectiveEnergy >= 4
                          ? 'RDY · HIGH'
                          : _effectiveEnergy <= 2
                          ? 'RDY · LOW'
                          : 'RDY · NORM',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.accent,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  DotMatrixText(
                    _effectiveMinutes.toString().padLeft(2, '0'),
                    dotSize: 6.0,
                    gap: 2.0,
                    litColor: c.accent,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'MIN',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.muted,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.2,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _effectiveAvoidedFocus.isEmpty
                                ? 'AUTO · READY'
                                : 'FILTER · ${_effectiveAvoidedFocus.length}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: c.text,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.6,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              InstrumentLedBar(
                fraction: (_effectiveEnergy / 5.0).clamp(0.2, 1.0),
                segments: 24,
                height: 7,
              ),
            ],
          ),
        ),

        const SizedBox(height: 18),

        // Single-source Duration Pills
        Text(
          '有多少时间',
          style: TextStyle(
            color: c.muted,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [25, 40, 60, 75].map((min) {
            final selected = _effectiveMinutes == min;
            return _FocusPill(
              label: selected ? '$min 分钟' : '$min',
              selected: selected,
              onTap: () {
                AppHaptics.selection();
                setState(() {
                  _manualMinutes = min;
                  _preferManualMinutes = true;
                  _hasUserEditedMinutes = true;
                });
              },
            );
          }).toList(),
        ),

        const SizedBox(height: 16),

        // Single-source Feeling & Avoid Pills
        Row(
          children: [
            Text(
              '感觉怎么样',
              style: TextStyle(
                color: c.muted,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const Spacer(),
            GestureDetector(
              onTap: () {
                AppHaptics.selection();
                setState(() {
                  _showTextInput = !_showTextInput;
                  if (!_showTextInput) {
                    _avoidedInputNotice = null;
                    _avoidedNoticeCode = null;
                  }
                });
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
                child: Text(
                  _showTextInput ? '收起输入' : '文字补充 ›',
                  style: TextStyle(
                    color: c.muted,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _FocusPill(
              label: '偏累',
              selected: _effectiveEnergy <= 2,
              onTap: () {
                AppHaptics.selection();
                setState(() {
                  _manualEnergy = 2;
                  _preferManualEnergy = true;
                  _hasUserEditedEnergy = true;
                });
              },
            ),
            _FocusPill(
              label: '正常',
              selected: _effectiveEnergy == 3,
              onTap: () {
                AppHaptics.selection();
                setState(() {
                  _manualEnergy = 3;
                  _preferManualEnergy = true;
                  _hasUserEditedEnergy = true;
                });
              },
            ),
            _FocusPill(
              label: '很好',
              selected: _effectiveEnergy >= 4,
              onTap: () {
                AppHaptics.selection();
                setState(() {
                  _manualEnergy = 4;
                  _preferManualEnergy = true;
                  _hasUserEditedEnergy = true;
                });
              },
            ),
            _FocusPill(
              label: _isAvoidedActive('legs') ? '✓ 不练腿' : '不练腿',
              selected: _isAvoidedActive('legs'),
              semanticsHint: _avoidedSemanticsHint('legs'),
              onTap: () => _toggleManualAvoided('legs'),
            ),
            _FocusPill(
              label: _isAvoidedActive('cardio') ? '✓ 不做有氧' : '不做有氧',
              selected: _isAvoidedActive('cardio'),
              semanticsHint: _avoidedSemanticsHint('cardio'),
              onTap: () => _toggleManualAvoided('cardio'),
            ),
          ],
        ),

        if (_showTextInput) ...[
          const SizedBox(height: 12),
          if (_effectiveAvoidedNotice case final avoidedNotice?) ...[
            Semantics(
              liveRegion: true,
              child: Row(
                key: const ValueKey('home_avoided_input_notice'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1.5),
                    child: Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: c.muted,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      avoidedNotice,
                      style: TextStyle(
                        color: c.muted,
                        fontSize: 12,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
          ],
          TextField(
            key: const ValueKey('home_checkin_text_input'),
            controller: _controller,
            focusNode: _textInputFocusNode,
            maxLines: 2,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _generate(),
            decoration: const InputDecoration(
              hintText: '例如：今天 40 分钟，腰有点紧，想练背和胸',
            ),
          ),
        ],

        const SizedBox(height: 22),

        // Instrument Dual-Key Control Deck: HOLD · TALK (Tape Reel) + Primary START
        Row(
          children: [
            Expanded(
              flex: 2,
              child: Semantics(
                button: true,
                label: '按住说话，上滑取消',
                child: HoldToTalkVoiceButton(
                  key: const ValueKey('home_voice_orb'),
                  apiClient: _apiClient,
                  voiceService: _voiceInputService,
                  enabled: !_loading,
                  prompt: '说说今天有多少时间、状态如何、想避开哪里',
                  onTranscript: _applyVoiceTranscript,
                  onTapFallback: _loading ? null : _startVoiceCheckIn,
                  child: Container(
                    height: 68,
                    decoration: BoxDecoration(
                      color: c.isDark
                          ? const Color(0xFF1F1F1F)
                          : c.panelSoft,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: c.lineStrong),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(
                            alpha: c.isDark ? 0.55 : 0.10,
                          ),
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.mic_rounded,
                          size: 20,
                          color: c.text,
                        ),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '按住说话',
                            style: TextStyle(
                              color: c.text,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.4,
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
              flex: 3,
              child: InstrumentKey(
                key: const ValueKey('home_direct_start'),
                height: 68,
                isPrimary: true,
                onTap: _loading ? null : () => _generate(),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          _loading ? '生成中…' : '直接开始 · $_effectiveMinutes 分钟',
                          style: TextStyle(
                            color: c.onAccent,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      Icons.play_arrow_rounded,
                      size: 22,
                      color: c.onAccent,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _FocusPill extends StatelessWidget {
  const _FocusPill({
    required this.label,
    required this.selected,
    required this.onTap,
    this.semanticsHint,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final String? semanticsHint;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      hint: semanticsHint,
      child: Material(
        color: selected ? c.text : c.panelSoft,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: selected ? c.onText : c.textSecondary,
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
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
    required this.onOpen,
    required this.onStart,
  });

  final int index;
  final WorkoutCoursePack pack;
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
          Expanded(
            child: InkWell(
              key: ValueKey('home_pack_open_$index'),
              onTap: onOpen,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 15, 8, 15),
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
          Semantics(
            label: pack.name,
            child: TextButton(
              key: ValueKey('home_pack_start_$index'),
              onPressed: onStart,
              style: TextButton.styleFrom(
                foregroundColor: c.accent,
                minimumSize: const Size(64, 48),
              ),
              child: const Text('开练 ›'),
            ),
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
    required this.onTap,
    required this.onStart,
    this.openKey,
    this.startKey,
  });

  final double width;
  final WorkoutCoursePack pack;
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
  const _RecentSessionTile({required this.record, required this.onTap});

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
                  '${record.completedAt.month}/${record.completedAt.day}',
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

bool _isSameDay(DateTime a, DateTime b) =>
    DateUtils.isSameDay(a.toLocal(), b.toLocal());

String _durationLabel(int seconds) {
  if (seconds < 60) return '$seconds 秒';
  final min = seconds ~/ 60;
  final rem = seconds % 60;
  if (min < 10 && rem > 0) return '$min 分 $rem 秒';
  return '$min 分钟';
}
