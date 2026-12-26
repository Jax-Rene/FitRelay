import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/health_connect_service.dart';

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
              };
            }
            if (call.method == 'requestPermissions') {
              return <String, dynamic>{
                'granted': nativeGranted,
                'granted_all': nativeGrantedAll,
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
      expect(await service.readRecentSummary(), isNull);
      expect(nativeReadCalls, 0);
      expect(await service.cachedSummary(), isNull);

      // Availability states other than available still report accurately.
      nativeStatusStr = 'update_required';
      final updateStatus = await service.getStatus();
      expect(
        updateStatus.availability,
        HealthConnectAvailability.updateRequired,
      );
      expect(updateStatus.granted, isFalse);
      nativeStatusStr = 'available';

      // Explicit authorization enables account A only.
      expect(await service.requestPermissions(), isTrue);
      expect(scopedA.getBool('health_connect_consent_v1'), isTrue);
      expect(prefs.containsKey('health_connect_consent_v1'), isFalse);

      final statusA = await service.getStatus();
      expect(statusA.granted, isTrue);
      expect(statusA.grantedAll, isTrue);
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
      expect(await service.readRecentSummary(), isNull);
      expect(nativeReadCalls, 1);
      expect(await service.cachedSummary(), isNull);

      // B explicitly opts in and reads independently without overwriting A.
      nativeSnapshot = {'steps_today': 3100, 'updated_at_ms': 1700000200000};
      expect(await service.requestPermissions(), isTrue);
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

      var nativeGranted = true;
      var nativeGrantedAll = true;
      var nativeReadCalls = 0;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': nativeGranted,
                'granted_all': nativeGrantedAll,
              };
            }
            if (call.method == 'requestPermissions') {
              return <String, dynamic>{
                'granted': nativeGranted,
                'granted_all': nativeGrantedAll,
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
      expect(await service.readRecentSummary(), isNull);
      expect(nativeReadCalls, 1);

      // Even if B later grants app-wide OS permissions, A does not silently
      // regain consent after its revocation was observed.
      await signOut(prefs);
      await signIn(prefs, apiKey: 'REV-KEY-B');
      nativeGranted = true;
      nativeGrantedAll = true;
      expect(await service.requestPermissions(), isTrue);

      await signOut(prefs);
      await signIn(prefs, apiKey: 'REV-KEY-A');
      expect((await service.getStatus()).granted, isFalse);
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
      expect(await service.requestPermissions(), isTrue);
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
    'guards stale async requestPermissions, getStatus, and cachedSummary across account switches',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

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
                'granted': true,
                'granted_all': true,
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

      // Stale requestPermissions for A completes after switching to B.
      final scopedA = await signIn(prefs, apiKey: 'RACE-A');
      final staleRequest = service.requestPermissions();
      await requestStarted.future;
      await signOut(prefs);
      final scopedB = await signIn(prefs, apiKey: 'RACE-B');
      requestGate.complete({'granted': true, 'granted_all': true});

      expect(await staleRequest, isFalse);
      expect(scopedB.getBool('health_connect_consent_v1'), isNull);
      expect((await service.getStatus()).granted, isFalse);

      // Also verify A did not get consent from the aborted request.
      await signOut(prefs);
      await signIn(prefs, apiKey: 'RACE-A');
      expect(scopedA.isStillActive(prefs), isFalse);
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
}
