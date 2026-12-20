import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'features/auth/login_screen.dart';
import 'features/home/home_screen.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'services/api_client.dart';
import 'theme/app_theme.dart';

class SuilianApp extends StatefulWidget {
  const SuilianApp({super.key, this.apiClient});

  final ApiClient? apiClient;

  @override
  State<SuilianApp> createState() => _SuilianAppState();
}

class _SuilianAppState extends State<SuilianApp> {
  late final ApiClient _apiClient = widget.apiClient ?? ApiClient();
  bool _loggedIn = false;
  bool _onboardingCompleted = false;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _restore();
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
  }

  Future<void> _loginWithKey(String apiKey) async {
    await _apiClient.loginWithApiKey(apiKey);
    if (!mounted) return;
    setState(() => _loggedIn = true);
  }

  Future<void> _logout() async {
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
            ? HomeScreen(onLogout: _logout, apiClient: _apiClient)
            : OnboardingScreen(
                onCompleted: _completeOnboarding,
                apiClient: _apiClient,
              ),
      ),
    );
  }
}
