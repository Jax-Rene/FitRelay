import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/app.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/credential_store.dart';
import 'package:suilian_ai/services/local_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const testOrigin = 'https://api.test';

  test(
    'replacement credentials stay private until verified, including across restart',
    () async {
      SharedPreferences.setMockInitialValues({'local_session_active': true});
      final prefs = await SharedPreferences.getInstance();
      final storage = _FakeSecureStorage();
      final store = CredentialStore(storage: storage);
      final original = await store.saveToken(
        prefs,
        token: 'a',
        origin: testOrigin,
      );
      var commits = 0;
      Future<void> suspend() async {
        commits++;
        expect(prefs.getString(CredentialStore.prefKeyTokenRef), original);
        expect(
          (await CredentialStore(storage: storage).readToken(prefs)).token,
          'a',
        );
        await prefs.setBool('local_session_active', false);
      }

      for (final fail in ['corrupt', 'read']) {
        storage.corruptReadBack = fail == 'corrupt';
        storage.failRead = fail == 'read';
        await expectLater(
          store.saveToken(
            prefs,
            token: 'b',
            origin: testOrigin,
            beforeCommit: suspend,
          ),
          throwsA(isA<CredentialStorageException>()),
        );
        storage.corruptReadBack = storage.failRead = false;
        expect(commits, 0);
        expect(prefs.getBool('local_session_active'), isTrue);
        expect(storage.values.length, 1);
        expect(
          (await CredentialStore(storage: storage).readToken(prefs)).token,
          'a',
        );
      }
      final replacement = await store.saveToken(
        prefs,
        token: 'b',
        origin: testOrigin,
        beforeCommit: suspend,
      );
      expect(commits, 1);
      expect(replacement, isNot(original));
      expect(prefs.getBool('local_session_active'), isFalse);
      expect(storage.values.length, 1);
      expect(
        (await CredentialStore(storage: storage).readToken(prefs)).token,
        'b',
      );
      await store.saveToken(prefs, token: 'c', origin: testOrigin);
      expect(storage.values.length, 1);
      expect(
        (await CredentialStore(storage: storage).readToken(prefs)).token,
        'c',
      );
      await store.clearToken(prefs);
      expect(storage.values, isEmpty);
    },
  );

  test(
    'migrates legacy plaintext access_token on read after read-back verification and survives restart',
    () async {
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'access_token': 'legacy_secret_token_123456',
        'access_token_origin': testOrigin,
        'saved_api_key': 'LEGACY-INVITE-KEY',
        'onboarding_completed': true,
        'profile_note': 'LegacyUser',
      });

      final prefs = await SharedPreferences.getInstance();
      final restored = await AccountPreferences.restoreSession(
        prefs,
        defaultOrigin: testOrigin,
      );
      expect(restored.isScoped, isTrue);
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString('saved_api_key'), isNull);
      final tokenRef = prefs.getString(CredentialStore.prefKeyTokenRef);
      expect(tokenRef, isNotNull);
      expect(tokenRef, isNotEmpty);
      expect(tokenRef, isNot(contains('legacy_secret_token_123456')));
      expect(tokenRef, isNot(contains('LEGACY-INVITE-KEY')));

      // Fresh ApiClient instance (simulated restart) authenticates from secure storage.
      String? seenAuthHeader;
      final api = ApiClient(
        baseUrl: testOrigin,
        client: MockClient((request) async {
          seenAuthHeader = request.headers['Authorization'];
          return http.Response(
            jsonEncode({'course_packs': []}),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      await api.fetchCoursePacks();
      expect(seenAuthHeader, 'Bearer legacy_secret_token_123456');

      // Second restart restores the exact same account cleanly without plaintext token.
      final secondRestore = await AccountPreferences.restoreSession(
        prefs,
        defaultOrigin: testOrigin,
      );
      expect(secondRestore.isScoped, isTrue);
      expect(secondRestore.accountId, restored.accountId);
      expect(
        (await FitRelayStore().loadProfile()).spokenIntroduction,
        'LegacyUser',
      );
    },
  );

  test(
    'keeps legacy plaintext token untouched when migration write or read-back fails',
    () async {
      for (final mode in [
        'write_throws',
        'read_throws',
        'read_back_mismatch',
      ]) {
        SharedPreferences.setMockInitialValues({
          'local_session_active': true,
          'access_token': 'legacy_unmigrated_token',
          'access_token_origin': testOrigin,
        });
        final prefs = await SharedPreferences.getInstance();
        final fakeStorage = _FakeSecureStorage(
          failWrite: mode == 'write_throws',
          failRead: mode == 'read_throws',
          corruptReadBack: mode == 'read_back_mismatch',
        );
        final credStore = CredentialStore(storage: fakeStorage);

        final result = await credStore.readToken(
          prefs,
          expectedOrigin: testOrigin,
        );
        expect(result.status, CredentialReadStatus.storageError, reason: mode);
        expect(result.hasToken, isFalse, reason: mode);
        // Plaintext token must NOT be removed before verified secure write.
        expect(
          prefs.getString('access_token'),
          'legacy_unmigrated_token',
          reason: mode,
        );
        expect(
          prefs.getString(CredentialStore.prefKeyTokenRef),
          isNull,
          reason: mode,
        );
      }
    },
  );

  test(
    'temporary vault failure during legacy startup can retry without losing user data',
    () async {
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'access_token': 'previous_token',
        'access_token_origin': testOrigin,
        'saved_api_key': 'PREVIOUS-USER',
        'profile_note': 'Personal note',
      });
      final prefs = await SharedPreferences.getInstance();
      final fake = _FakeSecureStorage(failWrite: true);
      final store = CredentialStore(storage: fake);
      final first = await AccountPreferences.restoreSession(
        prefs,
        credentialStore: store,
      );
      expect(first.isSignedOut, isTrue);
      expect(prefs.getString('profile_note'), 'Personal note');
      fake.failWrite = false;
      final retry = await AccountPreferences.restoreSession(
        prefs,
        credentialStore: store,
      );
      expect(retry.isScoped, isTrue);
      expect(retry.getString('profile_note'), 'Personal note');
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString('saved_api_key'), isNull);
    },
  );

  test(
    'leftover plaintext must not overwrite a verified secure credential',
    () async {
      SharedPreferences.setMockInitialValues({'local_session_active': true});
      final prefs = await SharedPreferences.getInstance();
      final store = CredentialStore(storage: _FakeSecureStorage());
      await store.saveToken(prefs, token: 'new_token', origin: testOrigin);
      await prefs.setString('access_token', 'obsolete_token');
      final read = await store.readToken(prefs, expectedOrigin: testOrigin);
      expect(read.token, 'new_token');
      expect(prefs.getString('access_token'), isNull);
    },
  );

  test(
    'new login fails without plaintext fallback when secure storage write or read-back fails',
    () async {
      for (final corruptOnly in [false, true]) {
        SharedPreferences.setMockInitialValues({});
        final fakeStorage = _FakeSecureStorage(
          failWrite: !corruptOnly,
          corruptReadBack: corruptOnly,
        );
        final credStore = CredentialStore(storage: fakeStorage);
        final api = ApiClient(
          baseUrl: testOrigin,
          credentialStore: credStore,
          client: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'installation_id': 'ins_fail',
                'access_token': 'fresh_token_must_not_leak',
              }),
              201,
              headers: {'content-type': 'application/json; charset=utf-8'},
            ),
          ),
        );

        await expectLater(
          api.loginWithApiKey('INVITE-SECRET-123'),
          throwsA(
            isA<ApiException>()
                .having((e) => e.statusCode, 'statusCode', 500)
                .having((e) => e.message, 'message', contains('安全存储')),
          ),
        );

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('access_token'), isNull);
        expect(prefs.getString('saved_api_key'), isNull);
        expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNull);
        expect(prefs.getBool('local_session_active'), isNot(isTrue));
      }
    },
  );

  test(
    'rejects stale secure tokens across SharedPreferences resets, ref mismatch, and origin mismatch',
    () async {
      // Login writes token into FlutterSecureStorage.
      SharedPreferences.setMockInitialValues({});
      final api = ApiClient(
        baseUrl: testOrigin,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'installation_id': 'ins_1',
              'access_token': 'secure_tok_v1',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );
      await api.loginWithApiKey('KEY-ONE');
      expect(await api.authToken(), 'secure_tok_v1');

      // 1. Reset SharedPreferences while FlutterSecureStorage retains old entry.
      SharedPreferences.setMockInitialValues({});
      await expectLater(
        api.authToken(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
      final resetPrefs = await SharedPreferences.getInstance();
      final restoredAfterReset = await AccountPreferences.restoreSession(
        resetPrefs,
        defaultOrigin: testOrigin,
      );
      expect(restoredAfterReset.isSignedOut, isTrue);

      // 2. Re-login, then tamper access_token_ref to a stale ref.
      await api.loginWithApiKey('KEY-ONE');
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(CredentialStore.prefKeyTokenRef, 'tokref_stale');
      await expectLater(
        api.authToken(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );

      // 3. Re-login, then query from a client targeting a different origin.
      await api.loginWithApiKey('KEY-ONE');
      final otherOriginApi = ApiClient(baseUrl: 'https://other.api.test');
      await expectLater(
        otherOriginApi.authToken(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
    },
  );

  test(
    'logout clears credentials safely even when secure storage delete throws',
    () async {
      SharedPreferences.setMockInitialValues({});
      final fakeStorage = _FakeSecureStorage();
      final credStore = CredentialStore(storage: fakeStorage);
      final api = ApiClient(
        baseUrl: testOrigin,
        credentialStore: credStore,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'installation_id': 'ins_logout',
              'access_token': 'tok_before_logout',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );

      await api.loginWithApiKey('LOGOUT-KEY');
      expect(await api.authToken(), 'tok_before_logout');
      expect(
        fakeStorage.values[CredentialStore.secureKeyAccessToken],
        isNotNull,
      );

      // Simulate OS Keystore error during delete on logout.
      fakeStorage.failDelete = true;
      await api.clearLocalCredentials();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNull);
      expect(prefs.getString(CredentialStore.prefKeyOrigin), isNull);
      expect(prefs.getBool('local_session_active'), isFalse);

      // Stale value still inside secure storage cannot be read back after logout.
      fakeStorage.failDelete = false;
      expect(
        fakeStorage.values[CredentialStore.secureKeyAccessToken],
        isNotNull,
      );
      await expectLater(
        api.authToken(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
      final restored = await AccountPreferences.restoreSession(
        prefs,
        defaultOrigin: testOrigin,
        credentialStore: credStore,
      );
      expect(restored.isSignedOut, isTrue);
    },
  );

  test(
    'serializes concurrent legacy migration reads without torn ref state',
    () async {
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'access_token': 'concurrent_legacy_tok',
        'access_token_origin': testOrigin,
      });
      final fakeStorage = _FakeSecureStorage(
        writeDelay: const Duration(milliseconds: 20),
      );
      final credStore = CredentialStore(storage: fakeStorage);
      final api = ApiClient(baseUrl: testOrigin, credentialStore: credStore);

      final tokens = await Future.wait([
        api.authToken(),
        api.authToken(),
        api.authToken(),
      ]);
      expect(tokens, [
        'concurrent_legacy_tok',
        'concurrent_legacy_tok',
        'concurrent_legacy_tok',
      ]);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNotEmpty);
      expect(await api.authToken(), 'concurrent_legacy_tok');
    },
  );

  test(
    'clearLocalCredentials during secure write aborts racing login cleanly',
    () async {
      SharedPreferences.setMockInitialValues({});
      final writeStarted = Completer<void>();
      final writeGate = Completer<void>();
      final fakeStorage = _FakeSecureStorage(
        onWriteStarted: writeStarted,
        writeGate: writeGate,
      );
      final credStore = CredentialStore(storage: fakeStorage);
      final api = ApiClient(
        baseUrl: testOrigin,
        credentialStore: credStore,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'installation_id': 'ins_race_write',
              'access_token': 'tok_should_abort',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );

      final loginFuture = api.loginWithApiKey('RACE-WRITE-KEY');
      await writeStarted.future;

      final logoutFuture = api.clearLocalCredentials();
      writeGate.complete();

      await expectLater(
        loginFuture,
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 409),
        ),
      );
      await logoutFuture;

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNull);
      expect(prefs.getBool('local_session_active'), isFalse);
      expect(fakeStorage.values[CredentialStore.secureKeyAccessToken], isNull);
    },
  );

  testWidgets(
    'SuilianApp startup handles secure storage failure safely without crashing or losing user data',
    (tester) async {
      final accountId = AccountIdentity.deriveId(
        origin: testOrigin,
        apiKey: 'KEY-SAFE-A',
      );
      final fakeStorage = _FakeSecureStorage();
      final credStore = CredentialStore(storage: fakeStorage);

      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        AccountIdentity.activeAccountIdPrefKey: accountId,
        AccountIdentity.sessionStatePrefKey: 'active',
        AccountIdentity.scopedKey(accountId, 'onboarding_completed'): true,
        AccountIdentity.scopedKey(accountId, 'profile_note'): 'ProtectedUserA',
      });
      final prefs = await SharedPreferences.getInstance();
      await credStore.saveToken(
        prefs,
        token: 'tok_protected_a',
        origin: testOrigin,
      );

      final mockHttp = MockClient((_) async => http.Response('{}', 404));

      // 1. Plugin fails on startup -> UI opens LoginScreen cleanly, no crash, no data loss.
      fakeStorage.failRead = true;
      final failingApi = ApiClient(
        client: mockHttp,
        baseUrl: testOrigin,
        credentialStore: credStore,
      );
      await tester.pumpWidget(
        SuilianApp(
          key: const ValueKey('boot_storage_error'),
          apiClient: failingApi,
          autoCheckUpdate: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('api_key_input')), findsOneWidget);
      expect(
        prefs.getString(AccountIdentity.scopedKey(accountId, 'profile_note')),
        'ProtectedUserA',
      );
      await expectLater(
        failingApi.authToken(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );

      // 2. Plugin recovers on next restart -> same user restores transparently with data intact.
      fakeStorage.failRead = false;
      final recoveredApi = ApiClient(
        client: mockHttp,
        baseUrl: testOrigin,
        credentialStore: credStore,
      );
      await tester.pumpWidget(
        SuilianApp(
          key: const ValueKey('boot_storage_recovered'),
          apiClient: recoveredApi,
          autoCheckUpdate: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('api_key_input')), findsNothing);
      expect(find.text('欢迎来到 Fitrelay'), findsNothing);
      expect(await recoveredApi.authToken(), 'tok_protected_a');
      expect(
        (await FitRelayStore().loadProfile()).spokenIntroduction,
        'ProtectedUserA',
      );
    },
  );

  test(
    'in-process original account re-login after transient failure preserves provably owned legacy history',
    () async {
      final legacyRecord = WorkoutRecord(
        id: 'legacy_transient_a',
        completedAt: DateTime(2026, 7, 24, 18),
        durationSeconds: 1800,
        completedSets: 6,
        completedSetsByExercise: const {'leg_press': 6},
        selfNote: '原账号训练记录',
      );
      for (final mode in ['write_throws', 'read_throws']) {
        SharedPreferences.setMockInitialValues({
          'local_session_active': true,
          'access_token': 'legacy_tok_a',
          'access_token_origin': testOrigin,
          'saved_api_key': 'LEGACY-ORIG-A',
          'onboarding_completed': true,
          'profile_note': 'OriginalOwnerA',
          'workout_records_v1': [jsonEncode(legacyRecord.toJson())],
        });
        final prefs = await SharedPreferences.getInstance();
        final fakeStorage = _FakeSecureStorage(
          failWrite: mode == 'write_throws',
          failRead: mode == 'read_throws',
        );
        final credStore = CredentialStore(storage: fakeStorage);

        final first = await AccountPreferences.restoreSession(
          prefs,
          expectedOrigin: testOrigin,
          credentialStore: credStore,
        );
        expect(first.isSignedOut, isTrue, reason: mode);
        expect(prefs.getString('profile_note'), 'OriginalOwnerA', reason: mode);

        // Secure storage recovers in the same process and original user logs in.
        fakeStorage.failWrite = false;
        fakeStorage.failRead = false;
        final api = ApiClient(
          baseUrl: testOrigin,
          credentialStore: credStore,
          client: MockClient(
            (_) async => http.Response(
              jsonEncode({
                'installation_id': 'ins_orig_a',
                'access_token': 'fresh_tok_a',
              }),
              201,
              headers: {'content-type': 'application/json; charset=utf-8'},
            ),
          ),
        );
        await api.loginWithApiKey('LEGACY-ORIG-A');

        final resolved = await AccountPreferences.resolve(prefs);
        final store = FitRelayStore();
        expect(resolved.isScoped, isTrue, reason: mode);
        expect(resolved.getBool('onboarding_completed'), isTrue, reason: mode);
        expect(
          (await store.loadProfile()).spokenIntroduction,
          'OriginalOwnerA',
          reason: mode,
        );
        expect(
          (await store.loadRecords()).single.id,
          'legacy_transient_a',
          reason: mode,
        );
        expect(prefs.getString('saved_api_key'), isNull, reason: mode);
        expect(prefs.getString('access_token'), isNull, reason: mode);
        expect(
          prefs.getBool(AccountIdentity.legacyUnownedArchivedPrefKey),
          isNull,
          reason: mode,
        );
        expect(
          prefs.containsKey(AccountIdentity.legacyUnownedKey('profile_note')),
          isFalse,
          reason: mode,
        );
      }
    },
  );

  test(
    'in-process different account login after transient failure isolates A and lets A recover later',
    () async {
      final legacyRecord = WorkoutRecord(
        id: 'legacy_owned_a',
        completedAt: DateTime(2026, 7, 24, 19),
        durationSeconds: 1500,
        completedSets: 4,
        completedSetsByExercise: const {'leg_press': 4},
        selfNote: 'A的历史记录',
      );
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'access_token': 'legacy_tok_a',
        'access_token_origin': testOrigin,
        'saved_api_key': 'LEGACY-USER-A',
        'onboarding_completed': true,
        'profile_note': 'OwnerProfileA',
        'workout_records_v1': [jsonEncode(legacyRecord.toJson())],
      });
      final prefs = await SharedPreferences.getInstance();
      final fakeStorage = _FakeSecureStorage(failWrite: true);
      final credStore = CredentialStore(storage: fakeStorage);

      final first = await AccountPreferences.restoreSession(
        prefs,
        expectedOrigin: testOrigin,
        credentialStore: credStore,
      );
      expect(first.isSignedOut, isTrue);

      fakeStorage.failWrite = false;
      final api = ApiClient(
        baseUrl: testOrigin,
        credentialStore: credStore,
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final code = body['invite_code'] as String;
          return http.Response(
            jsonEncode({
              'installation_id': 'ins_$code',
              'access_token': 'tok_$code',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      // Different user B logs in during the same process: must NOT see A's data.
      await api.loginWithApiKey('DIFFERENT-USER-B');
      final store = FitRelayStore();
      final scopedB = await AccountPreferences.resolve(prefs);
      expect(scopedB.isScoped, isTrue);
      expect(scopedB.getBool('onboarding_completed') ?? false, isFalse);
      expect((await store.loadProfile()).spokenIntroduction, isNull);
      expect(await store.loadRecords(), isEmpty);
      expect(prefs.getString('saved_api_key'), isNull);
      expect(prefs.getString('access_token'), isNull);

      // When B logs out and original user A logs in, A recovers all legacy data.
      await api.clearLocalCredentials();
      await api.loginWithApiKey('LEGACY-USER-A');
      final scopedA = await AccountPreferences.resolve(prefs);
      expect(scopedA.isScoped, isTrue);
      expect(scopedA.accountId, isNot(equals(scopedB.accountId)));
      expect(scopedA.getBool('onboarding_completed'), isTrue);
      expect((await store.loadProfile()).spokenIntroduction, 'OwnerProfileA');
      expect((await store.loadRecords()).single.id, 'legacy_owned_a');
    },
  );

  test(
    'unknown-ownership legacy data after transient failure remains quarantined on login',
    () async {
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'access_token': 'legacy_tok_no_key',
        'access_token_origin': testOrigin,
        'onboarding_completed': true,
        'profile_note': 'UnknownLegacyOwner',
      });
      final prefs = await SharedPreferences.getInstance();
      final fakeStorage = _FakeSecureStorage(failWrite: true);
      final credStore = CredentialStore(storage: fakeStorage);

      final first = await AccountPreferences.restoreSession(
        prefs,
        expectedOrigin: testOrigin,
        credentialStore: credStore,
      );
      expect(first.isSignedOut, isTrue);

      fakeStorage.failWrite = false;
      final api = ApiClient(
        baseUrl: testOrigin,
        credentialStore: credStore,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'installation_id': 'ins_any',
              'access_token': 'fresh_tok_any',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );
      await api.loginWithApiKey('ANY-USER-KEY');

      final store = FitRelayStore();
      expect((await store.loadProfile()).spokenIntroduction, isNull);
      expect(
        prefs.getBool(AccountIdentity.legacyUnownedArchivedPrefKey),
        isTrue,
      );
      expect(
        prefs.getString(AccountIdentity.legacyUnownedKey('profile_note')),
        'UnknownLegacyOwner',
      );
    },
  );

  test(
    'restoreSession enforces normalized expectedOrigin and fails closed on mismatch or missing origin',
    () async {
      // 1. Mismatched origin must not activate, show, or leak legacy data.
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'access_token': 'tok_other_origin',
        'access_token_origin': 'https://other.api.test',
        'saved_api_key': 'KEY-SHARED',
        'onboarding_completed': true,
        'profile_note': 'OtherOriginUser',
      });
      final mismatchPrefs = await SharedPreferences.getInstance();
      final mismatchStore = CredentialStore(storage: _FakeSecureStorage());
      final mismatch = await AccountPreferences.restoreSession(
        mismatchPrefs,
        expectedOrigin: testOrigin,
        credentialStore: mismatchStore,
      );
      expect(mismatch.isSignedOut, isTrue);
      expect(mismatch.isScoped, isFalse);
      expect(mismatch.accountId, isNull);
      expect(mismatchPrefs.getBool('local_session_active'), isFalse);
      expect(mismatchPrefs.getString('saved_api_key'), isNull);
      expect(mismatchPrefs.getString('access_token'), isNull);
      expect((await FitRelayStore().loadProfile()).spokenIntroduction, isNull);

      // 2. Missing origin fails closed rather than falling back to another origin.
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'access_token': 'tok_no_origin',
        'saved_api_key': 'KEY-NO-ORIGIN',
        'profile_note': 'NoOriginUser',
      });
      final missingOriginPrefs = await SharedPreferences.getInstance();
      final missingOrigin = await AccountPreferences.restoreSession(
        missingOriginPrefs,
        expectedOrigin: testOrigin,
        credentialStore: CredentialStore(storage: _FakeSecureStorage()),
      );
      expect(missingOrigin.isSignedOut, isTrue);
      expect((await FitRelayStore().loadProfile()).spokenIntroduction, isNull);

      // 3. Equivalent normalized origin preserves safe legacy upgrades.
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'access_token': 'tok_norm_origin',
        'access_token_origin': 'HTTPS://API.TEST:443/',
        'saved_api_key': 'KEY-NORM',
        'onboarding_completed': true,
        'profile_note': 'NormalizedOriginUser',
      });
      final normPrefs = await SharedPreferences.getInstance();
      final normRestored = await AccountPreferences.restoreSession(
        normPrefs,
        expectedOrigin: testOrigin,
        credentialStore: CredentialStore(storage: _FakeSecureStorage()),
      );
      expect(normRestored.isScoped, isTrue);
      expect(
        normRestored.accountId,
        AccountIdentity.deriveId(origin: testOrigin, apiKey: 'KEY-NORM'),
      );
      expect(
        (await FitRelayStore().loadProfile()).spokenIntroduction,
        'NormalizedOriginUser',
      );
      expect(normPrefs.getString('saved_api_key'), isNull);
      expect(normPrefs.getString('access_token'), isNull);
    },
  );

  testWidgets(
    'SuilianApp refuses to activate or send requests for a mismatched origin session',
    (tester) async {
      final otherOrigin = 'https://other.api.test';
      final otherAccountId = AccountIdentity.deriveId(
        origin: otherOrigin,
        apiKey: 'KEY-OTHER',
      );
      final fakeStorage = _FakeSecureStorage();
      final credStore = CredentialStore(storage: fakeStorage);
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        AccountIdentity.activeAccountIdPrefKey: otherAccountId,
        AccountIdentity.sessionStatePrefKey: 'active',
        AccountIdentity.scopedKey(otherAccountId, 'onboarding_completed'): true,
        AccountIdentity.scopedKey(otherAccountId, 'profile_note'):
            'OtherOriginAccount',
      });
      final prefs = await SharedPreferences.getInstance();
      await credStore.saveToken(
        prefs,
        token: 'tok_other_origin',
        origin: otherOrigin,
      );

      var networkCalls = 0;
      final api = ApiClient(
        baseUrl: testOrigin,
        credentialStore: credStore,
        client: MockClient((_) async {
          networkCalls++;
          return http.Response('{}', 200);
        }),
      );

      await tester.pumpWidget(
        SuilianApp(
          key: const ValueKey('boot_mismatched_origin'),
          apiClient: api,
          autoCheckUpdate: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('api_key_input')), findsOneWidget);
      expect(networkCalls, 0);
      expect((await FitRelayStore().loadProfile()).spokenIntroduction, isNull);
      await expectLater(
        api.authToken(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
    },
  );

  test(
    'failed re-login after transient storageError preserves old ref, local_session_active, and restart recovery',
    () async {
      final accountId = AccountIdentity.deriveId(
        origin: testOrigin,
        apiKey: 'KEY-RETRY-A',
      );
      final fakeStorage = _FakeSecureStorage();
      final credStore = CredentialStore(storage: fakeStorage);

      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        AccountIdentity.activeAccountIdPrefKey: accountId,
        AccountIdentity.sessionStatePrefKey: 'active',
        AccountIdentity.scopedKey(accountId, 'onboarding_completed'): true,
        AccountIdentity.scopedKey(accountId, 'profile_note'):
            'RecoverableUserA',
      });
      final prefs = await SharedPreferences.getInstance();
      final oldRef = await credStore.saveToken(
        prefs,
        token: 'tok_recoverable_a',
        origin: testOrigin,
      );
      expect(oldRef, isNotNull);

      // 1. Transient storageError on startup fails closed while keeping old
      // ref and local_session_active intact.
      fakeStorage.failRead = true;
      final firstRestore = await AccountPreferences.restoreSession(
        prefs,
        expectedOrigin: testOrigin,
        credentialStore: credStore,
      );
      expect(firstRestore.isSignedOut, isTrue);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), oldRef);
      expect(prefs.getBool('local_session_active'), isTrue);
      expect(
        prefs.getString(AccountIdentity.sessionStatePrefKey),
        AccountPreferences.signedOutState,
      );

      // 2. Retry login fails before committing the new token: must preserve
      // old ref and local_session_active while staying signed out in-process.
      fakeStorage.failWrite = true;
      final api = ApiClient(
        baseUrl: testOrigin,
        credentialStore: credStore,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'installation_id': 'ins_retry_fail',
              'access_token': 'tok_uncommitted_new',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );
      await expectLater(
        api.loginWithApiKey('KEY-RETRY-A'),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 500)
              .having((e) => e.message, 'message', contains('安全存储')),
        ),
      );
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), oldRef);
      expect(prefs.getString(CredentialStore.prefKeyOrigin), testOrigin);
      expect(prefs.getBool('local_session_active'), isTrue);
      expect(
        prefs.getString(AccountIdentity.sessionStatePrefKey),
        AccountPreferences.signedOutState,
      );
      expect((await AccountPreferences.resolve(prefs)).isSignedOut, isTrue);
      await expectLater(
        api.authToken(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );

      // 3. Once secure storage recovers, next restart restores original session.
      fakeStorage.failRead = false;
      fakeStorage.failWrite = false;
      final recovered = await AccountPreferences.restoreSession(
        prefs,
        expectedOrigin: testOrigin,
        credentialStore: credStore,
      );
      expect(recovered.isScoped, isTrue);
      expect(recovered.accountId, accountId);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), oldRef);
      expect(prefs.getBool('local_session_active'), isTrue);
      expect(await api.authToken(), 'tok_recoverable_a');
      expect(
        (await FitRelayStore().loadProfile()).spokenIntroduction,
        'RecoverableUserA',
      );
    },
  );

  test(
    'failed re-login after legacy startup storageError preserves legacy markers for restart recovery',
    () async {
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'access_token': 'legacy_tok_keep',
        'access_token_origin': testOrigin,
        'saved_api_key': 'LEGACY-RETRY-KEY',
        'onboarding_completed': true,
        'profile_note': 'LegacyRecoverable',
      });
      final prefs = await SharedPreferences.getInstance();
      final fakeStorage = _FakeSecureStorage(failWrite: true);
      final credStore = CredentialStore(storage: fakeStorage);

      final firstRestore = await AccountPreferences.restoreSession(
        prefs,
        expectedOrigin: testOrigin,
        credentialStore: credStore,
      );
      expect(firstRestore.isSignedOut, isTrue);

      final api = ApiClient(
        baseUrl: testOrigin,
        credentialStore: credStore,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'installation_id': 'ins_legacy_retry_fail',
              'access_token': 'tok_uncommitted_legacy',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );
      await expectLater(
        api.loginWithApiKey('LEGACY-RETRY-KEY'),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
        ),
      );
      expect(prefs.getString('access_token'), 'legacy_tok_keep');
      expect(prefs.getString('saved_api_key'), 'LEGACY-RETRY-KEY');
      expect(prefs.getBool('local_session_active'), isTrue);
      expect(prefs.getString('profile_note'), 'LegacyRecoverable');

      fakeStorage.failWrite = false;
      final recovered = await AccountPreferences.restoreSession(
        prefs,
        expectedOrigin: testOrigin,
        credentialStore: credStore,
      );
      expect(recovered.isScoped, isTrue);
      expect(
        recovered.accountId,
        AccountIdentity.deriveId(
          origin: testOrigin,
          apiKey: 'LEGACY-RETRY-KEY',
        ),
      );
      expect(
        (await FitRelayStore().loadProfile()).spokenIntroduction,
        'LegacyRecoverable',
      );
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString('saved_api_key'), isNull);
    },
  );

  test(
    'clearLocalCredentials during re-login over active session still clears ref and local_session_active',
    () async {
      final accountId = AccountIdentity.deriveId(
        origin: testOrigin,
        apiKey: 'KEY-RACE-ACTIVE',
      );
      final writeStarted = Completer<void>();
      final writeGate = Completer<void>();
      final seedStorage = _FakeSecureStorage();
      final seedStore = CredentialStore(storage: seedStorage);
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        AccountIdentity.activeAccountIdPrefKey: accountId,
        AccountIdentity.sessionStatePrefKey: 'active',
      });
      final prefs = await SharedPreferences.getInstance();
      await seedStore.saveToken(
        prefs,
        token: 'tok_old_active',
        origin: testOrigin,
      );

      final racingStorage = _FakeSecureStorage(
        onWriteStarted: writeStarted,
        writeGate: writeGate,
      )..values.addAll(seedStorage.values);
      final racingStore = CredentialStore(storage: racingStorage);
      final api = ApiClient(
        baseUrl: testOrigin,
        credentialStore: racingStore,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'installation_id': 'ins_race_active',
              'access_token': 'tok_aborted_new',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );

      final loginFuture = api.loginWithApiKey('KEY-RACE-ACTIVE');
      await writeStarted.future;

      final logoutFuture = api.clearLocalCredentials();
      writeGate.complete();

      await expectLater(
        loginFuture,
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 409),
        ),
      );
      await logoutFuture;

      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNull);
      expect(prefs.getBool('local_session_active'), isFalse);
      expect(
        racingStorage.values[CredentialStore.secureKeyAccessToken],
        isNull,
      );
      final restored = await AccountPreferences.restoreSession(
        prefs,
        expectedOrigin: testOrigin,
        credentialStore: racingStore,
      );
      expect(restored.isSignedOut, isTrue);
    },
  );

  test(
    'isolates credentials and account identities across same-host base paths while normalizing equivalent http(s) origins',
    () async {
      // Unified normalization matches across CredentialStore and AccountIdentity.
      const rootProd = ApiClient.productionBaseUrl;
      for (final raw in [
        rootProd,
        '$rootProd/',
        'HTTPS://FITRELAY-API.43-155-164-131.SSLIP.IO:443///',
        'https://user:pass@fitrelay-api.43-155-164-131.sslip.io/?foo=1#bar',
      ]) {
        expect(CredentialStore.normalizeOrigin(raw), rootProd);
        expect(AccountIdentity.normalizeOrigin(raw), rootProd);
      }

      for (final raw in [
        'https://api.test/staging',
        'https://api.test/staging/',
        'HTTPS://API.TEST:443/staging///',
        'https://user:secret@api.test:443/a/../staging/?token=leak#frag',
      ]) {
        expect(
          CredentialStore.normalizeOrigin(raw),
          'https://api.test/staging',
        );
        expect(
          AccountIdentity.normalizeOrigin(raw),
          'https://api.test/staging',
        );
      }

      expect(
        CredentialStore.normalizeOrigin('http://API.TEST:80/staging/'),
        'http://api.test/staging',
      );
      expect(
        CredentialStore.normalizeOrigin('https://api.test:8443/staging/'),
        'https://api.test:8443/staging',
      );
      for (final invalid in [
        '',
        '   ',
        'ftp://api.test/staging',
        'javascript:alert(1)',
        'not-a-url',
      ]) {
        expect(CredentialStore.normalizeOrigin(invalid), '');
        expect(AccountIdentity.normalizeOrigin(invalid), '');
      }

      // Root-domain account ID remains stable and isolated from subpaths.
      final rootId = AccountIdentity.deriveId(origin: rootProd, apiKey: 'KEY');
      expect(
        AccountIdentity.deriveId(origin: '$rootProd/', apiKey: 'KEY'),
        rootId,
      );
      final stagingId = AccountIdentity.deriveId(
        origin: 'https://api.test/staging/',
        apiKey: 'KEY',
      );
      final stagingNormId = AccountIdentity.deriveId(
        origin: 'https://user:pass@API.TEST:443/staging?q=1#h',
        apiKey: 'KEY',
      );
      final prodId = AccountIdentity.deriveId(
        origin: 'https://api.test/prod',
        apiKey: 'KEY',
      );
      final hostRootId = AccountIdentity.deriveId(
        origin: 'https://api.test',
        apiKey: 'KEY',
      );
      expect(stagingId, stagingNormId);
      expect(stagingId, isNot(equals(prodId)));
      expect(stagingId, isNot(equals(hostRootId)));

      // Credential saved for /staging strips userInfo/query/fragment and never
      // authenticates /prod or root / on the same host.
      SharedPreferences.setMockInitialValues({'local_session_active': true});
      final prefs = await SharedPreferences.getInstance();
      final credStore = CredentialStore(storage: _FakeSecureStorage());

      await expectLater(
        credStore.saveToken(
          prefs,
          token: 'tok_bad_scheme',
          origin: 'ftp://api.test/staging',
        ),
        throwsA(isA<CredentialStorageException>()),
      );

      await credStore.saveToken(
        prefs,
        token: 'tok_staging',
        origin: 'https://user:pass@API.TEST:443/staging/?debug=1#frag',
      );
      expect(
        prefs.getString(CredentialStore.prefKeyOrigin),
        'https://api.test/staging',
      );
      expect(
        (await credStore.readToken(
          prefs,
          expectedOrigin: 'https://api.test/staging/',
        )).token,
        'tok_staging',
      );
      expect(
        (await credStore.readToken(
          prefs,
          expectedOrigin: 'https://api.test/prod',
        )).status,
        CredentialReadStatus.missing,
      );
      expect(
        (await credStore.readToken(
          prefs,
          expectedOrigin: 'https://api.test',
        )).status,
        CredentialReadStatus.missing,
      );

      // Legacy plaintext credential for /staging fails closed when restoring /prod.
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'access_token': 'legacy_tok_staging',
        'access_token_origin': 'https://api.test/staging/',
        'saved_api_key': 'KEY-STAGING',
        'profile_note': 'StagingOnly',
      });
      final legacyPrefs = await SharedPreferences.getInstance();
      final wrongPathRestore = await AccountPreferences.restoreSession(
        legacyPrefs,
        expectedOrigin: 'https://api.test/prod',
        credentialStore: CredentialStore(storage: _FakeSecureStorage()),
      );
      expect(wrongPathRestore.isSignedOut, isTrue);
      expect((await FitRelayStore().loadProfile()).spokenIntroduction, isNull);
    },
  );
}

