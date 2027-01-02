import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/account/account_screen.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/credential_store.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/health_connect_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/interaction_widgets.dart';

import 'helpers/account_navigation.dart';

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

  Future<void> seedEnv(AccountPreferences acct, String city, String w) async {
    await acct.setString('environment_location', city);
    await acct.setString('environment_weather', w);
    await acct.setInt('environment_humidity', 60);
    await acct.setInt('environment_updated_at_ms', 1000);
  }

  testWidgets(
    'dashboard headings and health actions stay readable at 320 dp with large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 625);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      final store = FitRelayStore();
      await store.saveTodayCachedPlan(fallbackPlan(40), now: today);
      const health = _PendingHealth();
      Widget host(Widget child) => MaterialApp(
        theme: AppTheme.dark,
        builder: (context, nav) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(1.8), boldText: true),
          child: nav!,
        ),
        home: child,
      );
      await tester.pumpWidget(
        host(
          HomeScreen(
            store: store,
            date: today,
            healthService: health,
            autoCheckUpdate: false,
            embeddedInShell: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final date = find.textContaining('月 ${today.day} 日 · 周');
      final coach = find.byKey(const ValueKey('home_kimo_button'));
      expect(
        tester.getRect(coach).top,
        greaterThan(tester.getRect(date).bottom),
      );
      expect(find.text('继续今日计划'), findsOneWidget);
      expect(find.text(fallbackPlan(40).title), findsOneWidget);
      expect(find.textContaining('确认当前账号读取'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        host(
          AccountScreen(
            onLogout: () async {},
            store: store,
            healthService: health,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);
      final authorize = find.text('允许当前账号读取');
      final settings = find.text('健康管理设置');
      expect(
        tester.getRect(settings).top,
        greaterThan(tester.getRect(authorize).bottom),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'kept-alive Home gates weather, drops in-flight refresh/greeting, avoids re-locating',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      final creds = CredentialStore(storage: _MemStorage());
      final scopedA = await signIn(prefs, store, creds, 'WEATHER-UI-A');
      await seedEnv(scopedA, '旧城市 · 静安区', '晴 33°');

      final greetBodies = <Map<String, dynamic>>[];
      Completer<http.Response>? pendingGreet;
      final api = ApiClient(
        baseUrl: origin,
        store: store,
        credentialStore: creds,
        client: MockClient((req) async {
          if (req.url.path != '/v1/coach/greeting') {
            return http.Response('{}', 404);
          }
          greetBodies.add(jsonDecode(req.body) as Map<String, dynamic>);
          final gate = pendingGreet;
          if (gate != null) {
            pendingGreet = null;
            return gate.future;
          }
          return http.Response(
            jsonEncode({
              'greeting': '准备开练',
              'mood': 'wave',
              'tag': '陪练',
              'source': 'ai',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final env = _FakeEnv(
        cachedSnap: EnvironmentSnapshot(
          locationLabel: '旧城市 · 静安区',
          weatherLabel: '晴 33°',
          humidity: 70,
          updatedAt: today,
        ),
        freshSnap: EnvironmentSnapshot(
          locationLabel: '杭州市 · 西湖区',
          weatherLabel: '多云 25°',
          humidity: 58,
          updatedAt: today,
        ),
      );
      var locationAccessCalls = 0;
      Future<void> Function() locationAccessHandler = () async {
        locationAccessCalls++;
        throw const EnvironmentException('未获得定位权限');
      };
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
                label: '我的',
                icon: Icons.person_outline,
                activeIcon: Icons.person,
                builder: (_) => AccountScreen(
                  onLogout: () async {},
                  store: store,
                  apiClient: api,
                  healthService: const _NoHealth(),
                  requestWeatherLocationAccess: () => locationAccessHandler(),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(env.cachedCalls, 0);
      expect(env.refreshCalls, 0);
      expect(find.textContaining('旧城市'), findsNothing);
      expect(greetBodies.last.containsKey('weather'), isFalse);

      tabs.switchTo(1);
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);
      final sw = find.byKey(const ValueKey('weather_sync_switch'));
      await tester.scrollUntilVisible(
        sw,
        300,
        scrollable: find.descendant(
          of: find.byType(AccountScreen),
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.textContaining('大致位置'), findsWidgets);
      expect(find.textContaining('不含坐标'), findsWidgets);

      // Permission denied keeps switch off and shows explicit notice.
      await tester.ensureVisible(sw);
      await tester.pumpAndSettle();
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(locationAccessCalls, 1);
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);
      expect(await store.loadWeatherSyncEnabled(), isFalse);
      expect(env.refreshCalls, 0);
      expect(find.text('未获得定位权限'), findsOneWidget);
      ScaffoldMessenger.of(
        tester.element(find.byType(AccountScreen)),
      ).clearSnackBars();
      await tester.pumpAndSettle();

      // Disabled location service keeps switch off and shows explicit notice.
      locationAccessHandler = () async {
        locationAccessCalls++;
        throw const EnvironmentException('请先开启系统定位');
      };
      await tester.ensureVisible(sw);
      await tester.pumpAndSettle();
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(locationAccessCalls, 2);
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);
      expect(await store.loadWeatherSyncEnabled(), isFalse);
      expect(env.refreshCalls, 0);
      expect(find.text('请先开启系统定位'), findsOneWidget);
      ScaffoldMessenger.of(
        tester.element(find.byType(AccountScreen)),
      ).clearSnackBars();
      await tester.pumpAndSettle();

      // Granted authorization enables weather sync and triggers refresh once.
      locationAccessHandler = () async {
        locationAccessCalls++;
      };
      await tester.ensureVisible(sw);
      await tester.pumpAndSettle();
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(locationAccessCalls, 3);
      expect(tester.widget<SwitchListTile>(sw).value, isTrue);
      expect(await store.loadWeatherSyncEnabled(), isTrue);
      expect(env.refreshCalls, 1);

      await store.saveMemory(
        CoachMemory(
          id: 'm1',
          type: MemoryType.preference,
          content: '偏好哑铃',
          source: 'user',
          confidence: 1,
          status: 'confirmed',
          createdAtMs: 1,
          updatedAtMs: 1,
        ),
      );
      await tester.pumpAndSettle();
      expect(env.refreshCalls, 1);

      tabs.switchTo(0);
      await tester.pumpAndSettle();
      expect(find.textContaining('杭州市 · 西湖区'), findsOneWidget);
      expect(greetBodies.last['weather'], '多云 25°');

      await store.saveWeatherSyncEnabled(false);
      await tester.pumpAndSettle();
      expect(find.textContaining('杭州市 · 西湖区'), findsNothing);
      for (final k in FitRelayStore.environmentCacheKeys) {
        expect(scopedA.containsKey(k), isFalse);
      }

      final slowRefresh = Completer<EnvironmentSnapshot>();
      env.pendingRefresh = slowRefresh;
      pendingGreet = Completer<http.Response>();
      final slowGreet = pendingGreet!;
      await store.saveWeatherSyncEnabled(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(env.refreshCalls, 2);

      await store.saveWeatherSyncEnabled(false);
      await tester.pump(const Duration(milliseconds: 50));
      slowRefresh.complete(
        EnvironmentSnapshot(
          locationLabel: '过期城市',
          weatherLabel: '大雨 19°',
          humidity: 90,
          updatedAt: today,
        ),
      );
      slowGreet.complete(
        http.Response(
          jsonEncode({
            'greeting': '过期天气问候',
            'mood': 'wave',
            'tag': '深夜陪练',
            'source': 'ai',
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('过期城市'), findsNothing);
      expect(find.textContaining('过期天气问候'), findsNothing);
      expect(greetBodies.last.containsKey('weather'), isFalse);
    },
  );

  testWidgets(
    'saveProfile refreshes Home and clears todayCachedPlan only on limitation change',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = FitRelayStore();
      await store.saveWorkoutAndDeriveStats(
        WorkoutRecord(
          id: 'rec_y',
          completedAt: DateTime(2026, 7, 23, 19),
          durationSeconds: 1500,
          completedSets: 4,
          completedSetsByExercise: const {'lat_pulldown': 4},
        ),
      );
      await store.saveCoursePack(
        buildStarterCoursePacks().first.copyWith(
          name: '我的保留课程包',
          isBuiltIn: false,
        ),
      );
      await store.saveTodayCachedPlan(fallbackPlan(40), now: today);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: today,
            store: store,
            healthService: const _NoHealth(),
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('继续今日计划'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('cancel_today_plan_button')),
        findsOneWidget,
      );

      final revBefore = FitRelayStore.revision.value;
      await store.saveProfile(UserProfile(weightKg: 74, limitation: '暂无'));
      await tester.pumpAndSettle();
      expect(FitRelayStore.revision.value, greaterThan(revBefore));
      expect(find.text('继续今日计划'), findsOneWidget);

      await store.saveProfile(UserProfile(weightKg: 74, limitation: '膝盖'));
      await tester.pumpAndSettle();
      expect(await store.loadTodayCachedPlan(now: today), isNull);
      expect(find.text('继续今日计划'), findsNothing);
      expect(
        find.byKey(const ValueKey('cancel_today_plan_button')),
        findsNothing,
      );
      expect(find.textContaining('需留意的部位：膝盖。'), findsOneWidget);

      await store.saveTodayCachedPlan(fallbackPlan(35), now: today);
      await store.saveActiveSession(
        ActiveWorkoutSession(
          sessionId: 'sess_keep',
          plan: fallbackPlan(35),
          startedAtMs: 1000,
          currentExerciseIndex: 0,
          perExerciseSetIndex: const {0: 1},
          perExerciseLoadKg: const {0: 40},
          perExerciseReps: const {0: 12},
          perExerciseRestSeconds: const {0: 90},
          completedSetLogs: const [],
          skippedExerciseIndices: const [],
          updatedAtMs: 2000,
        ),
      );
      await store.saveProfile(UserProfile(weightKg: 74, limitation: '腰背'));
      expect(await store.loadTodayCachedPlan(now: today), isNull);
      expect((await store.loadActiveSession())?.sessionId, 'sess_keep');
      expect((await store.loadRecords()).single.id, 'rec_y');
      expect((await store.loadCoursePacks()).single.name, '我的保留课程包');
    },
  );

  test(
    'weather toggle, cache, and greeting weather stay isolated across same-device accounts',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      final creds = CredentialStore(storage: _MemStorage());
      final envService = LiveEnvironmentService();
      final greetBodies = <Map<String, dynamic>>[];
      var fail = false;
      final api = ApiClient(
        baseUrl: origin,
        store: store,
        credentialStore: creds,
        client: MockClient((req) async {
          if (req.url.path != '/v1/coach/greeting') {
            return http.Response('{}', 404);
          }
          greetBodies.add(jsonDecode(req.body) as Map<String, dynamic>);
          return fail
              ? http.Response('err', 503)
              : http.Response(
                  jsonEncode({
                    'greeting': 'ok',
                    'mood': 'wave',
                    'tag': '陪练',
                    'source': 'ai',
                  }),
                  200,
                  headers: {'content-type': 'application/json; charset=utf-8'},
                );
        }),
      );

      final scopedA = await signIn(prefs, store, creds, 'ISO-A');
      await store.saveWeatherSyncEnabled(true);
      await seedEnv(scopedA, '上海市 · 徐汇区', '晴 27°');
      await api.fetchCoachGreeting(
        localHour: 10,
        hasTodayWorkout: false,
        weather: '晴 27°',
      );
      expect(greetBodies.last['weather'], '晴 27°');

      await AccountPreferences.signOut(prefs, credentialStore: creds);
      store.handleAccountSwitch();
      final scopedB = await signIn(prefs, store, creds, 'ISO-B');
      expect(await store.loadWeatherSyncEnabled(), isFalse);
      expect(await envService.cached(), isNull);
      await expectLater(
        envService.refresh(),
        throwsA(isA<EnvironmentException>()),
      );
      fail = true;
      final localB = await api.fetchCoachGreeting(
        localHour: 10,
        hasTodayWorkout: false,
        weather: '晴 27°',
      );
      expect(greetBodies.last.containsKey('weather'), isFalse);
      expect(localB.greeting, isNot(contains('27°')));
      fail = false;

      await store.saveWeatherSyncEnabled(true);
      await seedEnv(scopedB, '北京市 · 海淀区', '多云 20°');
      await store.saveWeatherSyncEnabled(false);
      expect(await envService.cached(), isNull);
      for (final k in FitRelayStore.environmentCacheKeys) {
        expect(scopedB.containsKey(k), isFalse);
      }

      await AccountPreferences.signOut(prefs, credentialStore: creds);
      store.handleAccountSwitch();
      await signIn(prefs, store, creds, 'ISO-A');
      expect(await store.loadWeatherSyncEnabled(), isTrue);
      expect((await envService.cached())?.locationLabel, '上海市 · 徐汇区');
      await store.saveWeatherSyncEnabled(false);
      expect(await envService.cached(), isNull);
      await api.fetchCoachGreeting(
        localHour: 10,
        hasTodayWorkout: false,
        weather: '晴 27°',
      );
      expect(greetBodies.last.containsKey('weather'), isFalse);
    },
  );

  testWidgets(
    'AccountScreen weather toggle drops late permission grant across account switch',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      final creds = CredentialStore(storage: _MemStorage());
      await signIn(prefs, store, creds, 'EPOCH-A');

      final pendingGrant = Completer<void>();
      var accessCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: AccountScreen(
            onLogout: () async {},
            store: store,
            healthService: const _NoHealth(),
            requestWeatherLocationAccess: () {
              accessCalls++;
              if (accessCalls == 1) return pendingGrant.future;
              return Future<void>.value();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);

      final sw = find.byKey(const ValueKey('weather_sync_switch'));
      await tester.scrollUntilVisible(
        sw,
        300,
        scrollable: find.descendant(
          of: find.byType(AccountScreen),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.ensureVisible(sw);
      await tester.pumpAndSettle();
      await tester.tap(sw);
      await tester.pump();
      expect(accessCalls, 1);

      await AccountPreferences.signOut(prefs, credentialStore: creds);
      store.handleAccountSwitch();
      await signIn(prefs, store, creds, 'EPOCH-B');
      await tester.pumpAndSettle();

      pendingGrant.complete();
      await tester.pumpAndSettle();
      expect(await store.loadWeatherSyncEnabled(), isFalse);
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);

      // Account B is not blocked by Account A's stale permission request.
      await tester.ensureVisible(sw);
      await tester.pumpAndSettle();
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(accessCalls, 2);
      expect(await store.loadWeatherSyncEnabled(), isTrue);
      expect(tester.widget<SwitchListTile>(sw).value, isTrue);
    },
  );

  test(
    'LiveEnvironmentService checks quietly on refresh, requests only when asked, coarsens coordinates, and fences epochs',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      final creds = CredentialStore(storage: _MemStorage());
      await signIn(prefs, store, creds, 'ENV-A');
      await store.saveWeatherSyncEnabled(true);

      // ensureLocationAccess avoids re-prompting when already authorized.
      var promptCount = 0;
      await LiveEnvironmentService.ensureLocationAccess(
        requestPermission: true,
        isLocationServiceEnabled: () async => true,
        checkPermission: () async => LocationPermission.whileInUse,
        requestLocationPermission: () async {
          promptCount++;
          return LocationPermission.whileInUse;
        },
      );
      expect(promptCount, 0);

      // ensureLocationAccess prompts once when denied and rejects if refused.
      await expectLater(
        LiveEnvironmentService.ensureLocationAccess(
          requestPermission: true,
          isLocationServiceEnabled: () async => true,
          checkPermission: () async => LocationPermission.denied,
          requestLocationPermission: () async {
            promptCount++;
            return LocationPermission.denied;
          },
        ),
        throwsA(
          isA<EnvironmentException>().having(
            (e) => e.message,
            'message',
            '未获得定位权限',
          ),
        ),
      );
      expect(promptCount, 1);

      // ensureLocationAccess fails cleanly when location service is off.
      await expectLater(
        LiveEnvironmentService.ensureLocationAccess(
          requestPermission: true,
          isLocationServiceEnabled: () async => false,
          checkPermission: () async => LocationPermission.denied,
          requestLocationPermission: () async {
            promptCount++;
            return LocationPermission.whileInUse;
          },
        ),
        throwsA(
          isA<EnvironmentException>().having(
            (e) => e.message,
            'message',
            '请先开启系统定位',
          ),
        ),
      );
      expect(promptCount, 1);

      // ensureLocationAccess fails cleanly when permanently denied without prompting.
      await expectLater(
        LiveEnvironmentService.ensureLocationAccess(
          requestPermission: true,
          isLocationServiceEnabled: () async => true,
          checkPermission: () async => LocationPermission.deniedForever,
          requestLocationPermission: () async {
            promptCount++;
            return LocationPermission.whileInUse;
          },
        ),
        throwsA(
          isA<EnvironmentException>().having(
            (e) => e.message,
            'message',
            '定位权限已关闭，请在系统设置中开启',
          ),
        ),
      );
      expect(promptCount, 1);

      // Cold-start refresh only checks permission and never prompts.
      var readCoordsCalled = false;
      final deniedRefreshService = LiveEnvironmentService(
        isLocationServiceEnabled: () async => true,
        checkPermission: () async => LocationPermission.denied,
        readCoordinates: (_) async {
          readCoordsCalled = true;
          return (latitude: 30.274159, longitude: 120.155182);
        },
      );
      await expectLater(
        deniedRefreshService.refresh(),
        throwsA(
          isA<EnvironmentException>().having(
            (e) => e.message,
            'message',
            '未获得定位权限',
          ),
        ),
      );
      expect(readCoordsCalled, isFalse);

      // Coarsens coordinates to 2 decimal places with low accuracy while
      // preserving main urban district weather display.
      LocationSettings? usedSettings;
      (double, double)? geocodedCoords;
      Uri? weatherUri;
      final coarseService = LiveEnvironmentService(
        client: MockClient((req) async {
          weatherUri = req.url;
          return http.Response(
            jsonEncode({
              'current': {
                'temperature_2m': 24.6,
                'relative_humidity_2m': 58,
                'weather_code': 2,
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
        isLocationServiceEnabled: () async => true,
        checkPermission: () async => LocationPermission.whileInUse,
        readCoordinates: (settings) async {
          usedSettings = settings;
          return (latitude: 30.274159, longitude: 120.155182);
        },
        placemarkFromCoordinates: (lat, lon) async {
          geocodedCoords = (lat, lon);
          return const [Placemark(locality: '杭州市', subLocality: '西湖区')];
        },
      );

      final snap = await coarseService.refresh();
      expect(usedSettings?.accuracy, LocationAccuracy.low);
      expect(geocodedCoords, (30.27, 120.16));
      expect(weatherUri?.queryParameters['latitude'], '30.27');
      expect(weatherUri?.queryParameters['longitude'], '120.16');
      expect(snap.locationLabel, '杭州市 · 西湖区');
      expect(snap.weatherLabel, '多云 25°');
      expect(snap.humidity, 58);

      // Late refresh completion after account switch cannot write to new user.
      final coordsStarted = Completer<void>();
      final pendingCoords = Completer<LocationCoordinates?>();
      final slowService = LiveEnvironmentService(
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'current': {
                'temperature_2m': 31.0,
                'relative_humidity_2m': 70,
                'weather_code': 0,
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
        isLocationServiceEnabled: () async => true,
        checkPermission: () async => LocationPermission.whileInUse,
        readCoordinates: (_) {
          coordsStarted.complete();
          return pendingCoords.future;
        },
        placemarkFromCoordinates: (_, _) async => const [
          Placemark(locality: '杭州市', subLocality: '西湖区'),
        ],
      );
      final lateRefresh = slowService.refresh();
      await coordsStarted.future;

      await AccountPreferences.signOut(prefs, credentialStore: creds);
      store.handleAccountSwitch();
      await signIn(prefs, store, creds, 'ENV-B');
      await store.saveWeatherSyncEnabled(true);

      final lateExpectation = expectLater(
        lateRefresh,
        throwsA(isA<EnvironmentException>()),
      );
      pendingCoords.complete((latitude: 30.274159, longitude: 120.155182));
      await lateExpectation;
      expect(await slowService.cached(), isNull);
    },
  );

  testWidgets(
    'LiveEnvironmentService clears stale weather and disables opt-in on OS revocation at startup and resume without prompting',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      final creds = CredentialStore(storage: _MemStorage());
      final scoped = await signIn(prefs, store, creds, 'OS-REVOKE-A');
      await store.saveWeatherSyncEnabled(true);
      await seedEnv(scoped, '海风市 · 测试区', '多云 23°');
      await store.saveCachedCoachGreeting('stale_weather_key', {
        'greeting': '旧天气问候：多云 23°',
        'mood': 'wave',
        'tag': '陪练',
        'source': 'ai',
      });

      var permission = LocationPermission.denied;
      var throwOnCheckPermission = false;
      var checkPermissionCalls = 0;
      var serviceEnabledCalls = 0;
      var readCoordsCalls = 0;
      var weatherHttpCalls = 0;
      var promptCalls = 0;

      final liveEnv = LiveEnvironmentService(
        client: MockClient((req) async {
          weatherHttpCalls++;
          return http.Response(
            jsonEncode({
              'current': {
                'temperature_2m': 24.6,
                'relative_humidity_2m': 58,
                'weather_code': 2,
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
        isLocationServiceEnabled: () async {
          serviceEnabledCalls++;
          return true;
        },
        checkPermission: () async {
          checkPermissionCalls++;
          if (throwOnCheckPermission) {
            throw StateError('transient permission check error');
          }
          return permission;
        },
        readCoordinates: (_) async {
          readCoordsCalls++;
          return (latitude: 30.274159, longitude: 120.155182);
        },
        placemarkFromCoordinates: (_, _) async => const [
          Placemark(locality: '杭州市', subLocality: '西湖区'),
        ],
      );

      final greetBodies = <Map<String, dynamic>>[];
      final api = ApiClient(
        baseUrl: origin,
        store: store,
        credentialStore: creds,
        client: MockClient((req) async {
          if (req.url.path != '/v1/coach/greeting') {
            return http.Response('{}', 404);
          }
          greetBodies.add(jsonDecode(req.body) as Map<String, dynamic>);
          return http.Response(
            jsonEncode({
              'greeting': '准备开练',
              'mood': 'wave',
              'tag': '陪练',
              'source': 'ai',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final tabs = CircularRevealTabController();
      final revBeforeStart = FitRelayStore.revision.value;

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
                  environmentService: liveEnv,
                  healthService: const _NoHealth(),
                  autoCheckUpdate: false,
                  embeddedInShell: true,
                ),
              ),
              CircularRevealTabItem(
                label: '我的',
                icon: Icons.person_outline,
                activeIcon: Icons.person,
                builder: (_) => AccountScreen(
                  onLogout: () async {},
                  store: store,
                  apiClient: api,
                  healthService: const _NoHealth(),
                  requestWeatherLocationAccess: () async {
                    promptCalls++;
                  },
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cold start with OS-revoked permission never shows/sends stale weather,
      // never prompts or locates, and clears persisted preference + cache once.
      expect(checkPermissionCalls, 1);
      expect(serviceEnabledCalls, 0);
      expect(readCoordsCalls, 0);
      expect(weatherHttpCalls, 0);
      expect(promptCalls, 0);
      expect(find.textContaining('海风市'), findsNothing);
      expect(find.textContaining('多云 23°'), findsNothing);
      expect(greetBodies, isNotEmpty);
      expect(greetBodies.last.containsKey('weather'), isFalse);
      expect(await store.loadWeatherSyncEnabled(), isFalse);
      expect(await liveEnv.cached(), isNull);
      for (final k in FitRelayStore.environmentCacheKeys) {
        expect(scoped.containsKey(k), isFalse);
      }
      expect(await store.loadCachedCoachGreeting('stale_weather_key'), isNull);
      expect(FitRelayStore.revision.value, revBeforeStart + 1);

      // AccountScreen reflects disabled state and never auto-prompts.
      tabs.switchTo(1);
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);
      final sw = find.byKey(const ValueKey('weather_sync_switch'));
      await tester.scrollUntilVisible(
        sw,
        300,
        scrollable: find.descendant(
          of: find.byType(AccountScreen),
          matching: find.byType(Scrollable),
        ),
      );
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);

      // Re-enable weather with granted permission -> loads fresh weather once.
      permission = LocationPermission.whileInUse;
      await tester.ensureVisible(sw);
      await tester.pumpAndSettle();
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(promptCalls, 1);
      expect(tester.widget<SwitchListTile>(sw).value, isTrue);
      expect(readCoordsCalls, 1);

      tabs.switchTo(0);
      await tester.pumpAndSettle();
      expect(find.textContaining('杭州市 · 西湖区'), findsOneWidget);
      expect(greetBodies.last['weather'], '多云 25°');

      // Resuming with permission still granted does not re-locate.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(readCoordsCalls, 1);
      expect(await store.loadWeatherSyncEnabled(), isTrue);
      expect(find.textContaining('杭州市 · 西湖区'), findsOneWidget);

      // Transient permission-check failure does not mutate user preference.
      throwOnCheckPermission = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(await store.loadWeatherSyncEnabled(), isTrue);
      expect(find.textContaining('杭州市 · 西湖区'), findsOneWidget);

      // Resuming after OS revokes permission (deniedForever) clears weather,
      // refreshes greeting without weather, updates AccountScreen, and never prompts.
      throwOnCheckPermission = false;
      permission = LocationPermission.deniedForever;
      final revBeforeRevoke = FitRelayStore.revision.value;
      final greetCountBeforeRevoke = greetBodies.length;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.textContaining('杭州市 · 西湖区'), findsNothing);
      expect(find.textContaining('多云 25°'), findsNothing);
      expect(await store.loadWeatherSyncEnabled(), isFalse);
      for (final k in FitRelayStore.environmentCacheKeys) {
        expect(scoped.containsKey(k), isFalse);
      }
      expect(FitRelayStore.revision.value, revBeforeRevoke + 1);
      expect(greetBodies.length, greaterThan(greetCountBeforeRevoke));
      expect(greetBodies.last.containsKey('weather'), isFalse);
      expect(readCoordsCalls, 1);
      expect(promptCalls, 1);

      // Further resumes after disable neither re-check permission nor bump revision.
      final checksAfterDisable = checkPermissionCalls;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(checkPermissionCalls, checksAfterDisable);
      expect(FitRelayStore.revision.value, revBeforeRevoke + 1);

      tabs.switchTo(1);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);
    },
  );

  testWidgets(
    'HomeScreen retries weather on foreground resume after non-revoked failure and stops once loaded or disabled',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      final creds = CredentialStore(storage: _MemStorage());
      await signIn(prefs, store, creds, 'RETRY-A');
      await store.saveWeatherSyncEnabled(true);

      var locationServiceEnabled = false;
      var weatherFail = true;
      var serviceEnabledCalls = 0;
      var readCoordsCalls = 0;
      var weatherHttpCalls = 0;
      Completer<LocationCoordinates?>? pendingCoords;

      final liveEnv = LiveEnvironmentService(
        client: MockClient((req) async {
          weatherHttpCalls++;
          if (weatherFail) {
            throw http.ClientException('offline');
          }
          return http.Response(
            jsonEncode({
              'current': {
                'temperature_2m': 24.6,
                'relative_humidity_2m': 58,
                'weather_code': 2,
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
        isLocationServiceEnabled: () async {
          serviceEnabledCalls++;
          return locationServiceEnabled;
        },
        checkPermission: () async => LocationPermission.whileInUse,
        readCoordinates: (_) {
          readCoordsCalls++;
          final gate = pendingCoords;
          if (gate != null) {
            pendingCoords = null;
            return gate.future;
          }
          return Future.value((latitude: 30.274159, longitude: 120.155182));
        },
        placemarkFromCoordinates: (_, _) async => const [
          Placemark(locality: '杭州市', subLocality: '西湖区'),
        ],
      );

      final greetBodies = <Map<String, dynamic>>[];
      final api = ApiClient(
        baseUrl: origin,
        store: store,
        credentialStore: creds,
        client: MockClient((req) async {
          if (req.url.path != '/v1/coach/greeting') {
            return http.Response('{}', 404);
          }
          greetBodies.add(jsonDecode(req.body) as Map<String, dynamic>);
          return http.Response(
            jsonEncode({
              'greeting': '准备开练',
              'mood': 'wave',
              'tag': '陪练',
              'source': 'ai',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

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
                  environmentService: liveEnv,
                  healthService: const _NoHealth(),
                  autoCheckUpdate: false,
                  embeddedInShell: true,
                ),
              ),
              CircularRevealTabItem(
                label: '我的',
                icon: Icons.person_outline,
                activeIcon: Icons.person,
                builder: (_) => AccountScreen(
                  onLogout: () async {},
                  store: store,
                  apiClient: api,
                  healthService: const _NoHealth(),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cold start failed because system location switch was off; opt-in stays
      // enabled and no weather snapshot is available.
      expect(serviceEnabledCalls, 1);
      expect(readCoordsCalls, 0);
      expect(weatherHttpCalls, 0);
      expect(find.textContaining('杭州市 · 西湖区'), findsNothing);
      expect(greetBodies.last.containsKey('weather'), isFalse);
      expect(await store.loadWeatherSyncEnabled(), isTrue);

      // Unrelated store revisions and tab switches must not retry location.
      await store.saveMemory(
        CoachMemory(
          id: 'm_retry',
          type: MemoryType.preference,
          content: '偏好哑铃',
          source: 'user',
          confidence: 1,
          status: 'confirmed',
          createdAtMs: 1,
          updatedAtMs: 1,
        ),
      );
      await tester.pumpAndSettle();
      tabs.switchTo(1);
      await tester.pumpAndSettle();
      tabs.switchTo(0);
      await tester.pumpAndSettle();
      expect(serviceEnabledCalls, 1);
      expect(readCoordsCalls, 0);

      // Foreground resume retries when location service is back, without
      // duplicating an in-flight request.
      locationServiceEnabled = true;
      final inFlightCoords = Completer<LocationCoordinates?>();
      pendingCoords = inFlightCoords;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(readCoordsCalls, 1);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(readCoordsCalls, 1);

      // Complete the in-flight attempt with a transient network error.
      inFlightCoords.complete((latitude: 30.274159, longitude: 120.155182));
      await tester.pumpAndSettle();
      expect(weatherHttpCalls, 1);
      expect(find.textContaining('杭州市 · 西湖区'), findsNothing);
      expect(await store.loadWeatherSyncEnabled(), isTrue);

      // Once network recovers, foreground resume retries and loads weather.
      weatherFail = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(readCoordsCalls, 2);
      expect(weatherHttpCalls, 2);
      expect(find.textContaining('杭州市 · 西湖区'), findsOneWidget);
      expect(greetBodies.last['weather'], '多云 25°');

      // Further foreground resumes must not re-locate once weather is loaded.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(readCoordsCalls, 2);
      expect(weatherHttpCalls, 2);

      // Account switch isolates retry state; disabling after a failure never
      // retries on subsequent resume.
      weatherFail = true;
      await AccountPreferences.signOut(prefs, credentialStore: creds);
      store.handleAccountSwitch();
      await signIn(prefs, store, creds, 'RETRY-B');
      await store.saveWeatherSyncEnabled(true);
      await tester.pumpAndSettle();
      expect(readCoordsCalls, 3);
      expect(weatherHttpCalls, 3);
      expect(find.textContaining('杭州市 · 西湖区'), findsNothing);

      await store.saveWeatherSyncEnabled(false);
      await tester.pumpAndSettle();
      weatherFail = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(readCoordsCalls, 3);
      expect(weatherHttpCalls, 3);
      expect(find.textContaining('杭州市 · 西湖区'), findsNothing);
    },
  );

  testWidgets(
    'AccountScreen weather toggle handles save and reload failures without uncaught errors',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = _FailingWeatherStore();
      final creds = CredentialStore(storage: _MemStorage());
      await signIn(prefs, store, creds, 'FAIL-WEATHER-A');

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: AccountScreen(
            onLogout: () async {},
            store: store,
            healthService: const _NoHealth(),
            requestWeatherLocationAccess: () async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);

      final sw = find.byKey(const ValueKey('weather_sync_switch'));
      await tester.scrollUntilVisible(
        sw,
        300,
        scrollable: find.descendant(
          of: find.byType(AccountScreen),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.ensureVisible(sw);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);

      // Save returns false and reload throws: keeps last trusted false state
      // and surfaces failure feedback without throwing.
      store.failSaveWeather = true;
      store.throwLoadWeather = true;
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);
      expect(find.text('设置保存失败，请重试'), findsOneWidget);
      ScaffoldMessenger.of(
        tester.element(find.byType(AccountScreen)),
      ).clearSnackBars();
      await tester.pumpAndSettle();

      // Recovery works once storage is healthy again.
      store.failSaveWeather = false;
      store.throwLoadWeather = false;
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(sw).value, isTrue);
      expect(await store.loadWeatherSyncEnabled(), isTrue);

      // Both save and reload throw while disabling: keeps last trusted true
      // state and surfaces failure feedback without throwing.
      store.throwSaveWeather = true;
      store.throwLoadWeather = true;
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.widget<SwitchListTile>(sw).value, isTrue);
      expect(find.text('设置保存失败，请重试'), findsOneWidget);
    },
  );
}

class _MemStorage implements SecureKeyValueStorage {
  final Map<String, String> _m = {};
  @override
  Future<String?> read(String k) async => _m[k];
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

class _FakeEnv implements EnvironmentService {
  _FakeEnv({required this.cachedSnap, required this.freshSnap});
  final EnvironmentSnapshot cachedSnap;
  final EnvironmentSnapshot freshSnap;
  Completer<EnvironmentSnapshot>? pendingRefresh;
  int cachedCalls = 0;
  int refreshCalls = 0;
  @override
  Future<EnvironmentSnapshot?> cached() async {
    cachedCalls++;
    return cachedSnap;
  }

  @override
  Future<EnvironmentSnapshot> refresh() {
    refreshCalls++;
    final p = pendingRefresh;
    if (p != null) {
      pendingRefresh = null;
      return p.future;
    }
    return Future.value(freshSnap);
  }
}

class _FailingWeatherStore extends FitRelayStore {
  bool failSaveWeather = false;
  bool throwSaveWeather = false;
  bool throwLoadWeather = false;

  @override
  Future<bool> loadWeatherSyncEnabled() async {
    if (throwLoadWeather) {
      throw StateError('storage read failed');
    }
    return super.loadWeatherSyncEnabled();
  }

  @override
  Future<bool> saveWeatherSyncEnabled(
    bool enabled, {
    int? expectedEpoch,
  }) async {
    if (throwSaveWeather) {
      throw StateError('storage write failed');
    }
    if (failSaveWeather) return false;
    return super.saveWeatherSyncEnabled(enabled, expectedEpoch: expectedEpoch);
  }
}

class _PendingHealth extends _NoHealth {
  const _PendingHealth();
  @override
  Future<HealthConnectStatus> getStatus() async => const HealthConnectStatus(
    availability: HealthConnectAvailability.available,
    granted: false,
    needsAccountConsent: true,
  );
}
