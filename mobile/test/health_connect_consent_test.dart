import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/account/account_screen.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/health_connect_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

import 'helpers/account_navigation.dart';

class _FakeEnvironmentService implements EnvironmentService {
  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async => EnvironmentSnapshot(
    locationLabel: '上海市 · 徐汇区',
    weatherLabel: '晴 24°',
    humidity: 55,
    updatedAt: DateTime(2026, 12, 20, 12),
  );
}

class _StartupSyncStore extends FitRelayStore {
  int syncCalls = 0;

  @override
  bool get hasRemoteSync => true;

  @override
  Future<bool> syncWithRemote() async {
    syncCalls++;
    return true;
  }
}

class _ControlledCloudSharingStore extends FitRelayStore {
  int saveCalls = 0;
  Completer<void>? started;
  Completer<bool?>? gate;
  @override
  Future<bool> saveHealthCloudSharingEnabled(
    bool enabled, {
    int? expectedEpoch,
  }) async {
    saveCalls++;
    if (started != null && !started!.isCompleted) started!.complete();
    if (gate != null) {
      final override = await gate!.future;
      if (override != null) return override;
    }
    return super.saveHealthCloudSharingEnabled(
      enabled,
      expectedEpoch: expectedEpoch,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const testOrigin = 'http://api.test';
  const healthChannel = MethodChannel('ai.suilian.suilian_ai/health_connect');
  const service = MethodChannelHealthConnectService();

  Future<AccountPreferences> signIn(
    SharedPreferences prefs, {
    required String apiKey,
  }) async {
    await prefs.setString('access_token', 'tok_$apiKey');
    await prefs.setString('access_token_origin', testOrigin);
    await prefs.setString('saved_api_key', apiKey);
    await prefs.setBool('local_session_active', true);
    return AccountPreferences.activateForLogin(
      prefs,
      origin: testOrigin,
      apiKey: apiKey,
    );
  }

  Future<void> signOut(SharedPreferences prefs) async {
    await AccountPreferences.signOut(prefs);
    await prefs.setBool('local_session_active', false);
    await prefs.remove('access_token');
    await prefs.remove('access_token_origin');
    await prefs.remove('saved_api_key');
  }

  test(
    'app-wide OS grant for account A does not grant or expose metrics to account B',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      var nativeReadCalls = 0;
      var nativeRequestCalls = 0;
      var nativeStatusStr = 'available';
      var nativeGranted = true;
      var nativeGrantedAll = true;
      Map<String, dynamic> nativeSnapshot = {
        'sleep': {'total_minutes': 440},
        'steps_today': 9200,
        'resting_heart_rate_bpm': 57,
        'updated_at_ms': 1700000100000,
      };

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': nativeStatusStr,
                'granted': nativeGranted,
                'granted_all': nativeGrantedAll,
                if (nativeGranted)
                  'granted_permissions': ['READ_SLEEP', 'READ_STEPS'],
              };
            }
            if (call.method == 'requestPermissions') {
              nativeRequestCalls++;
              return <String, dynamic>{
                'granted': nativeGranted,
                'granted_all': nativeGrantedAll,
                if (nativeGranted)
                  'granted_permissions': ['READ_SLEEP', 'READ_STEPS'],
              };
            }
            if (call.method == 'readRecentSummary') {
              nativeReadCalls++;
              return Map<String, dynamic>.from(nativeSnapshot);
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      // Account A starts unconsented even though OS already granted to the app.
      final scopedA = await signIn(prefs, apiKey: 'HC-KEY-A');
      final initialA = await service.getStatus();
      expect(initialA.availability, HealthConnectAvailability.available);
      expect(initialA.granted, isFalse);
      expect(initialA.grantedAll, isFalse);
      expect(initialA.needsAccountConsent, isTrue);
      expect(await service.readRecentSummary(), isNull);
      expect(nativeReadCalls, 0);
      expect(await service.cachedSummary(), isNull);

      // Direct requestPermissions must not auto-consent from pre-existing OS
      // grants or trigger an OS prompt.
      expect(await service.requestPermissions(), isFalse);
      expect(nativeRequestCalls, 0);
      expect(scopedA.getBool('health_connect_consent_v1'), isNull);

      // Availability states other than available still report accurately.
      nativeStatusStr = 'update_required';
      final updateStatus = await service.getStatus();
      expect(
        updateStatus.availability,
        HealthConnectAvailability.updateRequired,
      );
      expect(updateStatus.granted, isFalse);
      expect(updateStatus.needsAccountConsent, isFalse);
      nativeStatusStr = 'available';

      // Explicit per-account confirmation enables account A only without OS prompt.
      expect(await service.confirmCurrentAccountConsent(), isTrue);
      expect(nativeRequestCalls, 0);
      expect(scopedA.getBool('health_connect_consent_v1'), isTrue);
      expect(prefs.containsKey('health_connect_consent_v1'), isFalse);

      final statusA = await service.getStatus();
      expect(statusA.granted, isTrue);
      expect(statusA.grantedAll, isTrue);
      expect(statusA.needsAccountConsent, isFalse);
      final snapA = await service.readRecentSummary();
      expect(snapA?.stepsToday, 9200);
      expect(snapA?.sleep?.totalMinutes, 440);
      expect(nativeReadCalls, 1);

      // Switching to account B must NOT inherit A's consent or expose metrics.
      await signOut(prefs);
      final scopedB = await signIn(prefs, apiKey: 'HC-KEY-B');
      expect(scopedB.getBool('health_connect_consent_v1'), isNull);

      final statusB = await service.getStatus();
      expect(statusB.availability, HealthConnectAvailability.available);
      expect(statusB.granted, isFalse);
      expect(statusB.grantedAll, isFalse);
      expect(statusB.needsAccountConsent, isTrue);
      expect(await service.requestPermissions(), isFalse);
      expect(nativeRequestCalls, 0);
      expect(await service.readRecentSummary(), isNull);
      expect(nativeReadCalls, 1);
      expect(await service.cachedSummary(), isNull);

      // B explicitly opts in via confirmation and reads independently without overwriting A.
      nativeSnapshot = {'steps_today': 3100, 'updated_at_ms': 1700000200000};
      expect(await service.confirmCurrentAccountConsent(), isTrue);
      expect(nativeRequestCalls, 0);
      expect(scopedB.getBool('health_connect_consent_v1'), isTrue);
      expect((await service.readRecentSummary())?.stepsToday, 3100);
      expect((await service.cachedSummary())?.stepsToday, 3100);
      expect(nativeReadCalls, 2);

      // Switching back to A restores A's consent and A's own cached metrics.
      await signOut(prefs);
      await signIn(prefs, apiKey: 'HC-KEY-A');
      expect((await service.getStatus()).granted, isTrue);
      final restoredA = await service.cachedSummary();
      expect(restoredA?.stepsToday, 9200);
      expect(restoredA?.sleep?.totalMinutes, 440);
    },
  );

