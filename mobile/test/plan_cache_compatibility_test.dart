import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/local_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const origin = 'https://api.test';
  const cacheKey = 'today_cached_plan_v1';
  final today = DateTime(2026, 7, 24, 18);
  const plan = WorkoutPlan(
    id: 'plan_1',
    title: '全身基础训练',
    goalSummary: '保持状态',
    coachMessage: '稳步完成',
    estimatedMinutes: 35,
    source: 'remote',
    exercises: [
      WorkoutExercise(
        slug: 'leg_press',
        name: '腿举',
        sets: 4,
        repsMin: 10,
        repsMax: 12,
        restSeconds: 90,
        loadKg: 60,
        cue: '控制下放',
      ),
    ],
  );
  String cacheJson({Object? limitation, bool tagged = true}) => jsonEncode({
    'day': '2026-07-24',
    if (tagged) 'limitation': limitation,
    'plan': plan.toJson(),
  });

  test(
    'legacy untagged cache reuses only when unset and keeps other state',
    () async {
      SharedPreferences.setMockInitialValues({
        cacheKey: cacheJson(tagged: false),
        'active_workout_session_v1': '{"session_id":"keep_sess"}',
        'workout_course_packs_v1': ['{"id":"keep_pack"}'],
        'workout_records_v1': ['{"id":"keep_rec"}'],
      });
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'plan_1');
      for (final unset in ['', '  ', '暂无', ' 暂无 ']) {
        await prefs.setString('profile_limitation', unset);
        expect((await store.loadTodayCachedPlan(now: today))?.id, 'plan_1');
      }
      // Same-day upgrade from <=1.0.34 after changing limitation must invalidate.
      await prefs.setString('profile_limitation', '膝盖');
      expect(await store.loadTodayCachedPlan(now: today), isNull);
      expect(
        prefs.getString('active_workout_session_v1'),
        contains('keep_sess'),
      );
      expect(prefs.getStringList('workout_course_packs_v1'), hasLength(1));
      expect(prefs.getStringList('workout_records_v1'), hasLength(1));
    },
  );

  test(
    'tagged cache normalizes limitation, tracks changes and rejects bad types',
    () async {
      SharedPreferences.setMockInitialValues({'profile_limitation': ' 膝盖 '});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      await store.saveTodayCachedPlan(plan, now: today);
      final raw =
          jsonDecode(prefs.getString(cacheKey)!) as Map<String, dynamic>;
      expect(raw['limitation'], '膝盖');
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'plan_1');
      await prefs.setString('profile_limitation', '膝盖');
      await prefs.setString(cacheKey, cacheJson(limitation: ' 膝盖 '));
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'plan_1');
      await prefs.setString('profile_limitation', '腰背');
      expect(await store.loadTodayCachedPlan(now: today), isNull);
      await store.saveProfile(UserProfile(limitation: '暂无'));
      for (final bad in [
        null,
        123,
        true,
        ['膝盖'],
        {'k': '膝盖'},
      ]) {
        await prefs.setString(cacheKey, cacheJson(limitation: bad));
        expect(await store.loadTodayCachedPlan(now: today), isNull);
      }
      await prefs.setString(cacheKey, cacheJson(limitation: '  '));
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'plan_1');
    },
  );

  test(
    'today cache fences account isolation and in-flight epoch switches',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      final a = await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'A',
      );
      await a.setString('profile_limitation', '膝盖');
      final rev = FitRelayStore.revision.value;
      final staleSave = store.saveTodayCachedPlan(plan, now: today);
      final b = await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'B',
      );
      await staleSave;
      expect(FitRelayStore.revision.value, rev);
      expect(
        prefs.getString(AccountIdentity.scopedKey(a.accountId!, cacheKey)),
        isNull,
      );
      expect(await store.loadTodayCachedPlan(now: today), isNull);
      await b.setString(cacheKey, cacheJson(tagged: false));
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'plan_1');
      final staleLoad = store.loadTodayCachedPlan(now: today);
      await AccountPreferences.signOut(prefs, clearCredentials: false);
      expect(await staleLoad, isNull);
    },
  );
}
