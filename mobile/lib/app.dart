import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'features/auth/login_screen.dart';
import 'features/home/main_tab_shell.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'services/account_preferences.dart';
import 'services/active_workout_coordinator.dart';
import 'services/api_client.dart';
import 'services/local_store.dart';
import 'services/update_service.dart';
import 'theme/app_theme.dart';
import 'widgets/adaptive_layout.dart';

class SuilianApp extends StatefulWidget {
  const SuilianApp({
    super.key,
    this.apiClient,
    this.updateService,
    this.autoCheckUpdate = true,
    this.autoUpdateCooldown = const Duration(seconds: 60),
  });

  final ApiClient? apiClient;
  final UpdateService? updateService;
  final bool autoCheckUpdate;
  final Duration autoUpdateCooldown;

  @override
  State<SuilianApp> createState() => _SuilianAppState();
}

class _SuilianAppState extends State<SuilianApp> with WidgetsBindingObserver {
  static const _sessionExpiredHint = '登录已过期，请重新输入密钥';

  final _navigatorKey = GlobalKey<NavigatorState>();
  late final FitRelayStore _store = FitRelayStore();
  late final ApiClient _apiClient =
      widget.apiClient ??
      ApiClient(store: _store, appVersionReader: _readInstalledAppVersion);
  late final UpdateService _updateService =
      widget.updateService ?? UpdateService(baseUrl: _apiClient.baseUrl);
  late final StreamSubscription<void> _expiry;
  String? _activeAccountId;
  String? _loginNotice;
  bool _loggedIn = false;
  bool _onboardingCompleted = false;
  bool _ready = false;
  bool _wasPaused = false;
  bool _checkingAutoUpdate = false;
  DateTime? _lastUpdateCheckAt;

  @override
  void initState() {
    super.initState();
    _store.attachRemoteSync(_apiClient);
    _expiry = ApiClient.sessionExpired.listen(
      (_) => _closeSession(expired: true),
    );
    WidgetsBinding.instance.addObserver(this);
    _restore();
  }

