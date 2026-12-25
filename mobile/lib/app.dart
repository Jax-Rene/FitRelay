import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'features/auth/login_screen.dart';
import 'features/home/main_tab_shell.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'services/api_client.dart';
import 'services/local_store.dart';
import 'services/update_service.dart';
import 'theme/app_theme.dart';
import 'widgets/kimo_floating_chat.dart';
import 'widgets/update_dialog.dart';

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
  bool _updateDialogVisible = false;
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
    if (widget.autoCheckUpdate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _checkForUpdateSilently();
        }
      });
    }
  }

  Future<void> _checkForUpdateSilently({bool fromResume = false}) async {
    if (_checkingAutoUpdate || _updateDialogVisible) return;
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
      final navContext = _navigatorKey.currentContext;
      if (navContext == null || !navContext.mounted) return;
      _updateDialogVisible = true;
      try {
        await showUpdateDialog(
          navContext,
          result: result,
          updateService: _updateService,
        );
      } finally {
        _updateDialogVisible = false;
      }
    } catch (_) {
      // Silent background check: ignore offline/transient failures and allow retry.
    } finally {
      _checkingAutoUpdate = false;
    }
  }

  Future<void> _loginWithKey(String apiKey) async {
    await _apiClient.loginWithApiKey(apiKey);
    if (!mounted) return;
    setState(() => _loggedIn = true);
    unawaited(_store.syncWithRemote());
  }

  Future<void> _logout() async {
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
        builder: (context, child) => KimoFloatingOverlay(
          visible: _ready && _loggedIn && _onboardingCompleted,
          navigatorKey: _navigatorKey,
          store: _store,
          apiClient: _apiClient,
          child: child ?? const SizedBox.shrink(),
        ),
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
              ),
      ),
    );
  }
}