  test(
    'revoking OS permissions clears cached summary and requires re-consent',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      var nativeGranted = false;
      var nativeGrantedAll = false;
      var nativeReadCalls = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': nativeGranted,
                'granted_all': nativeGrantedAll,
                'granted_permissions': nativeGranted
                    ? ['READ_SLEEP', 'READ_STEPS']
                    : <String>[],
              };
            }
            if (call.method == 'requestPermissions') {
              nativeGranted = true;
              nativeGrantedAll = true;
              return <String, dynamic>{
                'granted': true,
                'granted_all': true,
                'granted_permissions': ['READ_SLEEP', 'READ_STEPS'],
              };
            }
            if (call.method == 'readRecentSummary') {
              nativeReadCalls++;
              if (!nativeGranted) return null;
              return <String, dynamic>{
                'sleep': {'total_minutes': 410},
                'steps_today': 7500,
                'updated_at_ms': 1700000300000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      final scopedA = await signIn(prefs, apiKey: 'REV-KEY-A');
      expect(await service.requestPermissions(), isTrue);
      expect((await service.readRecentSummary())?.stepsToday, 7500);
      expect((await service.cachedSummary())?.stepsToday, 7500);
      expect(nativeReadCalls, 1);

      // Revoke in OS: calling cachedSummary directly must clear cache & consent.
      nativeGranted = false;
      nativeGrantedAll = false;
      expect(await service.cachedSummary(), isNull);
      expect(scopedA.getBool('health_connect_consent_v1'), isNull);

      final revokedStatus = await service.getStatus();
      expect(revokedStatus.isAvailable, isTrue);
      expect(revokedStatus.granted, isFalse);
      expect(revokedStatus.grantedAll, isFalse);
      expect(revokedStatus.needsAccountConsent, isFalse);
      expect(await service.readRecentSummary(), isNull);
      expect(nativeReadCalls, 1);

      // Even if B later grants app-wide OS permissions, A does not silently
      // regain consent after its revocation was observed.
      await signOut(prefs);
      await signIn(prefs, apiKey: 'REV-KEY-B');
      expect(await service.requestPermissions(), isTrue);

      await signOut(prefs);
      await signIn(prefs, apiKey: 'REV-KEY-A');
      final statusAfterB = await service.getStatus();
      expect(statusAfterB.granted, isFalse);
      expect(statusAfterB.needsAccountConsent, isTrue);
      expect(await service.readRecentSummary(), isNull);
      expect(await service.cachedSummary(), isNull);
      expect(nativeReadCalls, 1);
    },
  );

  test(
    'narrowing OS permissions invalidates previous cache while honoring partial grants',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      var nativeGranted = true;
      var nativeGrantedAll = true;
      List<String>? grantedPermissions;
      Map<String, dynamic>? nativeSnapshot = {
        'sleep': {'total_minutes': 450},
        'steps_today': 10200,
        'resting_heart_rate_bpm': 55,
        'updated_at_ms': 1700000400000,
      };

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': nativeGranted,
                'granted_all': nativeGrantedAll,
                'granted_permissions': ?grantedPermissions,
              };
            }
            if (call.method == 'requestPermissions') {
              return <String, dynamic>{
                'granted': nativeGranted,
                'granted_all': nativeGrantedAll,
              };
            }
            if (call.method == 'readRecentSummary') {
              final snap = nativeSnapshot;
              return snap == null ? null : Map<String, dynamic>.from(snap);
            }
            if (call.method == 'openSettings') {
              return true;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      await signIn(prefs, apiKey: 'NARROW-KEY-A');
      expect(await service.confirmCurrentAccountConsent(), isTrue);
      final fullSnap = await service.readRecentSummary();
      expect(fullSnap?.sleep?.totalMinutes, 450);
      expect(fullSnap?.stepsToday, 10200);

      // Narrow from full grant to partial grant (e.g., sleep revoked).
      nativeGrantedAll = false;
      final partialStatus = await service.getStatus();
      expect(partialStatus.isAvailable, isTrue);
      expect(partialStatus.granted, isTrue);
      expect(partialStatus.grantedAll, isFalse);
      expect(await service.cachedSummary(), isNull);

      // Reading under partial grant succeeds and caches only permitted metrics.
      nativeSnapshot = {'steps_today': 10200, 'updated_at_ms': 1700000450000};
      final partialSnap = await service.readRecentSummary();
      expect(partialSnap?.stepsToday, 10200);
      expect(partialSnap?.sleep, isNull);
      final cachedPartial = await service.cachedSummary();
      expect(cachedPartial?.stepsToday, 10200);
      expect(cachedPartial?.sleep, isNull);

      // Opening Health Connect settings clears cached summary until re-read.
      await service.openSettings();
      expect(await service.cachedSummary(), isNull);

      // When native exposes granted_permissions, partial-to-narrower-partial
      // invalidates the previous cache too.
      grantedPermissions = ['READ_SLEEP', 'READ_STEPS'];
      nativeSnapshot = {
        'sleep': {'total_minutes': 420},
        'steps_today': 6000,
        'updated_at_ms': 1700000500000,
      };
      expect((await service.readRecentSummary())?.sleep?.totalMinutes, 420);
      expect((await service.cachedSummary())?.sleep?.totalMinutes, 420);

      grantedPermissions = ['READ_STEPS'];
      expect(await service.cachedSummary(), isNull);

      // Null result from readRecentSummary also clears any prior cache.
      nativeSnapshot = {'steps_today': 6100, 'updated_at_ms': 1700000550000};
      expect((await service.readRecentSummary())?.stepsToday, 6100);
      nativeSnapshot = null;
      expect(await service.readRecentSummary(), isNull);
      expect(await service.cachedSummary(), isNull);
    },
  );

  test(
    'guards stale async requestPermissions, confirmCurrentAccountConsent, getStatus, and cachedSummary across account switches',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      var nativeGranted = false;
      final requestStarted = Completer<void>();
      final requestGate = Completer<Map<String, dynamic>>();
      Completer<void>? statusStarted;
      Completer<Map<String, dynamic>>? statusGate;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'requestPermissions') {
              if (!requestStarted.isCompleted) requestStarted.complete();
              return requestGate.future;
            }
            if (call.method == 'getStatus') {
              final gate = statusGate;
              if (gate != null) {
                final started = statusStarted;
                if (started != null && !started.isCompleted) {
                  started.complete();
                }
                return gate.future;
              }
              return <String, dynamic>{
                'status': 'available',
                'granted': nativeGranted,
                'granted_all': nativeGranted,
                'granted_permissions': nativeGranted
                    ? ['READ_STEPS']
                    : <String>[],
              };
            }
            if (call.method == 'readRecentSummary') {
              return <String, dynamic>{
                'steps_today': 5400,
                'updated_at_ms': 1700000600000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      // Stale requestPermissions (from zero OS grants) for A completes after switching to B.
      final scopedA = await signIn(prefs, apiKey: 'RACE-A');
      final staleRequest = service.requestPermissions();
      await requestStarted.future;
      await signOut(prefs);
      final scopedB = await signIn(prefs, apiKey: 'RACE-B');
      nativeGranted = true;
      requestGate.complete({
        'granted': true,
        'granted_all': true,
        'granted_permissions': ['READ_STEPS'],
      });

      expect(await staleRequest, isFalse);
      expect(scopedB.getBool('health_connect_consent_v1'), isNull);
      expect((await service.getStatus()).granted, isFalse);

      // Also verify A did not get consent from the aborted request.
      await signOut(prefs);
      await signIn(prefs, apiKey: 'RACE-A');
      expect(scopedA.isStillActive(prefs), isFalse);
      expect((await service.getStatus()).granted, isFalse);

      // Stale confirmCurrentAccountConsent for A completing after switch to B must not grant either account.
      statusStarted = Completer<void>();
      statusGate = Completer<Map<String, dynamic>>();
      final staleConfirmFuture = service.confirmCurrentAccountConsent();
      await statusStarted.future;
      await signOut(prefs);
      final switchedB = await signIn(prefs, apiKey: 'RACE-B');
      statusGate.complete({
        'status': 'available',
        'granted': true,
        'granted_all': false,
        'granted_permissions': ['READ_STEPS'],
      });
      expect(await staleConfirmFuture, isFalse);
      expect(switchedB.getBool('health_connect_consent_v1'), isNull);
      statusStarted = null;
      statusGate = null;

      await signOut(prefs);
      await signIn(prefs, apiKey: 'RACE-A');
      expect((await service.getStatus()).granted, isFalse);

      // Grant A legitimately, populate cache, then switch mid-getStatus / mid-cachedSummary.
      final activeA = await AccountPreferences.resolve(prefs);
      await activeA.setBool('health_connect_consent_v1', true);
      expect((await service.readRecentSummary())?.stepsToday, 5400);

      statusStarted = Completer<void>();
      statusGate = Completer<Map<String, dynamic>>();
      final staleStatusFuture = service.getStatus();
      await statusStarted.future;
      await signOut(prefs);
      await signIn(prefs, apiKey: 'RACE-B');
      statusGate.complete({
        'status': 'available',
        'granted': true,
        'granted_all': true,
      });
      final staleStatus = await staleStatusFuture;
      expect(staleStatus.isAvailable, isTrue);
      expect(staleStatus.granted, isFalse);
      expect(staleStatus.grantedAll, isFalse);
      expect(staleStatus.needsAccountConsent, isFalse);

      // Stale cachedSummary for A completing after switch to B returns null.
      statusStarted = null;
      statusGate = null;
      await signOut(prefs);
      await signIn(prefs, apiKey: 'RACE-A');
      statusStarted = Completer<void>();
      statusGate = Completer<Map<String, dynamic>>();
      final staleCachedFuture = service.cachedSummary();
      await statusStarted.future;
      await signOut(prefs);
      await signIn(prefs, apiKey: 'RACE-B');
      statusGate.complete({
        'status': 'available',
        'granted': true,
        'granted_all': true,
      });
      expect(await staleCachedFuture, isNull);
    },
  );

  test(
    'preserves existing unscoped unit test behavior without auth session keys',
    () async {
      // 1. Pre-populated unprefixed cache works without any MethodChannel mock.
      SharedPreferences.setMockInitialValues({
        'health_connect_summary_v1': jsonEncode(
          const HealthSnapshot(stepsToday: 4200, updatedAtMs: 1000).toJson(),
        ),
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, null);

      final prePopulated = await service.cachedSummary();
      expect(prePopulated?.stepsToday, 4200);

      // 2. readRecentSummary works when only readRecentSummary is mocked.
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'readRecentSummary') {
              return <String, dynamic>{
                'steps_today': 6300,
                'updated_at_ms': 2000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      final read = await service.readRecentSummary();
      expect(read?.stepsToday, 6300);
      expect((await service.cachedSummary())?.stepsToday, 6300);

      // 3. getStatus honors native partial grant without requiring consent key.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': true,
                'granted_all': false,
              };
            }
            if (call.method == 'requestPermissions') {
              return <String, dynamic>{'granted': true, 'granted_all': false};
            }
            return null;
          });

      final status = await service.getStatus();
      expect(status.isAvailable, isTrue);
      expect(status.granted, isTrue);
      expect(status.grantedAll, isFalse);
      expect(await service.requestPermissions(), isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey('health_connect_consent_v1'), isFalse);
    },
  );

  test(
    'zero OS grants uses native requestPermissions and requires a real new permission',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      var grantedPermissions = <String>[];
      var nativeRequestCalls = 0;
      List<String> permissionsToGrantOnRequest = <String>[];
      Map<String, dynamic> nextRequestResponse = {
        'granted': false,
        'granted_all': false,
        'granted_permissions': <String>[],
      };

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': grantedPermissions.isNotEmpty,
                'granted_all': grantedPermissions.length >= 5,
                'granted_permissions': grantedPermissions,
              };
            }
            if (call.method == 'requestPermissions') {
              nativeRequestCalls++;
              if (permissionsToGrantOnRequest.isNotEmpty) {
                grantedPermissions = List<String>.from(
                  permissionsToGrantOnRequest,
                );
              }
              return nextRequestResponse;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      final scopedA = await signIn(prefs, apiKey: 'ZERO-KEY-A');

      // 1. Rejection on zero OS grants leaves account unconsented.
      expect(await service.requestPermissions(), isFalse);
      expect(nativeRequestCalls, 1);
      expect(scopedA.getBool('health_connect_consent_v1'), isNull);

      // 2. granted=true without any real new permission must not set consent.
      nextRequestResponse = {
        'granted': true,
        'granted_all': false,
        'granted_permissions': <String>[],
      };
      expect(await service.requestPermissions(), isFalse);
      expect(nativeRequestCalls, 2);
      expect(scopedA.getBool('health_connect_consent_v1'), isNull);

      // 3. Granting 1 real permission records consent for A only.
      permissionsToGrantOnRequest = ['READ_STEPS'];
      nextRequestResponse = {
        'granted': true,
        'granted_all': false,
        'granted_permissions': ['READ_STEPS'],
      };

      expect(await service.requestPermissions(), isTrue);
      expect(nativeRequestCalls, 3);
      expect(scopedA.getBool('health_connect_consent_v1'), isTrue);
      final statusA = await service.getStatus();
      expect(statusA.granted, isTrue);
      expect(statusA.grantedAll, isFalse);

      // 4. Switching to B with 1/5 existing OS grant must never call native
      // requestPermissions or set B's consent on direct requestPermissions().
      await signOut(prefs);
      final scopedB = await signIn(prefs, apiKey: 'ZERO-KEY-B');
      expect(await service.requestPermissions(), isFalse);
      expect(nativeRequestCalls, 3);
      expect(scopedB.getBool('health_connect_consent_v1'), isNull);
    },
  );

  testWidgets(
    'AccountScreen shows confirmation dialog for existing 1/5 OS grant: cancel, accept without elevation, then 补充授权 separately',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      var grantedPermissions = <String>['READ_STEPS'];
      var nativeRequestCalls = 0;
      var nativeReadCalls = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': grantedPermissions.isNotEmpty,
                'granted_all': grantedPermissions.length >= 5,
                'granted_permissions': grantedPermissions,
              };
            }
            if (call.method == 'requestPermissions') {
              nativeRequestCalls++;
              grantedPermissions = [
                'READ_SLEEP',
                'READ_EXERCISE',
                'READ_STEPS',
                'READ_RESTING_HEART_RATE',
                'READ_ACTIVE_CALORIES_BURNED',
              ];
              return <String, dynamic>{
                'granted': true,
                'granted_all': true,
                'granted_permissions': grantedPermissions,
              };
            }
            if (call.method == 'readRecentSummary') {
              nativeReadCalls++;
              return <String, dynamic>{
                'steps_today': 6400,
                if (grantedPermissions.contains('READ_SLEEP'))
                  'sleep': {'total_minutes': 450},
                'updated_at_ms': 1700000700000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      // Account A already consented on this device; switch to unconsented Account B.
      final scopedA = await signIn(prefs, apiKey: 'UI-ACC-A');
      expect(await service.confirmCurrentAccountConsent(), isTrue);
      expect(scopedA.getBool('health_connect_consent_v1'), isTrue);

      await signOut(prefs);
      final scopedB = await signIn(prefs, apiKey: 'UI-ACC-B');

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AccountScreen(
            onLogout: () async {},
            healthService: const MethodChannelHealthConnectService(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);

      // Must show clear pending-confirmation state, never ambiguous '未授权', and never read data.
      expect(find.text('待当前账号确认'), findsOneWidget);
      expect(find.text('允许当前账号读取'), findsOneWidget);
      expect(find.text('未授权'), findsNothing);
      expect(find.textContaining('6400'), findsNothing);
      expect(nativeReadCalls, 0);
      expect(nativeRequestCalls, 0);

      // Tapping CTA opens confirmation dialog without issuing OS prompt; Cancel keeps B unconsented.
      await tester.ensureVisible(find.text('允许当前账号读取'));
      await tester.tap(find.text('允许当前账号读取'));
      await tester.pumpAndSettle();

      expect(find.text('允许当前账号读取健康数据？'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);
      expect(find.text('允许读取'), findsOneWidget);
      expect(nativeRequestCalls, 0);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      expect(scopedB.getBool('health_connect_consent_v1'), isNull);
      expect(find.text('待当前账号确认'), findsOneWidget);
      expect(find.textContaining('6400'), findsNothing);
      expect(nativeReadCalls, 0);
      expect(nativeRequestCalls, 0);

      // Accepting grants existing 1/5 permissions only (no elevation) and exposes 补充授权 separately.
      await tester.ensureVisible(find.text('允许当前账号读取'));
      await tester.tap(find.text('允许当前账号读取'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('允许读取'));
      await tester.pumpAndSettle();

      expect(scopedB.getBool('health_connect_consent_v1'), isTrue);
      expect(nativeRequestCalls, 0);
      expect(nativeReadCalls, 1);
      expect(find.text('部分授权'), findsOneWidget);
      expect(find.text('补充授权'), findsOneWidget);
      expect(find.textContaining('6400'), findsOneWidget);
      expect(find.textContaining('7 小时 30 分'), findsNothing);

      // Tapping 补充授权 now issues native requestPermissions to elevate to full access.
      await tester.ensureVisible(find.text('补充授权'));
      await tester.tap(find.text('补充授权'));
      await tester.pumpAndSettle();

      expect(nativeRequestCalls, 1);
      expect(find.text('已授权'), findsOneWidget);
      expect(find.textContaining('7 小时 30 分'), findsOneWidget);
    },
  );

  testWidgets(
    'HomeScreen shows confirmation dialog for existing 1/5 OS grant: cancel, accept existing only, then 补充授权 separately',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      var grantedPermissions = <String>['READ_STEPS'];
      var nativeRequestCalls = 0;
      var nativeReadCalls = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': grantedPermissions.isNotEmpty,
                'granted_all': grantedPermissions.length >= 5,
                'granted_permissions': grantedPermissions,
              };
            }
            if (call.method == 'requestPermissions') {
              nativeRequestCalls++;
              grantedPermissions = [
                'READ_SLEEP',
                'READ_EXERCISE',
                'READ_STEPS',
                'READ_RESTING_HEART_RATE',
                'READ_ACTIVE_CALORIES_BURNED',
              ];
              return <String, dynamic>{
                'granted': true,
                'granted_all': true,
                'granted_permissions': grantedPermissions,
              };
            }
            if (call.method == 'readRecentSummary') {
              nativeReadCalls++;
              return <String, dynamic>{
                'steps_today': 6400,
                'updated_at_ms': 1700000800000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      final scopedB = await signIn(prefs, apiKey: 'HOME-ACC-B');
      final apiClient = ApiClient(
        client: MockClient((_) async => http.Response('{}', 404)),
        baseUrl: testOrigin,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 12, 20),
            environmentService: _FakeEnvironmentService(),
            healthService: const MethodChannelHealthConnectService(),
            apiClient: apiClient,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('本设备已授权健康数据 · 确认当前账号读取'), findsOneWidget);
      expect(find.text('连接 Android 健康'), findsNothing);
      expect(find.textContaining('6400'), findsNothing);
      expect(nativeReadCalls, 0);
      expect(nativeRequestCalls, 0);

      // Cancel in dialog keeps B unconsented with zero OS prompts.
      await tester.ensureVisible(find.text('本设备已授权健康数据 · 确认当前账号读取'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('本设备已授权健康数据 · 确认当前账号读取').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('允许当前账号读取健康数据？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      expect(scopedB.getBool('health_connect_consent_v1'), isNull);
      expect(find.text('本设备已授权健康数据 · 确认当前账号读取'), findsOneWidget);
      expect(nativeReadCalls, 0);
      expect(nativeRequestCalls, 0);

      // Accept grants existing 1/5 only and shows partial 补充授权 CTA separately.
      await tester.ensureVisible(find.text('本设备已授权健康数据 · 确认当前账号读取'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('本设备已授权健康数据 · 确认当前账号读取').hitTestable());
      await tester.pumpAndSettle();
      await tester.tap(find.text('允许读取'));
      await tester.pumpAndSettle();

      expect(scopedB.getBool('health_connect_consent_v1'), isTrue);
      expect(nativeRequestCalls, 0);
      expect(nativeReadCalls, 1);
      expect(find.textContaining('6400'), findsOneWidget);
      expect(find.text('已开启部分健康权限 · 补充授权'), findsOneWidget);

      // Separate 补充授权 triggers native requestPermissions for elevation.
      await tester.ensureVisible(find.text('已开启部分健康权限 · 补充授权'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('已开启部分健康权限 · 补充授权').hitTestable());
      await tester.pumpAndSettle();

      expect(nativeRequestCalls, 1);
      expect(find.text('已开启部分健康权限 · 补充授权'), findsNothing);
    },
  );

  testWidgets(
    'manual settings grant and passive resume never auto-consent and surface confirmation CTA in AccountScreen and HomeScreen',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      var grantedPermissions = <String>[];
      var nativeRequestCalls = 0;
      var nativeReadCalls = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': grantedPermissions.isNotEmpty,
                'granted_all': grantedPermissions.length >= 5,
                'granted_permissions': grantedPermissions,
              };
            }
            if (call.method == 'requestPermissions') {
              nativeRequestCalls++;
              return <String, dynamic>{
                'granted': false,
                'granted_all': false,
                'granted_permissions': <String>[],
              };
            }
            if (call.method == 'readRecentSummary') {
              nativeReadCalls++;
              return <String, dynamic>{
                'steps_today': 8800,
                'updated_at_ms': 1700000900000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      final scopedA = await signIn(prefs, apiKey: 'MANUAL-A');

      // 1. AccountScreen: start with zero OS grants, then grant manually in settings & resume.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: AccountScreen(
            onLogout: () async {},
            healthService: const MethodChannelHealthConnectService(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);

      expect(find.text('未授权'), findsOneWidget);
      expect(find.text('授权读取健康数据'), findsOneWidget);

      grantedPermissions = ['READ_STEPS'];
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(scopedA.getBool('health_connect_consent_v1'), isNull);
      expect(nativeReadCalls, 0);
      expect(nativeRequestCalls, 0);
      expect(find.text('未授权'), findsNothing);
      expect(find.text('待当前账号确认'), findsOneWidget);
      expect(find.text('允许当前账号读取'), findsOneWidget);
      expect(find.textContaining('8800'), findsNothing);

      // 2. HomeScreen: start with zero OS grants, then grant manually in settings & resume.
      grantedPermissions = [];
      final apiClient = ApiClient(
        client: MockClient((_) async => http.Response('{}', 404)),
        baseUrl: testOrigin,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 12, 20),
            environmentService: _FakeEnvironmentService(),
            healthService: const MethodChannelHealthConnectService(),
            apiClient: apiClient,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('连接 Android 健康'), findsOneWidget);

      grantedPermissions = ['READ_STEPS'];
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(scopedA.getBool('health_connect_consent_v1'), isNull);
      expect(nativeReadCalls, 0);
      expect(nativeRequestCalls, 0);
      expect(find.text('连接 Android 健康'), findsNothing);
      expect(find.text('本设备已授权健康数据 · 确认当前账号读取'), findsOneWidget);
      expect(find.textContaining('8800'), findsNothing);
    },
  );

  testWidgets(
    'switching account while confirmation dialog is open blocks stale consent grant',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      var nativeRequestCalls = 0;
      var nativeReadCalls = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': true,
                'granted_all': false,
                'granted_permissions': ['READ_STEPS'],
              };
            }
            if (call.method == 'requestPermissions') {
              nativeRequestCalls++;
              return <String, dynamic>{
                'granted': true,
                'granted_all': false,
                'granted_permissions': ['READ_STEPS'],
              };
            }
            if (call.method == 'readRecentSummary') {
              nativeReadCalls++;
              return <String, dynamic>{
                'steps_today': 7200,
                'updated_at_ms': 1700001000000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      await signIn(prefs, apiKey: 'DIALOG-SWITCH-B');

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AccountScreen(
            onLogout: () async {},
            healthService: const MethodChannelHealthConnectService(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);

      await tester.ensureVisible(find.text('允许当前账号读取'));
      await tester.tap(find.text('允许当前账号读取'));
      await tester.pumpAndSettle();
      expect(find.text('允许当前账号读取健康数据？'), findsOneWidget);

      // Account switches from B to C while B's confirmation dialog is open.
      await signOut(prefs);
      final scopedC = await signIn(prefs, apiKey: 'DIALOG-SWITCH-C');

      // Confirming the stale dialog must NOT grant consent to B or C.
      await tester.tap(find.text('允许读取'));
      await tester.pumpAndSettle();

      expect(scopedC.getBool('health_connect_consent_v1'), isNull);
      expect(nativeRequestCalls, 0);
      expect(nativeReadCalls, 0);

      // Verify B also stayed unconsented.
      await signOut(prefs);
      final restoredB = await signIn(prefs, apiKey: 'DIALOG-SWITCH-B');
      expect(restoredB.getBool('health_connect_consent_v1'), isNull);
    },
  );

  testWidgets(
    'consent dialog uses plain local-first wording with adjacent non-accent actions and scales cleanly',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      Widget harness(double scale) => MaterialApp(
        key: ValueKey('dialog_$scale'),
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showHealthConnectConsentDialog(context),
              child: const Text('open'),
            ),
          ),
        ),
      );

      await tester.pumpWidget(harness(1.0));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('允许当前账号读取健康数据？'), findsOneWidget);
      expect(find.textContaining('设备本地'), findsOneWidget);
      expect(find.textContaining('单独开启'), findsOneWidget);
      final cancelBtn = find.ancestor(
        of: find.text('取消'),
        matching: find.byType(OutlinedButton),
      );
      final allowBtn = find.ancestor(
        of: find.text('允许读取'),
        matching: find.byType(FilledButton),
      );
      final cancelRect = tester.getRect(cancelBtn);
      final allowRect = tester.getRect(allowBtn);
      expect((cancelRect.center.dy - allowRect.center.dy).abs(), lessThan(2.0));
      expect(cancelRect.right, lessThanOrEqualTo(allowRect.left));
      expect(allowRect.width, lessThan(180));
      expect(allowRect.height, greaterThanOrEqualTo(44));
      expect(
        tester
            .widget<FilledButton>(allowBtn)
            .style
            ?.backgroundColor
            ?.resolve({}),
        isNot(AppPalette.light.accent),
      );

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(harness(2.0));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'AccountScreen cloud health toggle defaults OFF, controls HomeScreen greeting payload/cache, and isolates accounts',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final greetingPayloads = <Map<String, dynamic>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': true,
                'granted_all': true,
                'granted_permissions': ['READ_SLEEP', 'READ_STEPS'],
              };
            }
            if (call.method == 'readRecentSummary') {
              return <String, dynamic>{
                'sleep': {'total_minutes': 310},
                'latest_workout': {
                  'title': '隐私跑步路线',
                  'duration_minutes': 30,
                  'hours_ago': 4,
                },
                'steps_today': 6500,
                'updated_at_ms': 1700001100000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      await signIn(prefs, apiKey: 'CLOUD-TOGGLE-A');
      expect(await service.confirmCurrentAccountConsent(), isTrue);
      final store = FitRelayStore();
      final apiClient = ApiClient(
        baseUrl: testOrigin,
        store: store,
        client: MockClient((req) async {
          if (req.url.path != '/v1/coach/greeting') {
            return http.Response('{}', 404);
          }
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          greetingPayloads.add(body);
          return http.Response(
            jsonEncode({
              'greeting': body.containsKey('health_context')
                  ? '云端含健康问候'
                  : '云端无健康问候',
              'mood': 'wave',
              'tag': '陪练中',
              'source': 'ai',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AccountScreen(
            onLogout: () async {},
            store: store,
            healthService: service,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('health_cloud_sharing_switch')),
            )
            .value,
        isFalse,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 12, 20, 14),
            environmentService: _FakeEnvironmentService(),
            healthService: service,
            apiClient: apiClient,
            store: store,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(greetingPayloads, isNotEmpty);
      expect(greetingPayloads.last.containsKey('health_context'), isFalse);

      // Toggle ON sends health_context without raw workout title.
      await store.saveHealthCloudSharingEnabled(true);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(greetingPayloads.last.containsKey('health_context'), isTrue);
      expect(
        ((greetingPayloads.last['health_context'] as Map)['latest_workout']
                as Map)
            .containsKey('title'),
        isFalse,
      );

      // Toggle OFF invalidates stale cloud greeting cache and stops sending health_context.
      final countBeforeOff = greetingPayloads.length;
      await store.saveHealthCloudSharingEnabled(false);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(greetingPayloads.length, greaterThan(countBeforeOff));
      expect(greetingPayloads.last.containsKey('health_context'), isFalse);

      // Switching from A (ON) to B keeps B defaulted OFF.
      await store.saveHealthCloudSharingEnabled(true);
      await signOut(prefs);
      await signIn(prefs, apiKey: 'CLOUD-TOGGLE-B');
      expect(await store.loadHealthCloudSharingEnabled(), isFalse);
    },
  );

  testWidgets(
    'AccountScreen cloud sharing switch has accessible dark/light contrast, honest state captions, and guarded persistence',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': true,
                'granted_all': true,
                'granted_permissions': ['READ_SLEEP', 'READ_STEPS'],
              };
            }
            if (call.method == 'readRecentSummary') {
              return <String, dynamic>{
                'steps_today': 5200,
                'updated_at_ms': 1700001200000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      double contrast(Color a, Color b) {
        final la = a.computeLuminance(), lb = b.computeLuminance();
        return (la > lb ? la + 0.05 : lb + 0.05) /
            (la > lb ? lb + 0.05 : la + 0.05);
      }

      void expectContrast(SwitchListTile t, AppPalette p) {
        final offTrack = t.trackColor!.resolve({})!,
            onTrack = t.trackColor!.resolve({WidgetState.selected})!;
        expect(
          contrast(t.trackOutlineColor!.resolve({})!, p.background),
          greaterThanOrEqualTo(3.0),
        );
        expect(
          contrast(t.thumbColor!.resolve({})!, offTrack),
          greaterThanOrEqualTo(3.0),
        );
        expect(contrast(onTrack, p.background), greaterThanOrEqualTo(3.0));
        expect(
          contrast(t.thumbColor!.resolve({WidgetState.selected})!, onTrack),
          greaterThanOrEqualTo(3.0),
        );
      }

      final sw = find.byKey(const ValueKey('health_cloud_sharing_switch'));
      String caption() =>
          (tester.widget<SwitchListTile>(sw).subtitle! as Text).data!;
      final scopedA = await signIn(prefs, apiKey: 'SWITCH-POLISH-A');
      final store = _ControlledCloudSharingStore();
      Widget app(ThemeData theme, Key key) => MaterialApp(
        key: key,
        theme: theme,
        home: AccountScreen(
          onLogout: () async {},
          store: store,
          healthService: service,
        ),
      );

      await tester.pumpWidget(app(AppTheme.dark, const ValueKey('dark')));
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);
      expectContrast(tester.widget<SwitchListTile>(sw), AppPalette.dark);
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);
      expect(
        caption(),
        allOf(
          startsWith('已关闭，'),
          contains('随练服务器及 AI 服务'),
          contains('睡眠、运动统计、步数、静息心率、活动热量'),
          contains('不含运动名称'),
          contains('教练问候与训练计划'),
        ),
      );

      // Tap ON without per-account consent: persists without modal, shows inactive caption, keeps consent separate.
      await tester.ensureVisible(sw);
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.widget<SwitchListTile>(sw).value, isTrue);
      expect(caption(), allOf(startsWith('已开启，暂未生效。'), contains('暂不发送')));
      expect(scopedA.getBool('health_connect_consent_v1'), isNull);
      expect(await store.loadHealthCloudSharingEnabled(), isTrue);

      // Confirm consent & remount in light theme: persisted ON shows active caption & accessible light contrast.
      expect(await service.confirmCurrentAccountConsent(), isTrue);
      await tester.pumpWidget(app(AppTheme.light, const ValueKey('light')));
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);
      expectContrast(tester.widget<SwitchListTile>(sw), AppPalette.light);
      expect(tester.widget<SwitchListTile>(sw).value, isTrue);
      expect(
        caption(),
        allOf(
          startsWith('已开启，'),
          isNot(contains('已关闭')),
          isNot(contains('未生效')),
        ),
      );

      // Toggle OFF, then verify repeated-tap guard, persistence failure (no fake ON), and mid-save account switch (no cross-account write).
      await tester.ensureVisible(sw);
      await tester.tap(sw);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);

      store
        ..saveCalls = 0
        ..started = Completer<void>()
        ..gate = Completer<bool?>();
      await tester.tap(sw);
      await tester.pump();
      await store.started!.future;
      await tester.tap(sw);
      await tester.pump();
      expect(store.saveCalls, 1);
      store.gate!.complete(false);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);
      expect(find.text('设置保存失败，请重试'), findsOneWidget);

      ScaffoldMessenger.of(tester.element(sw)).clearSnackBars();
      await tester.pump();
      store
        ..started = Completer<void>()
        ..gate = Completer<bool?>();
      await tester.tap(sw);
      await tester.pump();
      await store.started!.future;
      await signOut(prefs);
      await signIn(prefs, apiKey: 'SWITCH-POLISH-B');
      store.gate!.complete(null);
      await tester.pumpAndSettle();
      expect(await store.loadHealthCloudSharingEnabled(), isFalse);
      expect(tester.widget<SwitchListTile>(sw).value, isFalse);
    },
  );

  testWidgets(
    'home waits for Health Connect before the first greeting and reuses the same account cache on reentry',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final summary = Completer<Map<String, dynamic>>();
      messenger.setMockMethodCallHandler(healthChannel, (call) async {
        if (call.method == 'getStatus') {
          return <String, dynamic>{
            'status': 'available',
            'granted': true,
            'granted_all': false,
            'granted_permissions': ['android.permission.health.READ_EXERCISE'],
          };
        }
        if (call.method == 'readRecentSummary') return summary.future;
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(healthChannel, null),
      );
      await signIn(prefs, apiKey: 'GREET-SYNC-A');
      expect(await service.confirmCurrentAccountConsent(), isTrue);
      final store = _StartupSyncStore();
      await store.saveHealthCloudSharingEnabled(true);
      final payloads = <Map<String, dynamic>>[];
      final api = ApiClient(
        baseUrl: testOrigin,
        store: store,
        client: MockClient((req) async {
          if (req.url.path != '/v1/coach/greeting') {
            return http.Response('{}', 404);
          }
          payloads.add(jsonDecode(req.body) as Map<String, dynamic>);
          return http.Response(
            jsonEncode({
              'greeting': '准备好了吗',
              'mood': 'wave',
              'tag': '陪练中',
              'source': 'ai',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      Widget home({bool embedded = false}) => MaterialApp(
        theme: AppTheme.light,
        home: HomeScreen(
          embeddedInShell: embedded,
          date: DateTime(2026, 12, 20, 14),
          environmentService: _FakeEnvironmentService(),
          healthService: service,
          apiClient: api,
          store: store,
          autoCheckUpdate: false,
        ),
      );
      await tester.pumpWidget(home(embedded: true));
      await tester.pumpAndSettle();
      expect(
        payloads,
        isEmpty,
        reason:
            'Do not send a provisional greeting while permissions and local data are loading.',
      );
      summary.complete({
        'workouts_last_7_days_count': 1,
        'workouts_last_7_days_minutes': 31,
        'updated_at_ms': 1700001100000,
      });
      await tester.pump();
      await tester.pumpAndSettle();
      expect(store.syncCalls, 0, reason: 'The shell already syncs on login.');
      expect(payloads, hasLength(1));
      expect(
        (payloads.single['health_context']
            as Map)['workouts_last_7_days_minutes'],
        31,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pumpWidget(home());
      await tester.pumpAndSettle();
      expect(
        store.syncCalls,
        1,
        reason: 'Standalone home still owns its sync.',
      );
      expect(
        payloads,
        hasLength(1),
        reason:
            'Reopening home with the same health snapshot should reuse a cached AI greeting.',
      );
    },
  );

  testWidgets(
    'AccountScreen clears stale health snapshot immediately when partial permissions narrow further',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      var grantedPermissions = <String>['READ_SLEEP', 'READ_STEPS'];
      Completer<void>? readStarted;
      Completer<Map<String, dynamic>>? pendingRead;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': grantedPermissions.isNotEmpty,
                'granted_all': grantedPermissions.length >= 5,
                'granted_permissions': grantedPermissions,
              };
            }
            if (call.method == 'readRecentSummary') {
              final started = readStarted;
              if (started != null && !started.isCompleted) {
                started.complete();
              }
              final gate = pendingRead;
              if (gate != null) return gate.future;
              return <String, dynamic>{
                if (grantedPermissions.contains('READ_SLEEP'))
                  'sleep': {'total_minutes': 420},
                if (grantedPermissions.contains('READ_STEPS'))
                  'steps_today': 6000,
                'updated_at_ms': 1700001300000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      await signIn(prefs, apiKey: 'NARROW-PARTIAL-ACC');
      expect(await service.confirmCurrentAccountConsent(), isTrue);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AccountScreen(onLogout: () async {}, healthService: service),
        ),
      );
      await tester.pumpAndSettle();
      await openHealthAndWeather(tester);

      expect(find.text('部分授权'), findsOneWidget);
      expect(find.textContaining('睡眠 7 小时'), findsOneWidget);
      expect(find.textContaining('今日 6000 步'), findsOneWidget);

      // Narrow partial grant (revoke READ_SLEEP, keep READ_STEPS) while the
      // follow-up summary read is still in flight.
      grantedPermissions = ['READ_STEPS'];
      final narrowStarted = Completer<void>();
      final narrowRead = Completer<Map<String, dynamic>>();
      readStarted = narrowStarted;
      pendingRead = narrowRead;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(narrowStarted.isCompleted, isTrue);
      expect(find.text('部分授权'), findsOneWidget);
      expect(find.textContaining('睡眠 7 小时'), findsNothing);
      expect(find.textContaining('今日 6000 步'), findsNothing);
      expect(find.text('已开启部分读取权限，当前无已授权的新记录，可点击补充授权'), findsOneWidget);

      // Once fresh authorized metrics finish loading, only permitted metrics show.
      narrowRead.complete({
        'steps_today': 6100,
        'updated_at_ms': 1700001350000,
      });
      await tester.pumpAndSettle();

      expect(find.text('部分授权'), findsOneWidget);
      expect(find.textContaining('今日 6100 步'), findsOneWidget);
      expect(find.textContaining('睡眠 7 小时'), findsNothing);

      // Expanding partial permissions without revoking any existing grant keeps
      // already-authorized metrics visible while fresh data loads.
      grantedPermissions = ['READ_STEPS', 'READ_RESTING_HEART_RATE'];
      final widenStarted = Completer<void>();
      final widenRead = Completer<Map<String, dynamic>>();
      readStarted = widenStarted;
      pendingRead = widenRead;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(widenStarted.isCompleted, isTrue);
      expect(find.textContaining('今日 6100 步'), findsOneWidget);

      widenRead.complete({
        'steps_today': 6200,
        'resting_heart_rate_bpm': 58,
        'updated_at_ms': 1700001400000,
      });
      await tester.pumpAndSettle();

      expect(find.textContaining('今日 6200 步'), findsOneWidget);
      expect(find.textContaining('静息心率 58 bpm'), findsOneWidget);
    },
  );
}