class _FakeSecureStorage implements SecureKeyValueStorage {
  _FakeSecureStorage({
    this.failRead = false,
    this.failWrite = false,
    this.corruptReadBack = false,
    this.writeDelay,
    this.onWriteStarted,
    this.writeGate,
  });

  final Map<String, String> values = {};
  bool failRead;
  bool failWrite;
  bool failDelete = false;
  bool corruptReadBack;
  final Duration? writeDelay;
  final Completer<void>? onWriteStarted;
  final Completer<void>? writeGate;

  @override
  Future<String?> read(String key) async {
    if (failRead) {
      throw PlatformException(code: 'KEYSTORE_READ_ERROR');
    }
    final stored = values[key];
    if (corruptReadBack && stored != null) {
      return 'corrupted_payload';
    }
    return stored;
  }

  @override
  Future<void> write(String key, String value) async {
    final started = onWriteStarted;
    if (started != null && !started.isCompleted) {
      started.complete();
    }
    final gate = writeGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    final delay = writeDelay;
    if (delay != null) {
      await Future<void>.delayed(delay);
    }
    if (failWrite) {
      throw PlatformException(code: 'KEYSTORE_WRITE_ERROR');
    }
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failDelete) {
      throw PlatformException(code: 'KEYSTORE_DELETE_ERROR');
    }
    values.remove(key);
  }
}