  @override
  void dispose() {
    _expiry.cancel();
    _store.cancelPendingSyncTimers();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _wasPaused = true;
    } else if (state == AppLifecycleState.resumed &&
        widget.autoCheckUpdate &&
        _ready &&
        _wasPaused) {
      _wasPaused = false;
      _checkForUpdateSilently(fromResume: true);
    }
  }

  Future<void> _restore() async {
    final results = await Future.wait([
      SharedPreferences.getInstance(),
      AppThemeController.load(),
    ]);
    final preferences = results[0] as SharedPreferences;
    final accountPrefs = await AccountPreferences.restoreSession(
      preferences,
      expectedOrigin: _apiClient.baseUrl,
      defaultOrigin: _apiClient.baseUrl,
      credentialStore: _apiClient.credentialStore,
    );
    final loggedIn = accountPrefs.isScoped && accountPrefs.isStillActive();
    final onboardingCompleted = loggedIn
        ? (accountPrefs.getBool('onboarding_completed') ?? false)
        : false;
    if (!mounted) return;
    setState(() {
      _activeAccountId = loggedIn ? accountPrefs.accountId : null;
      _loggedIn = loggedIn;
      _onboardingCompleted = onboardingCompleted;
      if (loggedIn) {
        _loginNotice = null;
      }
      _ready = true;
    });
    if (_loggedIn) {
      unawaited(_store.syncWithRemote());
    }
    if (widget.autoCheckUpdate && _loggedIn && _onboardingCompleted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _checkForUpdateSilently();
        }
      });
    }
  }

  /// Checks for updates silently without blocking login, onboarding, or
  /// an active workout. Each new version is surfaced once as a non-modal
  /// banner on Home rather than an interrupting modal dialog.
  Future<void> _checkForUpdateSilently({bool fromResume = false}) async {
    if (_checkingAutoUpdate) return;
    if (!_loggedIn || !_onboardingCompleted) return;
    if (ActiveWorkoutCoordinator.instance.isWorkoutScreenOpen) return;
    final lastCheck = _lastUpdateCheckAt;
    if (fromResume &&
        lastCheck != null &&
        DateTime.now().difference(lastCheck) < widget.autoUpdateCooldown) {
      return;
    }
    final sessionEpoch = AccountPreferences.currentEpoch;
    _checkingAutoUpdate = true;
    try {
      final result = await _updateService.checkForUpdate();
      if (result != null) {
        _lastUpdateCheckAt = DateTime.now();
      }
      if (!mounted ||
          sessionEpoch != AccountPreferences.currentEpoch ||
          result == null ||
          !result.hasUpdate) {
        return;
      }
      final latestBuild = effectiveBuildNumber(result.latest.versionCode);
      final alreadyPrompted = await _store.loadPromptedUpdateCode();
      if (alreadyPrompted != null &&
          effectiveBuildNumber(alreadyPrompted) == latestBuild) {
        return;
      }
      await _store.savePromptedUpdateCode(result.latest.versionCode);
      if (!mounted ||
          sessionEpoch != AccountPreferences.currentEpoch ||
          ActiveWorkoutCoordinator.instance.isWorkoutScreenOpen) {
        return;
      }
      ActiveWorkoutCoordinator.instance.setPendingUpdate(result);
    } catch (_) {
      // Silent background check: ignore offline/transient failures.
    } finally {
      _checkingAutoUpdate = false;
    }
  }

  Future<String?> _readInstalledAppVersion() async =>
      (await _updateService.currentVersion())?.versionName;

  Future<void> _loginWithKey(String apiKey) async {
    await _apiClient.loginWithApiKey(apiKey);
    final preferences = await SharedPreferences.getInstance();
    final accountPrefs = await AccountPreferences.resolve(preferences);
    if (!accountPrefs.isScoped || !accountPrefs.isStillActive()) return;
    _store.handleAccountSwitch();
    final onboardingCompleted =
        accountPrefs.getBool('onboarding_completed') ?? false;
    if (!mounted) return;
    setState(() {
      _activeAccountId = accountPrefs.accountId;
      _loggedIn = true;
      _onboardingCompleted = onboardingCompleted;
      _loginNotice = null;
    });
    unawaited(_store.syncWithRemote());
    if (widget.autoCheckUpdate && _onboardingCompleted) {
      unawaited(_checkForUpdateSilently());
    }
  }

  Future<void> _logout() async {
    await _apiClient.clearLocalCredentials();
    _closeSession();
  }

  void _closeSession({bool expired = false}) {
    ActiveWorkoutCoordinator.instance.clearWorkout();
    _store.handleAccountSwitch();
    if (!mounted) return;
    _navigatorKey.currentState?.popUntil((route) => route.isFirst);
    setState(() {
      _activeAccountId = null;
      _loggedIn = false;
      _onboardingCompleted = false;
      _loginNotice = expired ? _sessionExpiredHint : null;
    });
  }

  Future<void> _completeOnboarding() async {
    final accountPrefs = await AccountPreferences.resolve();
    if (!accountPrefs.canWrite || !accountPrefs.isStillActive()) return;
    await accountPrefs.setBool('onboarding_completed', true);
    if (!mounted || !accountPrefs.isStillActive()) return;
    setState(() => _onboardingCompleted = true);
    if (widget.autoCheckUpdate) {
      unawaited(_checkForUpdateSilently());
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: AppThemeController.mode,
      builder: (context, themeMode, _) => MaterialApp(
        navigatorKey: _navigatorKey,
        title: 'Fitrelay',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: themeMode,
        builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
          value:
              (Theme.of(context).brightness == Brightness.dark
                      ? SystemUiOverlayStyle.light
                      : SystemUiOverlayStyle.dark)
                  .copyWith(statusBarColor: Colors.transparent),
          child: TrainingViewport(
            singlePane: !_loggedIn || !_onboardingCompleted,
            child: child!,
          ),
        ),
        home: !_ready
            ? const Scaffold(body: Center(child: CircularProgressIndicator()))
            : !_loggedIn
            ? LoginScreen(onLogin: _loginWithKey, notice: _loginNotice)
            : _onboardingCompleted
            ? KeyedSubtree(
                key: ValueKey('main_${_activeAccountId ?? 'anon'}'),
                child: MainTabShell(
                  onLogout: _logout,
                  apiClient: _apiClient,
                  updateService: _updateService,
                  store: _store,
                  autoCheckUpdate: false,
                ),
              )
            : KeyedSubtree(
                key: ValueKey('onboarding_${_activeAccountId ?? 'anon'}'),
                child: OnboardingScreen(
                  onCompleted: _completeOnboarding,
                  apiClient: _apiClient,
                  store: _store,
                ),
              ),
      ),
    );
  }
}
