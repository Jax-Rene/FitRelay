import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'features/auth/login_screen.dart';
import 'features/home/main_tab_shell.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'services/active_workout_coordinator.dart';
import 'services/api_client.dart';
import 'services/local_store.dart';
import 'services/update_service.dart';
import 'theme/app_theme.dart';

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
  final _navigatorKey = GlobalKey<NavigatorState>();
  late final FitRelayStore _store = FitRelayStore();
  late final ApiClient _apiClient =
      widget.apiClient ?? ApiClient(store: _store);
  late final UpdateService _updateService =
      widget.updateService ?? UpdateService(baseUrl: _apiClient.baseUrl);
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
    WidgetsBinding.instance.addObserver(this);
    _restore();
  }

  @override
  void dispose() {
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
    if (!mounted) return;
    setState(() {
      _loggedIn = preferences.getBool('local_session_active') ?? false;
      _onboardingCompleted =
          preferences.getBool('onboarding_completed') ?? false;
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
    _checkingAutoUpdate = true;
    try {
      final result = await _updateService.checkForUpdate();
      if (result != null) {
        _lastUpdateCheckAt = DateTime.now();
      }
      if (!mounted || result == null || !result.hasUpdate) return;
      final latestBuild = effectiveBuildNumber(result.latest.versionCode);
      final alreadyPrompted = await _store.loadPromptedUpdateCode();
      if (alreadyPrompted != null &&
          effectiveBuildNumber(alreadyPrompted) == latestBuild) {
        return;
      }
      await _store.savePromptedUpdateCode(result.latest.versionCode);
      if (!mounted || ActiveWorkoutCoordinator.instance.isWorkoutScreenOpen) {
        return;
      }
      ActiveWorkoutCoordinator.instance.setPendingUpdate(result);
    } catch (_) {
      // Silent background check: ignore offline/transient failures.
    } finally {
      _checkingAutoUpdate = false;
    }
  }

  Future<void> _loginWithKey(String apiKey) async {
    await _apiClient.loginWithApiKey(apiKey);
    if (!mounted) return;
    setState(() => _loggedIn = true);
    unawaited(_store.syncWithRemote());
    if (widget.autoCheckUpdate && _onboardingCompleted) {
      unawaited(_checkForUpdateSilently());
    }
  }

  Future<void> _logout() async {
    ActiveWorkoutCoordinator.instance.clearWorkout();
    await _store.resetLocalSyncState();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool('local_session_active', false);
    await preferences.remove('access_token');
    await preferences.remove('access_token_origin');
    await preferences.remove('saved_api_key');
    if (!mounted) return;
    setState(() => _loggedIn = false);
  }

  Future<void> _completeOnboarding() async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool('onboarding_completed', true);
    if (!mounted) return;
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
        title: '随练',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: themeMode,
        home: !_ready
            ? const Scaffold(body: Center(child: CircularProgressIndicator()))
            : !_loggedIn
            ? LoginScreen(onLogin: _loginWithKey)
            : _onboardingCompleted
            ? MainTabShell(
                onLogout: _logout,
                apiClient: _apiClient,
                updateService: _updateService,
                store: _store,
                autoCheckUpdate: false,
              )
            : OnboardingScreen(
                onCompleted: _completeOnboarding,
                apiClient: _apiClient,
                store: _store,
              ),
      ),
    );
  }
}
