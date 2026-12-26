import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/home/main_tab_shell.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/credential_store.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  const channel = MethodChannel('ai.suilian.suilian_ai/workout_notification');
  const origin = 'https://workout-isolation.test';
  final coordinator = ActiveWorkoutCoordinator.instance;
  const mini = ValueKey('persistent_workout_mini_bar');
  const minimizedCard = ValueKey('home_minimized_workout_card');
  const resumeCard = ValueKey('home_resume_workout_card');

  ActiveWorkoutSession makeSession(
    int now, {
    String sessionId = 'timed-in-first',
    String title = '晚间骑行',
  }) => ActiveWorkoutSession(
    sessionId: sessionId,
    startedAtMs: now,
    updatedAtMs: now,
    plan: WorkoutPlan(
      id: 'p',
      title: title,
      goalSummary: '',
      coachMessage: '',
      estimatedMinutes: 2,
      source: 'course_pack',
      exercises: const [
        WorkoutExercise(
          itemId: 'a',
          slug: 'elliptical',
          name: '椭圆机',
          sets: 2,
          loadKg: 0,
          repsMin: 1,
          repsMax: 1,
          restSeconds: 15,
          cue: '',
          blockType: 'cardio',
        ),
      ],
    ),
    currentExerciseIndex: 0,
    perExerciseSetIndex: const {0: 2},
    perExerciseLoadKg: const {0: 0},
    perExerciseReps: const {0: 1},
    perExerciseRestSeconds: const {0: 15},
    completedSetLogs: const [],
    skippedExerciseIndices: const [],
    restEndsAtMs: now + 15000,
  );

  for (final minimized in [true, false]) {
    testWidgets(
      'account switch cancels native timers immediately without leaking persisted session (minimized: $minimized)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        await AccountPreferences.activateForLogin(
          prefs,
          origin: origin,
          apiKey: 'test-login-one',
        );
        final messenger = tester.binding.defaultBinaryMessenger;
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return null;
        });
        addTearDown(() {
          coordinator.resetForTest();
          messenger.setMockMethodCallHandler(channel, null);
        });
        final store = FitRelayStore();
        final api = ApiClient(
          baseUrl: origin,
          store: store,
          client: MockClient((_) async => http.Response('{}', 503)),
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        final state = makeSession(now);
        // Persist Account A's active session to disk before switching accounts
        // so the coordinator notification race would load A's disk state pre-fix.
        await store.saveActiveSession(state);
        expect((await store.loadActiveSession())?.sessionId, 'timed-in-first');

        if (minimized) {
          coordinator.minimizeWorkout(state);
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light,
              home: MainTabShell(
                onLogout: () async {},
                store: store,
                apiClient: api,
                updateService: UpdateService(baseUrl: origin),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(mini), findsOneWidget);
          expect(find.text('晚间骑行'), findsOneWidget);
        } else {
          coordinator.markWorkoutOpened();
        }
        expect(coordinator.hasLiveWorkout, isTrue);

        await AccountPreferences.activateForLogin(
          prefs,
          origin: origin,
          apiKey: 'test-login-two',
        );
        // No store revision or widget replacement should be needed for cleanup.
        expect(coordinator.hasLiveWorkout, isFalse);
        expect(coordinator.isWorkoutScreenOpen, isFalse);
        expect(coordinator.minimizedSession, isNull);
        expect(
          calls.where((s) => s == 'stopWorkoutNotification'),
          hasLength(1),
        );
        expect(await store.loadActiveSession(), isNull);

        if (minimized) {
          await tester.pumpAndSettle();
          expect(find.byKey(mini), findsNothing);
          expect(find.byKey(minimizedCard), findsNothing);
          expect(find.byKey(resumeCard), findsNothing);
          expect(find.text('晚间骑行'), findsNothing);

          store.handleAccountSwitch();
          await tester.pumpAndSettle();
          expect(find.byKey(resumeCard), findsNothing);
          expect(find.text('晚间骑行'), findsNothing);
        }

        // Switching back to Account A proves its saved session stayed intact.
        await AccountPreferences.activateForLogin(
          prefs,
          origin: origin,
          apiKey: 'test-login-one',
        );
        expect((await store.loadActiveSession())?.sessionId, 'timed-in-first');
        if (minimized) {
          store.handleAccountSwitch();
          await tester.pumpAndSettle();
          expect(find.byKey(resumeCard), findsOneWidget);
          expect(find.text('晚间骑行'), findsOneWidget);
          await tester.pumpWidget(const SizedBox());
        }
      },
    );
  }

  test(
    'AccountPreferences.resolve fails closed and blocks stale writes during login, sign-out, and restore',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      addTearDown(coordinator.resetForTest);
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      final api = ApiClient(
        baseUrl: origin,
        store: store,
        client: MockClient((_) async => http.Response('{}', 503)),
      );
      final idA = AccountIdentity.deriveId(
        origin: origin,
        apiKey: 'test-login-one',
      );
      final idB = AccountIdentity.deriveId(
        origin: origin,
        apiKey: 'test-login-two',
      );

      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'test-login-one',
      );
      final now = DateTime.now().millisecondsSinceEpoch;
      await store.saveActiveSession(makeSession(now));

      // 1. Login switch A -> B: mid-transition resolve and pre-switch resolve
      // must fail closed without reading A or replaying writes to B.
      final handleA = await AccountPreferences.resolve(prefs);
      expect(handleA.isScoped, isTrue);
      expect(handleA.getString('active_workout_session_v1'), isNotNull);

      var sawTransitionOnLogin = false;
      Future<AccountPreferences>? midLoginDirect;
      Future<AccountPreferences>? midLoginAsync;
      Future<bool>? staleWriteDuringLogin;
      void onLoginEpoch() {
        sawTransitionOnLogin = AccountPreferences.isTransitioning;
        midLoginDirect = AccountPreferences.resolve(prefs);
        midLoginAsync = AccountPreferences.resolve();
        staleWriteDuringLogin = handleA.setString(
          'active_workout_session_v1',
          'stale-from-a',
        );
      }

      AccountPreferences.epochChanges.addListener(onLoginEpoch);
      addTearDown(
        () => AccountPreferences.epochChanges.removeListener(onLoginEpoch),
      );
      final preSwitchResolve = AccountPreferences.resolve();
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'test-login-two',
      );
      AccountPreferences.epochChanges.removeListener(onLoginEpoch);

      expect(sawTransitionOnLogin, isTrue);
      expect(AccountPreferences.isTransitioning, isFalse);
      final resolvedMidDirect = await midLoginDirect!;
      final resolvedMidAsync = await midLoginAsync!;
      final resolvedPreSwitch = await preSwitchResolve;
      for (final handle in [
        resolvedMidDirect,
        resolvedMidAsync,
        resolvedPreSwitch,
      ]) {
        expect(handle.mode, AccountStorageMode.signedOut);
        expect(handle.isScoped, isFalse);
        expect(handle.canWrite, isFalse);
        expect(handle.getString('active_workout_session_v1'), isNull);
        expect(
          await handle.setString('active_workout_session_v1', 'replayed'),
          isFalse,
        );
      }
      expect(await staleWriteDuringLogin!, isFalse);

      final handleB = await AccountPreferences.resolve(prefs);
      expect(handleB.isScoped, isTrue);
      expect(handleB.accountId, idB);
      expect(handleB.getString('active_workout_session_v1'), isNull);
      expect(await store.loadActiveSession(), isNull);
      expect(
        prefs.getString(
          AccountIdentity.scopedKey(idA, 'active_workout_session_v1'),
        ),
        contains('timed-in-first'),
      );

      // 2. Sign-out: resolve during sign-out must fail closed and keep A intact.
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'test-login-one',
      );
      final handleABeforeSignOut = await AccountPreferences.resolve(prefs);
      var sawTransitionOnSignOut = false;
      Future<AccountPreferences>? midSignOutDirect;
      Future<AccountPreferences>? midSignOutAsync;
      Future<bool>? staleWriteDuringSignOut;
      void onSignOutEpoch() {
        sawTransitionOnSignOut = AccountPreferences.isTransitioning;
        midSignOutDirect = AccountPreferences.resolve(prefs);
        midSignOutAsync = AccountPreferences.resolve();
        staleWriteDuringSignOut = handleABeforeSignOut.setString(
          'active_workout_session_v1',
          'stale-signout',
        );
      }

      AccountPreferences.epochChanges.addListener(onSignOutEpoch);
      addTearDown(
        () => AccountPreferences.epochChanges.removeListener(onSignOutEpoch),
      );
      await AccountPreferences.signOut(prefs, clearCredentials: false);
      AccountPreferences.epochChanges.removeListener(onSignOutEpoch);

      expect(sawTransitionOnSignOut, isTrue);
      expect(AccountPreferences.isTransitioning, isFalse);
      for (final handle in [await midSignOutDirect!, await midSignOutAsync!]) {
        expect(handle.mode, AccountStorageMode.signedOut);
        expect(handle.getString('active_workout_session_v1'), isNull);
        expect(
          await handle.setString('active_workout_session_v1', 'replayed'),
          isFalse,
        );
      }
      expect(await staleWriteDuringSignOut!, isFalse);
      expect((await AccountPreferences.resolve(prefs)).isSignedOut, isTrue);

      // 3. Restore: failing-closed restore must protect resolve before prefs
      // drop active_account_id_v1, while preserving A's scoped data.
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'test-login-one',
      );
      var sawTransitionOnRestore = false;
      Future<AccountPreferences>? midRestoreDirect;
      Future<AccountPreferences>? midRestoreAsync;
      void onRestoreEpoch() {
        sawTransitionOnRestore = AccountPreferences.isTransitioning;
        midRestoreDirect = AccountPreferences.resolve(prefs);
        midRestoreAsync = AccountPreferences.resolve();
      }

      AccountPreferences.epochChanges.addListener(onRestoreEpoch);
      addTearDown(
        () => AccountPreferences.epochChanges.removeListener(onRestoreEpoch),
      );
      final restored = await AccountPreferences.restoreSession(
        prefs,
        expectedOrigin: origin,
        credentialStore: api.credentialStore,
      );
      AccountPreferences.epochChanges.removeListener(onRestoreEpoch);

      expect(restored.isSignedOut, isTrue);
      expect(sawTransitionOnRestore, isTrue);
      expect(AccountPreferences.isTransitioning, isFalse);
      for (final handle in [await midRestoreDirect!, await midRestoreAsync!]) {
        expect(handle.mode, AccountStorageMode.signedOut);
        expect(handle.getString('active_workout_session_v1'), isNull);
        expect(
          await handle.setString('active_workout_session_v1', 'replayed'),
          isFalse,
        );
      }

      // Account A remains recoverable after login, sign-out, and restore.
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'test-login-one',
      );
      expect((await store.loadActiveSession())?.sessionId, 'timed-in-first');
    },
  );

  test(
    'obsolete restoreSession blocked in readToken does not block login B and cannot overwrite B when released',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      addTearDown(coordinator.resetForTest);
      final prefs = await SharedPreferences.getInstance();
      final idA = AccountIdentity.deriveId(
        origin: origin,
        apiKey: 'stale-restore-a',
      );
      final idB = AccountIdentity.deriveId(
        origin: origin,
        apiKey: 'stale-restore-b',
      );

      final secureStorage = _BlockingSecureStorage();
      final blockingStore = CredentialStore(storage: secureStorage);

      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'stale-restore-a',
      );
      final handleA = await AccountPreferences.resolve(prefs);
      expect(await handleA.setString('profile_note', 'from-a'), isTrue);
      await blockingStore.saveToken(prefs, token: 'token-a', origin: origin);

      final readStarted = Completer<void>();
      final releaseRead = Completer<void>();
      addTearDown(() {
        if (!releaseRead.isCompleted) releaseRead.complete();
      });
      secureStorage.readStarted = readStarted;
      secureStorage.readGate = releaseRead;

      final staleRestoreFuture = AccountPreferences.restoreSession(
        prefs,
        expectedOrigin: origin,
        credentialStore: blockingStore,
      );
      await readStarted.future;

      // While restoreSession is still the active epoch transition, resolve
      // must fail closed.
      expect(AccountPreferences.isTransitioning, isTrue);
      expect((await AccountPreferences.resolve(prefs)).isSignedOut, isTrue);

      // Login B supersedes the suspended restore immediately; B must resolve
      // and accept writes without waiting for the obsolete readToken to finish.
      final loginB = await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'stale-restore-b',
      );
      expect(loginB.isScoped, isTrue);
      expect(loginB.accountId, idB);
      expect(AccountPreferences.isTransitioning, isFalse);

      final resolvedB = await AccountPreferences.resolve(prefs);
      expect(resolvedB.isScoped, isTrue);
      expect(resolvedB.accountId, idB);
      expect(resolvedB.isStillActive(), isTrue);
      expect(await resolvedB.setString('profile_note', 'written-by-b'), isTrue);
      expect(resolvedB.getString('profile_note'), 'written-by-b');
      expect(
        prefs.getString(AccountIdentity.scopedKey(idB, 'profile_note')),
        'written-by-b',
      );

      final resolvedBAsync = await AccountPreferences.resolve();
      expect(resolvedBAsync.isScoped, isTrue);
      expect(resolvedBAsync.accountId, idB);
      expect(resolvedBAsync.getString('profile_note'), 'written-by-b');

      // Release the stale restore and verify it fails closed without touching B.
      releaseRead.complete();
      final staleRestored = await staleRestoreFuture;
      expect(staleRestored.mode, AccountStorageMode.signedOut);
      expect(staleRestored.isScoped, isFalse);
      expect(staleRestored.isStillActive(), isFalse);
      expect(
        await staleRestored.setString('profile_note', 'stale-overwrite'),
        isFalse,
      );

      expect(AccountPreferences.isTransitioning, isFalse);
      expect(prefs.getString(AccountIdentity.activeAccountIdPrefKey), idB);
      expect(prefs.getString(AccountIdentity.sessionStatePrefKey), 'active');
      expect(resolvedB.isStillActive(), isTrue);
      expect(resolvedB.getString('profile_note'), 'written-by-b');
      final resolvedBAfter = await AccountPreferences.resolve(prefs);
      expect(resolvedBAfter.isScoped, isTrue);
      expect(resolvedBAfter.accountId, idB);
      expect(resolvedBAfter.getString('profile_note'), 'written-by-b');
      expect(
        prefs.getString(AccountIdentity.scopedKey(idA, 'profile_note')),
        'from-a',
      );
    },
  );

  test(
    'same-epoch restore exiting early cannot release an active login transition',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      addTearDown(coordinator.resetForTest);
      final prefs = await SharedPreferences.getInstance();
      final idB = AccountIdentity.deriveId(
        origin: origin,
        apiKey: 'same-epoch-b',
      );

      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'same-epoch-a',
      );
      await prefs.setString(CredentialStore.prefKeyOrigin, origin);

      var loginDone = false;
      var loginDoneAtRestoreExit = true;
      bool? transitioningAfterSameEpochRestore;
      Future<AccountPreferences>? midLoginResolve;
      Future<void>? sameEpochRestoreDone;
      var listenerTriggered = false;

      void onLoginEpoch() {
        if (listenerTriggered) return;
        listenerTriggered = true;
        sameEpochRestoreDone =
            AccountPreferences.restoreSession(
              prefs,
              expectedOrigin: origin,
              credentialStore: _ThrowingCredentialStore(),
            ).then<void>(
              (_) {},
              onError: (Object _) {
                loginDoneAtRestoreExit = loginDone;
                transitioningAfterSameEpochRestore =
                    AccountPreferences.isTransitioning;
                midLoginResolve = AccountPreferences.resolve(prefs);
              },
            );
      }

      AccountPreferences.epochChanges.addListener(onLoginEpoch);
      addTearDown(
        () => AccountPreferences.epochChanges.removeListener(onLoginEpoch),
      );

      final loginB = await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'same-epoch-b',
      );
      loginDone = true;
      AccountPreferences.epochChanges.removeListener(onLoginEpoch);

      await sameEpochRestoreDone!;

      expect(loginDoneAtRestoreExit, isFalse);
      expect(transitioningAfterSameEpochRestore, isTrue);
      expect((await midLoginResolve!).mode, AccountStorageMode.signedOut);
      expect(AccountPreferences.isTransitioning, isFalse);
      expect(loginB.isScoped, isTrue);
      expect(loginB.accountId, idB);
      final resolvedB = await AccountPreferences.resolve(prefs);
      expect(resolvedB.isScoped, isTrue);
      expect(resolvedB.accountId, idB);
    },
  );

  testWidgets(
    'coordinator epoch reset clears stale weather without mid-transition reads and reloads on store revision',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      addTearDown(coordinator.resetForTest);

      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'env-account-a',
      );
      final prefsA = await AccountPreferences.resolve(prefs);
      await prefsA.setBool(FitRelayStore.weatherSyncEnabledKey, true);

      final store = FitRelayStore();
      final api = ApiClient(
        baseUrl: origin,
        store: store,
        client: MockClient((_) async => http.Response('{}', 503)),
      );
      final env = _CountingEnvironment();
      final now = DateTime.now().millisecondsSinceEpoch;
      final sessionA = makeSession(now, sessionId: 'env-a-session');
      await store.saveActiveSession(sessionA);
      coordinator.minimizeWorkout(sessionA);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 7, 24),
            environmentService: env,
            store: store,
            apiClient: api,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(env.refreshCalls, 1);
      expect(find.textContaining('晴 26°'), findsOneWidget);
      expect(find.text('晚间骑行'), findsOneWidget);

      // Switch to Account B (weather disabled): coordinator reset must clear
      // A's weather/workout without triggering a mid-transition environment read.
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'env-account-b',
      );
      await tester.pumpAndSettle();

      expect(env.refreshCalls, 1);
      expect(find.textContaining('晴 26°'), findsNothing);
      expect(find.text('晚间骑行'), findsNothing);
      expect(find.byKey(resumeCard), findsNothing);

      store.handleAccountSwitch();
      await tester.pumpAndSettle();
      expect(env.refreshCalls, 1);
      expect(find.textContaining('晴 26°'), findsNothing);
      expect(find.text('晚间骑行'), findsNothing);

      // Start a minimized workout on B, then switch back to A and verify the
      // post-switch store revision reloads A's weather and persisted session.
      coordinator.minimizeWorkout(
        makeSession(now, sessionId: 'env-b-session', title: '账号B热身'),
      );
      await tester.pumpAndSettle();
      expect(find.text('账号B热身'), findsOneWidget);

      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'env-account-a',
      );
      await tester.pumpAndSettle();
      expect(env.refreshCalls, 1);
      expect(find.text('账号B热身'), findsNothing);

      store.handleAccountSwitch();
      await tester.pumpAndSettle();
      expect(env.refreshCalls, 2);
      expect(find.textContaining('晴 26°'), findsOneWidget);
      expect(find.byKey(resumeCard), findsOneWidget);
      expect(find.text('晚间骑行'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    },
  );
}

class _CountingEnvironment implements EnvironmentService {
  int refreshCalls = 0;

  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async {
    refreshCalls++;
    return EnvironmentSnapshot(
      locationLabel: '上海市',
      weatherLabel: '晴 26°',
      humidity: 55,
      updatedAt: DateTime(2026, 7, 24, 12),
    );
  }
}

class _BlockingSecureStorage implements SecureKeyValueStorage {
  final Map<String, String> _values = <String, String>{};
  Completer<void>? readStarted;
  Completer<void>? readGate;

  @override
  Future<String?> read(String key) async {
    final gate = readGate;
    if (gate != null) {
      readGate = null;
      final started = readStarted;
      readStarted = null;
      if (started != null && !started.isCompleted) {
        started.complete();
      }
      await gate.future;
    }
    return _values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

class _ThrowingCredentialStore extends CredentialStore {
  @override
  Future<CredentialReadResult> readToken(
    SharedPreferences prefs, {
    String? expectedOrigin,
  }) {
    throw StateError('simulated restore read failure');
  }
}
