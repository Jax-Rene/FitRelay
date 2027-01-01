import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/app.dart';
import 'package:suilian_ai/models/coach_chat.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/credential_store.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/health_connect_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/training_remote_sync.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();


  const testOrigin = 'http://api.test';
  const healthChannel = MethodChannel('ai.suilian.suilian_ai/health_connect');

  WorkoutRecord buildSampleRecord({
    required String id,
    required DateTime completedAt,
    required String note,
  }) {
    final ts = completedAt.millisecondsSinceEpoch;
    return WorkoutRecord(
      id: id,
      completedAt: completedAt,
      durationSeconds: 1200,
      completedSets: 2,
      completedSetsByExercise: const {'leg_press': 2},
      planTitle: '腿部基础',
      selfNote: note,
      setLogs: [
        CompletedSetLog(
          exerciseSlug: 'leg_press',
          exerciseName: '腿举',
          setIndex: 1,
          loadKg: 80,
          reps: 10,
          completedAtMs: ts - 60000,
          effort: SetEffort.good,
          note: note,
        ),
        CompletedSetLog(
          exerciseSlug: 'leg_press',
          exerciseName: '腿举',
          setIndex: 2,
          loadKg: 85,
          reps: 10,
          completedAtMs: ts,
          effort: SetEffort.good,
        ),
      ],
    );
  }

  Future<void> signOutAccount(
    SharedPreferences prefs,
    FitRelayStore store,
  ) async {
    await AccountPreferences.signOut(prefs);
    store.handleAccountSwitch();
  }

  Future<AccountPreferences> signInAccount(
    SharedPreferences prefs,
    FitRelayStore store, {
    required String apiKey,
    String origin = testOrigin,
  }) async {
    await CredentialStore.instance.saveToken(
      prefs,
      token: 'tok_$apiKey',
      origin: origin,
    );
    await prefs.setBool('local_session_active', true);
    final scoped = await AccountPreferences.activateForLogin(
      prefs,
      origin: origin,
      apiKey: apiKey,
    );
    store.handleAccountSwitch();
    return scoped;
  }

  test('derives stable opaque account IDs without exposing raw API keys', () {
    final idA1 = AccountIdentity.deriveId(
      origin: 'https://FitRelay.Example.com/',
      apiKey: 'SECRET-KEY-ALPHA',
    );
    final idA2 = AccountIdentity.deriveId(
      origin: 'https://fitrelay.example.com',
      apiKey: '  SECRET-KEY-ALPHA  ',
    );
    final idB = AccountIdentity.deriveId(
      origin: 'https://fitrelay.example.com',
      apiKey: 'SECRET-KEY-BETA',
    );
    final idOtherOrigin = AccountIdentity.deriveId(
      origin: 'https://staging.example.com',
      apiKey: 'SECRET-KEY-ALPHA',
    );

    expect(idA1, equals(idA2));
    expect(idA1, isNot(equals(idB)));
    expect(idA1, isNot(equals(idOtherOrigin)));
    expect(idA1.length, 64);
    expect(idA1, isNot(contains('SECRET-KEY-ALPHA')));
    expect(
      AccountIdentity.scopedKey(idA1, 'profile_note'),
      isNot(contains('SECRET-KEY-ALPHA')),
    );
  });

  test(
    'A logout -> B fresh profile and zero history with no leaked prefs -> A restored',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      const healthService = MethodChannelHealthConnectService();
      final envService = LiveEnvironmentService();

      var nativeHealthReads = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': true,
                'granted_all': true,
              };
            }
            if (call.method == 'requestPermissions') {
              return <String, dynamic>{
                'granted': true,
                'granted_all': true,
              };
            }
            if (call.method == 'readRecentSummary') {
              nativeHealthReads++;
              return <String, dynamic>{
                'sleep': {'total_minutes': 430},
                'steps_today': 8800,
                'updated_at_ms': 1700000000000,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      // Sign in as A and populate all account-scoped domains plus global prefs.
      final scopedA = await signInAccount(prefs, store, apiKey: 'KEY-ALPHA-1');
      await scopedA.setBool('onboarding_completed', true);
      await store.saveProfile(
        UserProfile(
          sex: '女',
          heightCm: 168,
          weightKg: 84,
          experience: '比较熟悉',
          limitation: '膝盖',
          defaultEnvironment: '居家训练',
          spokenIntroduction: 'QAProfile26',
        ),
      );
      final now = DateTime(2026, 7, 24, 18);
      final recordA = buildSampleRecord(
        id: 'rec_a_1',
        completedAt: now,
        note: 'A的训练备注',
      );
      await store.saveWorkoutAndDeriveStats(recordA);
      await store.saveMemory(
        CoachMemory(
          id: 'mem_a_1',
          type: MemoryType.constraint,
          content: '左膝避免深蹲到底',
          source: 'user',
          confidence: 1.0,
          status: 'confirmed',
          createdAtMs: now.millisecondsSinceEpoch,
          updatedAtMs: now.millisecondsSinceEpoch,
        ),
      );
      await store.saveChatMessages([
        CoachChatMessage(
          id: 'chat_a_1',
          role: 'user',
          content: '今天腿举感觉不错',
          createdAtMs: now.millisecondsSinceEpoch,
        ),
      ]);
      await store.saveActiveSession(
        ActiveWorkoutSession(
          sessionId: 'sess_a_1',
          plan: fallbackPlan(45),
          startedAtMs: now.millisecondsSinceEpoch,
          currentExerciseIndex: 1,
          perExerciseSetIndex: const {0: 2},
          perExerciseLoadKg: const {0: 85.0},
          perExerciseReps: const {0: 10},
          perExerciseRestSeconds: const {0: 90},
          completedSetLogs: recordA.setLogs,
          skippedExerciseIndices: const [],
          updatedAtMs: now.millisecondsSinceEpoch,
        ),
      );
      await store.saveTodayCachedPlan(fallbackPlan(45), now: now);
      await store.saveCachedCoachGreeting('k_today', {
        'greeting': 'A的专属问候',
      });
      await store.setDislikedExercise('burpee', true);
      await store.saveWeatherSyncEnabled(true);
      await scopedA.setString('environment_location', '上海市 · 徐汇区');
      await scopedA.setString('environment_weather', '多云 28°');
      await scopedA.setInt('environment_humidity', 64);
      await scopedA.setInt(
        'environment_updated_at_ms',
        now.millisecondsSinceEpoch,
      );
      // Managed account A must explicitly opt in before reading Health Connect,
      // even when OS app-wide permissions are already granted.
      final initialHealthStatusA = await healthService.getStatus();
      expect(initialHealthStatusA.isAvailable, isTrue);
      expect(initialHealthStatusA.granted, isFalse);
      expect(await healthService.readRecentSummary(), isNull);
      expect(nativeHealthReads, 0);

      expect((await healthService.getStatus()).needsAccountConsent, isTrue);
      expect(await healthService.requestPermissions(), isFalse);
      expect(await healthService.confirmCurrentAccountConsent(), isTrue);
      final consentedHealthStatusA = await healthService.getStatus();
      expect(consentedHealthStatusA.granted, isTrue);
      final healthA = await healthService.readRecentSummary();
      expect(healthA?.stepsToday, 8800);
      expect(nativeHealthReads, 1);

      // Global device settings must remain shared across accounts.
      await store.saveRestTickSoundEnabled(false);
      await store.savePromptedUpdateCode(202607);

      // Logout A and verify signed-out reads are empty and writes no-op.
      await signOutAccount(prefs, store);
      expect((await store.loadRecords()), isEmpty);
      expect((await store.loadProfile()).spokenIntroduction, isNull);
      expect(await healthService.cachedSummary(), isNull);
      expect(await envService.cached(), isNull);
      await store.saveProfile(UserProfile(spokenIntroduction: 'ShouldNotWrite'));

      // Sign in as B: must see completely fresh state with zero leaked prefs.
      final scopedB = await signInAccount(prefs, store, apiKey: 'KEY-BETA-2');
      expect(scopedB.getBool('onboarding_completed') ?? false, isFalse);

      final profileB = await store.loadProfile();
      expect(profileB.spokenIntroduction, isNull);
      expect(profileB.weightKg, 70);
      expect(profileB.limitation, '暂无');
      expect(await store.loadRecords(), isEmpty);
      expect(await store.loadCapabilities(), isEmpty);
      expect(await store.loadMuscleStates(), isEmpty);
      expect(await store.loadMemories(), isEmpty);
      expect(await store.loadChatMessages(), isEmpty);
      expect(await store.loadExercisePresets(), isEmpty);
      expect((await store.loadExercisePreferences()).dislikedSlugs, isEmpty);
      expect(await store.loadActiveSession(), isNull);
      expect(await store.loadTodayCachedPlan(now: now), isNull);
      expect(await store.loadCachedCoachGreeting('k_today'), isNull);
      expect(await store.loadWeatherSyncEnabled(), isFalse);
      expect(await envService.cached(), isNull);
      final healthStatusB = await healthService.getStatus();
      expect(healthStatusB.isAvailable, isTrue);
      expect(healthStatusB.granted, isFalse);
      expect(healthStatusB.grantedAll, isFalse);
      expect(await healthService.readRecentSummary(), isNull);
      expect(nativeHealthReads, 1);
      expect(await healthService.cachedSummary(), isNull);

      // No unprefixed account keys and no raw API keys inside account keys.
      expect(prefs.containsKey('health_connect_consent_v1'), isFalse);
      for (final key in AccountPreferences.accountScopedKeys) {
        expect(prefs.containsKey(key), isFalse, reason: 'leaked unprefixed $key');
      }
      for (final key in prefs.getKeys()) {
        if (key == 'saved_api_key' || key == 'access_token') continue;
        expect(key, isNot(contains('KEY-ALPHA-1')));
        expect(key, isNot(contains('KEY-BETA-2')));
      }

      // Global device settings are preserved for B.
      expect(await store.loadRestTickSoundEnabled(), isFalse);
      expect(await store.loadPromptedUpdateCode(), 202607);

      // B writes its own profile and completes onboarding.
      await scopedB.setBool('onboarding_completed', true);
      await store.saveProfile(
        UserProfile(weightKg: 61, spokenIntroduction: 'ProfileB'),
      );

      // B logs out and A returns: A's local history, profile, memories, caches,
      // and pending dirty flags are all restored intact.
      await signOutAccount(prefs, store);
      final restoredA = await signInAccount(
        prefs,
        store,
        apiKey: 'KEY-ALPHA-1',
      );
      expect(restoredA.getBool('onboarding_completed'), isTrue);

      final profileA = await store.loadProfile();
      expect(profileA.spokenIntroduction, 'QAProfile26');
      expect(profileA.weightKg, 84);
      expect(profileA.limitation, '膝盖');

      final recordsA = await store.loadRecords();
      expect(recordsA.length, 1);
      expect(recordsA.first.id, 'rec_a_1');
      expect(recordsA.first.selfNote, 'A的训练备注');
      expect((await store.loadCapabilities())['leg_press']?.lastLoadKg, 85);
      expect(await store.loadMuscleStates(), isNotEmpty);
      expect((await store.loadMemories()).map((m) => m.content), [
        '左膝避免深蹲到底',
      ]);
      expect((await store.loadChatMessages()).map((m) => m.content), [
        '今天腿举感觉不错',
      ]);
      expect((await store.loadExercisePresets())['leg_press']?.loadKg, 85);
      expect(
        restoredA.getStringList('dirty_exercise_presets_v1'),
        contains('leg_press'),
      );
      expect(
        restoredA.getStringList('dirty_coach_memories_v1'),
        contains('mem_a_1'),
      );
      expect((await store.loadActiveSession())?.sessionId, 'sess_a_1');
      expect(await store.loadTodayCachedPlan(now: now), isNotNull);
      expect(
        (await store.loadCachedCoachGreeting('k_today'))?['greeting'],
        'A的专属问候',
      );
      expect(
        (await store.loadExercisePreferences()).dislikedSlugs,
        contains('burpee'),
      );
      expect(await store.loadWeatherSyncEnabled(), isTrue);
      expect((await envService.cached())?.locationLabel, '上海市 · 徐汇区');
      expect((await healthService.getStatus()).granted, isTrue);
      expect((await healthService.cachedSummary())?.stepsToday, 8800);
    },
  );

  test(
    'switching accounts or signing out mid-sync aborts stale pushes, writes, timers, and health cache',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final remote = _ControllableRemoteSync();
      final store = FitRelayStore(remoteSync: remote);
      const healthService = MethodChannelHealthConnectService();

      // Signed-out sync is safely canceled without touching remote.
      await AccountPreferences.signOut(prefs);
      expect(await store.syncWithRemote(), isFalse);
      expect(await store.syncCoachDataWithRemote(), isFalse);
      expect(remote.upsertedPresetSlugs, isEmpty);
      expect(remote.fetchPresetsCalls, 0);

      // Sign in as A, create two dirty presets and a dirty memory offline.
      await signInAccount(prefs, store, apiKey: 'SYNC-A');
      store.attachRemoteSync(null);
      await store.saveExercisePreset(slug: 'leg_press', loadKg: 90);
      await store.saveExercisePreset(slug: 'bench_press', loadKg: 60);
      await store.saveMemory(
        CoachMemory(
          id: 'mem_sync_a',
          type: MemoryType.preference,
          content: 'A的离线记忆',
          source: 'user',
          confidence: 1.0,
          status: 'confirmed',
          createdAtMs: 1000,
          updatedAtMs: 1000,
        ),
      );

      // Attach controllable remote that pauses on first preset upsert.
      store.attachRemoteSync(remote);
      final firstPushGate = Completer<void>();
      remote.onUpsertPresetGate = firstPushGate;
      remote.serverPresets = {
        'squat': ExerciseTrainingPreset(
          exerciseSlug: 'squat',
          loadKg: 140,
          sets: 5,
          updatedAtMs: 2000,
        ),
      };
      remote.serverMemories = [
        CoachMemory(
          id: 'remote_mem_a',
          type: MemoryType.habit,
          content: 'A的云端记忆',
          source: 'chat',
          confidence: 0.9,
          status: 'confirmed',
          createdAtMs: 2000,
          updatedAtMs: 2000,
        ),
      ];

      final staleSyncFuture = store.syncWithRemote();
      await remote.firstUpsertStarted.future;
      expect(store.isSyncing, isTrue);

      // Switch from A to B while A's sync is still in flight!
      await signOutAccount(prefs, store);
      expect(store.isSyncing, isFalse);
      await signInAccount(prefs, store, apiKey: 'SYNC-B');

      // Release A's paused request now that B is active.
      firstPushGate.complete();
      final staleResult = await staleSyncFuture;
      expect(staleResult, isFalse);

      // A's second dirty preset and A's memory must NOT have been pushed to B.
      expect(remote.upsertedPresetSlugs.length, 1);
      expect(remote.upsertedMemoryIds, isEmpty);
      // A's server presets/memories must NOT have been written into B.
      expect(await store.loadExercisePresets(), isEmpty);
      expect(await store.loadMemories(), isEmpty);

      // B's own sync is NOT blocked by A's completed stale sync.
      remote.onUpsertPresetGate = null;
      remote.serverPresets = {
        'lat_pulldown': ExerciseTrainingPreset(
          exerciseSlug: 'lat_pulldown',
          loadKg: 45,
          sets: 3,
          updatedAtMs: 3000,
        ),
      };
      remote.serverMemories = const [];
      expect(await store.syncWithRemote(), isTrue);
      expect((await store.loadExercisePresets()).keys, ['lat_pulldown']);

      // Pending preset debounce timer is canceled on switch and never pushes A to B.
      await signOutAccount(prefs, store);
      await signInAccount(prefs, store, apiKey: 'SYNC-A');
      final upsertsBeforeTimer = remote.upsertedPresetSlugs.length;
      await store.saveExercisePreset(slug: 'deadlift', loadKg: 110);
      await signOutAccount(prefs, store);
      await signInAccount(prefs, store, apiKey: 'SYNC-B');
      await store.flushPendingPresetSyncs();
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(remote.upsertedPresetSlugs.length, upsertsBeforeTimer);
      expect((await store.loadExercisePresets()).containsKey('deadlift'), isFalse);

      // In-flight Health Connect read during switch must not write into B.
      final healthReadStarted = Completer<void>();
      final healthGate = Completer<Map<String, dynamic>>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': true,
                'granted_all': true,
              };
            }
            if (call.method == 'requestPermissions') {
              return <String, dynamic>{'granted': true, 'granted_all': true};
            }
            if (call.method == 'readRecentSummary') {
              if (!healthReadStarted.isCompleted) {
                healthReadStarted.complete();
              }
              return healthGate.future;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );
      await signOutAccount(prefs, store);
      await signInAccount(prefs, store, apiKey: 'SYNC-A');
      expect((await healthService.getStatus()).needsAccountConsent, isTrue);
      expect(await healthService.requestPermissions(), isFalse);
      expect(await healthService.confirmCurrentAccountConsent(), isTrue);
      final staleHealthRead = healthService.readRecentSummary();
      await healthReadStarted.future;
      await signOutAccount(prefs, store);
      await signInAccount(prefs, store, apiKey: 'SYNC-B');
      healthGate.complete({
        'steps_today': 9999,
        'updated_at_ms': 1700000005000,
      });
      expect(await staleHealthRead, isNull);
      expect(await healthService.cachedSummary(), isNull);
    },
  );

  test(
    'legacy active upgrade migrates A safely and isolates subsequent B',
    () async {
      final now = DateTime(2026, 7, 20, 19);
      final legacyRecord = buildSampleRecord(
        id: 'legacy_rec_1',
        completedAt: now,
        note: '老版本训练记录',
      );
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'saved_api_key': 'LEGACY-ACTIVE-A',
        'access_token': 'legacy-tok-a',
        'access_token_origin': testOrigin,
        'onboarding_completed': true,
        'profile_weight_kg': 86,
        'profile_note': 'LegacyActiveProfile',
        'workout_records_v1': [jsonEncode(legacyRecord.toJson())],
        'health_connect_summary_v1': jsonEncode(
          const HealthSnapshot(stepsToday: 6500, updatedAtMs: 1000).toJson(),
        ),
        'environment_location': '杭州市 · 西湖区',
        'environment_weather': '晴 26°',
        'environment_humidity': 55,
        'environment_updated_at_ms': now.millisecondsSinceEpoch,
        'rest_tick_sound_enabled_v1': false,
      });

      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      const healthService = MethodChannelHealthConnectService();
      final envService = LiveEnvironmentService();

      var legacyHealthReads = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(healthChannel, (call) async {
            if (call.method == 'getStatus') {
              return <String, dynamic>{
                'status': 'available',
                'granted': true,
                'granted_all': true,
              };
            }
            if (call.method == 'requestPermissions') {
              return <String, dynamic>{'granted': true, 'granted_all': true};
            }
            if (call.method == 'readRecentSummary') {
              legacyHealthReads++;
              return <String, dynamic>{
                'steps_today': 6500,
                'updated_at_ms': 1500,
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(healthChannel, null),
      );

      final restored = await AccountPreferences.restoreSession(
        prefs,
        defaultOrigin: testOrigin,
      );
      expect(restored.isScoped, isTrue);
      expect(restored.getBool('onboarding_completed'), isTrue);
      expect((await store.loadProfile()).spokenIntroduction, 'LegacyActiveProfile');
      expect((await store.loadProfile()).weightKg, 86);
      expect((await store.loadRecords()).single.id, 'legacy_rec_1');
      // Upgraded users must opt in once to Health Connect without losing
      // existing workout history.
      final upgradedStatus = await healthService.getStatus();
      expect(upgradedStatus.isAvailable, isTrue);
      expect(upgradedStatus.granted, isFalse);
      expect(await healthService.readRecentSummary(), isNull);
      expect(legacyHealthReads, 0);
      expect(await healthService.cachedSummary(), isNull);
      expect((await healthService.getStatus()).needsAccountConsent, isTrue);
      expect(await healthService.requestPermissions(), isFalse);
      expect(await healthService.confirmCurrentAccountConsent(), isTrue);
      expect((await healthService.readRecentSummary())?.stepsToday, 6500);
      expect((await healthService.cachedSummary())?.stepsToday, 6500);
      // Migration preserves a historical cache without enabling weather.
      expect(restored.getString('environment_location'), '杭州市 · 西湖区');
      expect(await store.loadWeatherSyncEnabled(), isFalse);
      expect(await envService.cached(), isNull);
      expect(await store.saveWeatherSyncEnabled(true), isTrue);
      expect((await envService.cached())?.locationLabel, '杭州市 · 西湖区');
      expect(await store.loadRestTickSoundEnabled(), isFalse);

      // Legacy unprefixed keys and plaintext credentials were migrated and removed.
      expect(prefs.containsKey('onboarding_completed'), isFalse);
      expect(prefs.containsKey('workout_records_v1'), isFalse);
      expect(prefs.containsKey('profile_note'), isFalse);
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString('saved_api_key'), isNull);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNotEmpty);
      final migratedCred = await CredentialStore.instance.readToken(
        prefs,
        expectedOrigin: testOrigin,
      );
      expect(migratedCred.hasToken, isTrue);
      expect(migratedCred.token, 'legacy-tok-a');

      // Simulated app restart continues transparently using secure storage.
      final restarted = await AccountPreferences.restoreSession(
        prefs,
        defaultOrigin: testOrigin,
      );
      expect(restarted.isScoped, isTrue);
      expect(restarted.accountId, restored.accountId);
      expect((await store.loadRecords()).single.id, 'legacy_rec_1');

      // Switching to B leaves B completely fresh.
      await signOutAccount(prefs, store);
      final scopedB = await signInAccount(prefs, store, apiKey: 'NEW-USER-B');
      expect(scopedB.getBool('onboarding_completed') ?? false, isFalse);
      expect((await store.loadProfile()).spokenIntroduction, isNull);
      expect(await store.loadRecords(), isEmpty);
      expect(await healthService.cachedSummary(), isNull);
      expect(await envService.cached(), isNull);

      // Returning to A preserves the migrated legacy data.
      await signOutAccount(prefs, store);
      final returnedA = await signInAccount(
        prefs,
        store,
        apiKey: 'LEGACY-ACTIVE-A',
      );
      expect(returnedA.getBool('onboarding_completed'), isTrue);
      expect((await store.loadProfile()).spokenIntroduction, 'LegacyActiveProfile');
      expect((await store.loadRecords()).single.id, 'legacy_rec_1');
    },
  );

  test(
    'legacy orphaned signed-out data is quarantined without losing or reassigning it',
    () async {
      final now = DateTime(2026, 7, 19, 10);
      final orphanRecord = buildSampleRecord(
        id: 'orphan_rec_1',
        completedAt: now,
        note: '旧版退出遗留记录',
      );
      SharedPreferences.setMockInitialValues({
        'local_session_active': false,
        'onboarding_completed': true,
        'profile_weight_kg': 91,
        'profile_note': 'QAProfile26',
        'workout_records_v1': [jsonEncode(orphanRecord.toJson())],
        'health_connect_summary_v1': jsonEncode(
          const HealthSnapshot(stepsToday: 7200, updatedAtMs: 2000).toJson(),
        ),
      });

      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      const healthService = MethodChannelHealthConnectService();

      final restored = await AccountPreferences.restoreSession(
        prefs,
        defaultOrigin: testOrigin,
      );
      expect(restored.isSignedOut, isTrue);

      // Unprefixed keys removed and safely archived under legacy_unowned_v1__.
      expect(prefs.containsKey('onboarding_completed'), isFalse);
      expect(prefs.containsKey('profile_note'), isFalse);
      expect(prefs.containsKey('workout_records_v1'), isFalse);
      expect(prefs.getBool(AccountIdentity.legacyUnownedArchivedPrefKey), isTrue);
      expect(
        prefs.getString(AccountIdentity.legacyUnownedKey('profile_note')),
        'QAProfile26',
      );
      expect(
        prefs.getStringList(
          AccountIdentity.legacyUnownedKey('workout_records_v1'),
        ),
        hasLength(1),
      );

      // A new sign-in (B) must NOT inherit the unowned legacy history.
      final scopedB = await signInAccount(prefs, store, apiKey: 'FRESH-B');
      expect(scopedB.getBool('onboarding_completed') ?? false, isFalse);
      expect((await store.loadProfile()).spokenIntroduction, isNull);
      expect((await store.loadProfile()).weightKg, 70);
      expect(await store.loadRecords(), isEmpty);
      expect(await healthService.cachedSummary(), isNull);

      // Archived unowned data remains preserved (never destructively deleted).
      expect(
        prefs.getString(AccountIdentity.legacyUnownedKey('profile_note')),
        'QAProfile26',
      );
      expect(
        prefs.getStringList(
          AccountIdentity.legacyUnownedKey('workout_records_v1'),
        ),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'SuilianApp routes A to MainTabShell, B to OnboardingScreen, and restores A on return',
    (tester) async {
      final now = DateTime(2026, 7, 24, 15);
      final recA = buildSampleRecord(
        id: 'app_rec_a',
        completedAt: now,
        note: 'QAProfile26记录',
      );
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        'saved_api_key': 'KEY-USER-A',
        'access_token': 'token-user-a',
        'access_token_origin': testOrigin,
        'onboarding_completed': true,
        'profile_note': 'QAProfile26',
        'workout_records_v1': [jsonEncode(recA.toJson())],
      });

      final mockHttp = MockClient((request) async {
        if (request.url.path == '/v1/installations') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final code = body['invite_code'] as String?;
          if (code == 'KEY-USER-A' || code == 'KEY-USER-B') {
            return http.Response(
              jsonEncode({
                'installation_id': 'ins_$code',
                'access_token': 'tok_$code',
              }),
              201,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
        }
        return http.Response('{}', 404);
      });

      // 1. Upgraded active user A skips login and onboarding.
      await tester.pumpWidget(
        SuilianApp(
          key: const ValueKey('boot_a'),
          apiClient: ApiClient(client: mockHttp, baseUrl: testOrigin),
          autoCheckUpdate: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('api_key_input')), findsNothing);
      expect(find.text('欢迎来到 Fitrelay'), findsNothing);

      // 2. User A logs out, then B logs in -> B lands on OnboardingScreen.
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString('saved_api_key'), isNull);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNotEmpty);

      await AccountPreferences.signOut(prefs);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNull);

      await tester.pumpWidget(
        SuilianApp(
          key: const ValueKey('boot_b'),
          apiClient: ApiClient(client: mockHttp, baseUrl: testOrigin),
          autoCheckUpdate: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('api_key_input')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('api_key_input')),
        'KEY-USER-B',
      );
      await tester.tap(find.byKey(const Key('login_submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('欢迎来到 Fitrelay'), findsOneWidget);

      final store = FitRelayStore();
      expect(await store.loadRecords(), isEmpty);
      expect((await store.loadProfile()).spokenIntroduction, isNull);

      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString('saved_api_key'), isNull);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNotEmpty);

      // 3. User B logs out, A logs back in -> A skips onboarding and recovers data.
      await AccountPreferences.signOut(prefs);

      await tester.pumpWidget(
        SuilianApp(
          key: const ValueKey('boot_a_return'),
          apiClient: ApiClient(client: mockHttp, baseUrl: testOrigin),
          autoCheckUpdate: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await tester.enterText(
        find.byKey(const Key('api_key_input')),
        'KEY-USER-A',
      );
      await tester.tap(find.byKey(const Key('login_submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('欢迎来到 Fitrelay'), findsNothing);
      expect(find.byKey(const Key('api_key_input')), findsNothing);
      expect((await store.loadRecords()).single.id, 'app_rec_a');
      expect((await store.loadProfile()).spokenIntroduction, 'QAProfile26');
      expect(prefs.getString('access_token'), isNull);
      expect(prefs.getString('saved_api_key'), isNull);
      expect(prefs.getString(CredentialStore.prefKeyTokenRef), isNotEmpty);
    },
  );
}

class _ControllableRemoteSync implements TrainingRemoteSync, CoachRemoteSync {
  final List<String> upsertedPresetSlugs = [];
  final List<String> upsertedMemoryIds = [];
  int fetchPresetsCalls = 0;

  Completer<void>? onUpsertPresetGate;
  final Completer<void> firstUpsertStarted = Completer<void>();

  Map<String, ExerciseTrainingPreset> serverPresets = const {};
  List<CoachMemory> serverMemories = const [];
  List<CoachChatMessage> serverMessages = const [];

  @override
  Future<List<WorkoutCoursePack>> fetchCoursePacks() async => const [];

  @override
  Future<WorkoutCoursePack> upsertCoursePack(WorkoutCoursePack pack) async =>
      pack;

  @override
  Future<WorkoutCoursePack?> patchCoursePack(
    String id, {
    String? name,
    bool recordUse = false,
  }) async => null;

  @override
  Future<void> deleteCoursePack(String id) async {}

  @override
  Future<Map<String, ExerciseTrainingPreset>> fetchExercisePresets() async {
    fetchPresetsCalls++;
    return Map<String, ExerciseTrainingPreset>.from(serverPresets);
  }

  @override
  Future<ExerciseTrainingPreset?> upsertExercisePreset(
    String slug, {
    double? loadKg,
    int? sets,
    int? restSeconds,
    bool clearLoadKg = false,
    bool clearSets = false,
    bool clearRestSeconds = false,
    int? updatedAtMs,
  }) async {
    upsertedPresetSlugs.add(slug);
    if (!firstUpsertStarted.isCompleted) {
      firstUpsertStarted.complete();
    }
    final gate = onUpsertPresetGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    return ExerciseTrainingPreset(
      exerciseSlug: slug,
      loadKg: loadKg,
      sets: sets,
      restSeconds: restSeconds,
      updatedAtMs: updatedAtMs ?? 0,
    );
  }

  @override
  Future<void> deleteExercisePreset(String slug) async {}

  @override
  Future<({List<CoachChatMessage> messages, List<CoachMemory> memories})>
  fetchCoachChat({int limit = 60}) async =>
      (messages: serverMessages, memories: serverMemories);

  @override
  Future<KimoChatTurnResult> sendCoachChat({
    required String message,
    required String clientMessageId,
    Map<String, dynamic>? context,
    List<CoachMemory> clientMemories = const [],
  }) async => buildLocalKimoChatReply(
    message: message,
    clientMessageId: clientMessageId,
    existingMemories: clientMemories,
  );

  @override
  Future<void> clearCoachChat() async {}

  @override
  Future<List<CoachMemory>> fetchCoachMemories() async => serverMemories;

  @override
  Future<CoachMemory> upsertCoachMemory(CoachMemory memory) async {
    upsertedMemoryIds.add(memory.id);
    return memory;
  }

  @override
  Future<void> deleteCoachMemory(String id) async {}
}
