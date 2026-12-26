import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/credential_store.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/health_connect_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/interaction_widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const origin = 'https://api.test';
  final today = DateTime(2026, 7, 24, 18);

  Future<AccountPreferences> signIn(
    SharedPreferences prefs,
    FitRelayStore store,
    CredentialStore creds,
    String key,
  ) async {
    await creds.saveToken(prefs, token: 'tok_$key', origin: origin);
    await prefs.setBool('local_session_active', true);
    final scoped = await AccountPreferences.activateForLogin(
      prefs,
      origin: origin,
      apiKey: key,
    );
    store.handleAccountSwitch();
    return scoped;
  }

  test(
    'fetchCoachGreeting fences account epoch across health lookup, auth read, and in-flight HTTP',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      final storage = _GatedStorage();
      final creds = CredentialStore(storage: storage);
      final requests = <({String? auth, Map<String, dynamic> body})>[];
      Completer<http.Response>? pendingHttp;
      Completer<void>? httpStarted;

      final api = ApiClient(
        baseUrl: origin,
        store: store,
        credentialStore: creds,
        client: MockClient((req) async {
          if (req.url.path != '/v1/coach/greeting') {
            return http.Response('{}', 404);
          }
          requests.add((
            auth: req.headers['Authorization'],
            body: jsonDecode(req.body) as Map<String, dynamic>,
          ));
          if (httpStarted != null && !httpStarted.isCompleted) {
            httpStarted.complete();
          }
          final gate = pendingHttp;
          if (gate != null) {
            pendingHttp = null;
            return gate.future;
          }
          return http.Response(
            jsonEncode({
              'greeting': 'A的云端问候',
              'mood': 'wave',
              'tag': '深夜陪练',
              'source': 'ai',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      // Both accounts have weather sync enabled.
      await signIn(prefs, store, creds, 'EPOCH-B');
      await store.saveWeatherSyncEnabled(true);
      final scopedA = await signIn(prefs, store, creds, 'EPOCH-A');
      await store.saveWeatherSyncEnabled(true);
      await scopedA.setBool(MethodChannelHealthConnectService.consentKey, true);

      // 1) Switch during health status lookup: must abort before sending HTTP
      //    and never reuse A's weather/note/workout/sleep in fallback.
      final healthStarted = Completer<void>();
      final healthGate = Completer<HealthConnectStatus>();
      final duringHealth = api.fetchCoachGreeting(
        localHour: 14,
        hasTodayWorkout: true,
        daysSinceLastWorkout: 7,
        weather: '大雨 19°',
        healthContext: const {'sleep_minutes': 240, 'steps_today': 5200},
        lastWorkout: const {
          'self_note': 'A的纸条内容',
          'top_exercise': '深蹲',
          'top_load_kg': 120.0,
        },
        healthService: _GatedHealth(healthStarted, healthGate),
      );
      await healthStarted.future;
      await signIn(prefs, store, creds, 'EPOCH-B');
      healthGate.complete(HealthConnectStatus.unavailable);

      final healthResult = await duringHealth;
      expect(requests, isEmpty);
      expect(healthResult.source, 'local');
      expect(healthResult.greeting, isNot(contains('A的纸条内容')));
      expect(healthResult.greeting, isNot(contains('深蹲')));
      expect(healthResult.greeting, isNot(contains('下雨')));
      expect(healthResult.greeting, isNot(contains('拿下')));

      // 2) Switch during credential read inside _sendAuthed: must abort before
      //    sending A's payload under B's token.
      await signIn(prefs, store, creds, 'EPOCH-A');
      final readStarted = Completer<void>();
      final readGate = Completer<void>();
      storage
        ..readStarted = readStarted
        ..readGate = readGate;
      final duringAuth = api.fetchCoachGreeting(
        localHour: 14,
        hasTodayWorkout: true,
        daysSinceLastWorkout: 6,
        weather: '大雨 19°',
        lastWorkout: const {
          'self_note': 'A的认证前纸条',
          'top_exercise': '硬拉',
          'top_load_kg': 140.0,
        },
      );
      await readStarted.future;
      // Each CredentialStore queues its own reads and writes. Use a second
      // client over the same keychain to switch while the first read is held.
      await signIn(prefs, store, CredentialStore(storage: storage), 'EPOCH-B');
      readGate.complete();

      final authResult = await duringAuth;
      expect(requests, isEmpty);
      expect(authResult.source, 'local');
      expect(authResult.greeting, isNot(contains('A的认证前纸条')));
      expect(authResult.greeting, isNot(contains('硬拉')));
      expect(authResult.greeting, isNot(contains('下雨')));
      expect(authResult.greeting, isNot(contains('拿下')));

      // 3) Switch while HTTP POST is in flight: stale AI greeting is discarded
      //    and fallback omits A's content.
      await signIn(prefs, store, creds, 'EPOCH-A');
      httpStarted = Completer<void>();
      pendingHttp = Completer<http.Response>();
      final slowResponse = pendingHttp!;
      final duringHttp = api.fetchCoachGreeting(
        localHour: 14,
        hasTodayWorkout: true,
        daysSinceLastWorkout: 6,
        weather: '大雨 19°',
        lastWorkout: const {'self_note': 'A的在途纸条'},
      );
      await httpStarted.future;
      expect(requests.single.auth, 'Bearer tok_EPOCH-A');
      await signIn(prefs, store, creds, 'EPOCH-B');
      slowResponse.complete(
        http.Response(
          jsonEncode({
            'greeting': 'A的云端问候',
            'mood': 'wave',
            'tag': '深夜陪练',
            'source': 'ai',
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );

      final httpResult = await duringHttp;
      expect(httpResult.source, 'local');
      expect(httpResult.greeting, isNot(contains('A的云端问候')));
      expect(httpResult.greeting, isNot(contains('A的在途纸条')));
      expect(httpResult.greeting, isNot(contains('下雨')));
      expect(httpResult.greeting, isNot(contains('拿下')));
    },
  );

  testWidgets(
    'kept-alive HomeScreen resets greeting/weather on account switch when both accounts enable weather',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      final creds = CredentialStore(storage: _GatedStorage());

      // Pre-enable weather sync for both accounts.
      await signIn(prefs, store, creds, 'HOME-B');
      await store.saveWeatherSyncEnabled(true);
      await signIn(prefs, store, creds, 'HOME-A');
      await store.saveWeatherSyncEnabled(true);
      await store.saveWorkoutAndDeriveStats(
        WorkoutRecord(
          id: 'rec_a_1',
          completedAt: DateTime(2026, 7, 23, 19),
          durationSeconds: 1500,
          completedSets: 4,
          completedSetsByExercise: const {'lat_pulldown': 4},
          selfNote: 'A的纸条',
        ),
      );

      final greetRequests = <({String? auth, Map<String, dynamic> body})>[];
      Completer<http.Response>? pendingGreet;
      var inFlightStarted = false;
      final api = ApiClient(
        baseUrl: origin,
        store: store,
        credentialStore: creds,
        client: MockClient((req) async {
          if (req.url.path != '/v1/coach/greeting') {
            return http.Response('{}', 404);
          }
          final auth = req.headers['Authorization'];
          greetRequests.add((
            auth: auth,
            body: jsonDecode(req.body) as Map<String, dynamic>,
          ));
          final gate = pendingGreet;
          if (gate != null) {
            pendingGreet = null;
            inFlightStarted = true;
            return gate.future;
          }
          final greeting = auth == 'Bearer tok_HOME-B' ? 'B的专属问候' : 'A的专属问候';
          return http.Response(
            jsonEncode({
              'greeting': greeting,
              'mood': 'wave',
              'tag': '深夜陪练',
              'source': 'ai',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final snapA = EnvironmentSnapshot(
        locationLabel: '上海市 · 静安区',
        weatherLabel: '晴 33°',
        humidity: 70,
        updatedAt: today,
      );
      final snapB = EnvironmentSnapshot(
        locationLabel: '北京市 · 海淀区',
        weatherLabel: '多云 20°',
        humidity: 50,
        updatedAt: today,
      );
      final env = _SwitchableEnv(snapA);
      final tabs = CircularRevealTabController();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: CircularRevealTabScaffold(
            controller: tabs,
            tabs: [
              CircularRevealTabItem(
                label: '首页',
                icon: Icons.home_outlined,
                activeIcon: Icons.home,
                builder: (_) => HomeScreen(
                  date: today,
                  store: store,
                  apiClient: api,
                  environmentService: env,
                  healthService: const _NoHealth(),
                  autoCheckUpdate: false,
                  embeddedInShell: true,
                ),
              ),
              CircularRevealTabItem(
                label: '其他',
                icon: Icons.person_outline,
                activeIcon: Icons.person,
                builder: (_) => const Scaffold(body: Text('其他页')),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('上海市 · 静安区'), findsOneWidget);
      expect(find.textContaining('A的专属问候'), findsOneWidget);

      // Same-account tab switch does not resend greeting or re-locate.
      final greetsBeforeTab = greetRequests.length;
      final refreshesBeforeTab = env.refreshCalls;
      tabs.switchTo(1);
      await tester.pumpAndSettle();
      tabs.switchTo(0);
      await tester.pumpAndSettle();
      expect(greetRequests.length, greetsBeforeTab);
      expect(env.refreshCalls, refreshesBeforeTab);

      // Start an in-flight greeting for A, then switch directly to B (weather ON).
      pendingGreet = Completer<http.Response>();
      final slowGreetA = pendingGreet!;
      await store.updateRecordSummary(recordId: 'rec_a_1', selfNote: 'A的新纸条');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(inFlightStarted, isTrue);

      env.current = snapB;
      await signIn(prefs, store, creds, 'HOME-B');
      await tester.pump();
      expect(find.textContaining('上海市 · 静安区'), findsNothing);
      expect(find.textContaining('A的新纸条'), findsNothing);

      slowGreetA.complete(
        http.Response(
          jsonEncode({
            'greeting': 'A的过期在途问候',
            'mood': 'wave',
            'tag': '深夜陪练',
            'source': 'ai',
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('上海市 · 静安区'), findsNothing);
      expect(find.textContaining('A的专属问候'), findsNothing);
      expect(find.textContaining('A的过期在途问候'), findsNothing);
      expect(find.textContaining('北京市 · 海淀区'), findsOneWidget);
      expect(find.textContaining('B的专属问候'), findsOneWidget);

      final bRequests = greetRequests
          .where((r) => r.auth == 'Bearer tok_HOME-B')
          .toList();
      expect(bRequests, isNotEmpty);
      for (final req in bRequests) {
        expect(req.body['weather'], isNot('晴 33°'));
        final lastWorkout = req.body['last_workout'] as Map<String, dynamic>?;
        expect(lastWorkout?['self_note'], isNull);
      }
      expect(bRequests.last.body['weather'], '多云 20°');

      // Settled greeting on B is also cleared immediately when switching back to A.
      env.current = snapA;
      await signIn(prefs, store, creds, 'HOME-A');
      await tester.pump();
      expect(find.textContaining('北京市 · 海淀区'), findsNothing);
      expect(find.textContaining('B的专属问候'), findsNothing);

      await tester.pumpAndSettle();
      expect(find.textContaining('上海市 · 静安区'), findsOneWidget);
      expect(find.textContaining('A的专属问候'), findsOneWidget);
    },
  );
}

class _GatedStorage implements SecureKeyValueStorage {
  final Map<String, String> _m = {};
  Completer<void>? readStarted;
  Completer<void>? readGate;

  @override
  Future<String?> read(String k) async {
    final gate = readGate;
    if (gate != null) {
      readGate = null;
      if (readStarted != null && !readStarted!.isCompleted) {
        readStarted!.complete();
      }
      await gate.future;
    }
    return _m[k];
  }

  @override
  Future<void> write(String k, String v) async => _m[k] = v;

  @override
  Future<void> delete(String k) async => _m.remove(k);
}

class _NoHealth implements HealthConnectService {
  const _NoHealth();
  @override
  Future<HealthConnectStatus> getStatus() async =>
      HealthConnectStatus.unavailable;
  @override
  Future<bool> requestPermissions() async => false;
  @override
  Future<HealthSnapshot?> readRecentSummary() async => null;
  @override
  Future<HealthSnapshot?> cachedSummary() async => null;
  @override
  Future<void> openSettings() async {}
}

class _GatedHealth extends _NoHealth {
  const _GatedHealth(this.started, this.gate);
  final Completer<void> started;
  final Completer<HealthConnectStatus> gate;

  @override
  Future<HealthConnectStatus> getStatus() {
    if (!started.isCompleted) started.complete();
    return gate.future;
  }
}

class _SwitchableEnv implements EnvironmentService {
  _SwitchableEnv(this.current);
  EnvironmentSnapshot current;
  int refreshCalls = 0;

  @override
  Future<EnvironmentSnapshot?> cached() async => current;

  @override
  Future<EnvironmentSnapshot> refresh() async {
    refreshCalls++;
    return current;
  }
}
