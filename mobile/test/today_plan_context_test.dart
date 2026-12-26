import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/local_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const origin = 'https://api.test';
  final today = DateTime(2026, 7, 24, 18);

  WorkoutPlan plan(String id) => WorkoutPlan(
    id: id,
    title: '今日训练',
    goalSummary: '全身力量',
    coachMessage: '稳步推进',
    estimatedMinutes: 35,
    source: 'remote',
    exercises: const [
      WorkoutExercise(
        slug: 'lat_pulldown',
        name: '高位下拉',
        sets: 4,
        repsMin: 10,
        repsMax: 12,
        restSeconds: 90,
        loadKg: 40,
        cue: '沉肩发力',
      ),
    ],
  );

  CoachMemory mem(
    String id, {
    MemoryType type = MemoryType.constraint,
    String content = '左膝避免深蹲',
    String status = 'confirmed',
    int ts = 1000,
  }) => CoachMemory(
    id: id,
    type: type,
    content: content,
    source: 'user',
    confidence: 0.9,
    status: status,
    createdAtMs: ts,
    updatedAtMs: ts,
  );

  Future<void> seedWork(FitRelayStore store, WorkoutPlan p) async {
    await store.saveWorkoutAndDeriveStats(
      WorkoutRecord(
        id: 'rec_keep',
        completedAt: DateTime(2026, 7, 23, 19),
        durationSeconds: 1200,
        completedSets: 4,
        completedSetsByExercise: const {'lat_pulldown': 4},
      ),
    );
    await store.saveActiveSession(
      ActiveWorkoutSession(
        sessionId: 'sess_keep',
        plan: p,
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
  }

  Future<AccountPreferences> switchAccount(
    SharedPreferences prefs,
    FitRelayStore store,
    String key,
  ) async {
    await AccountPreferences.signOut(prefs, clearCredentials: false);
    final scoped = await AccountPreferences.activateForLogin(
      prefs,
      origin: origin,
      apiKey: key,
    );
    store.handleAccountSwitch();
    return scoped;
  }

  test(
    'saveProfile clears today cache on substantive environment changes only',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      await seedWork(store, plan('env_1'));
      await store.saveTodayCachedPlan(plan('env_1'), now: today);

      await store.saveProfile(
        UserProfile(heightCm: 180, weightKg: 76, defaultEnvironment: ' 商业健身房 '),
      );
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'env_1');

      await store.saveProfile(
        UserProfile(weightKg: 76, defaultEnvironment: '居家训练'),
      );
      expect(prefs.containsKey('today_cached_plan_v1'), isFalse);
      expect(await store.loadTodayCachedPlan(now: today), isNull);

      await store.saveTodayCachedPlan(plan('env_2'), now: today);
      await store.saveProfile(
        UserProfile(weightKg: 77, defaultEnvironment: ' 居家训练 '),
      );
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'env_2');

      await store.saveProfile(
        UserProfile(weightKg: 77, defaultEnvironment: ''),
      );
      expect(await store.loadTodayCachedPlan(now: today), isNull);
      expect((await store.loadRecords()).single.id, 'rec_keep');
      expect((await store.loadActiveSession())?.sessionId, 'sess_keep');
    },
  );

  test(
    'confirmed constraint set changes invalidate only same-account today cache',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final store = FitRelayStore();
      await switchAccount(prefs, store, 'CTX-A');
      await seedWork(store, plan('a_1'));
      await store.saveTodayCachedPlan(plan('a_1'), now: today);
      await switchAccount(prefs, store, 'CTX-B');
      await store.saveTodayCachedPlan(plan('b_1'), now: today);
      final scopedA = await switchAccount(prefs, store, 'CTX-A');

      // Non-constraint, unconfirmed, and blank entries keep cache intact.
      await store.saveMemory(
        mem('p1', type: MemoryType.preference, content: '喜欢哑铃'),
      );
      await store.saveMemory(
        mem('t1', type: MemoryType.communication, content: '简洁直接'),
      );
      await store.saveMemory(mem('u1', status: 'pending', content: '右肩不适'));
      await store.saveMemory(mem('b1', content: '   '));
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'a_1');

      // Create, same-content rewrite, modify, confirm, convert out/in, delete.
      await store.saveMemory(mem('c1', content: '左膝避免深蹲'));
      expect(scopedA.containsKey('today_cached_plan_v1'), isFalse);
      expect(await store.loadTodayCachedPlan(now: today), isNull);

      await store.saveTodayCachedPlan(plan('a_2'), now: today);
      expect(
        scopedA.getString('today_cached_plan_v1'),
        isNot(contains('左膝避免深蹲')),
      );
      await store.saveMemory(mem('c1', content: ' 左膝避免深蹲 ', ts: 2000));
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'a_2');
      await store.saveMemory(mem('c1', content: '左膝避免深蹲和跳跃', ts: 3000));
      expect(await store.loadTodayCachedPlan(now: today), isNull);

      await store.saveTodayCachedPlan(plan('a_3'), now: today);
      await store.saveMemory(
        mem('u1', status: 'confirmed', content: '右肩不适', ts: 4000),
      );
      expect(await store.loadTodayCachedPlan(now: today), isNull);

      await store.saveTodayCachedPlan(plan('a_4'), now: today);
      await store.saveMemory(
        mem('u1', type: MemoryType.preference, content: '右肩不适', ts: 5000),
      );
      expect(await store.loadTodayCachedPlan(now: today), isNull);

      await store.saveTodayCachedPlan(plan('a_5'), now: today);
      await store.saveMemory(
        mem('p1', type: MemoryType.constraint, content: '避开杠铃深蹲', ts: 6000),
      );
      expect(await store.loadTodayCachedPlan(now: today), isNull);

      await store.saveTodayCachedPlan(plan('a_6'), now: today);
      await store.deleteMemory('t1');
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'a_6');
      await store.deleteMemory('p1');
      expect(await store.loadTodayCachedPlan(now: today), isNull);

      // Remote merge skips identical/non-constraint/unconfirmed and clears on real changes.
      await store.saveTodayCachedPlan(plan('a_7'), now: today);
      await store.mergeMemoriesFromServer([
        mem('c1', content: ' 左膝避免深蹲和跳跃 ', ts: 9000),
        mem('r_pref', type: MemoryType.preference, content: '早起练', ts: 9000),
        mem('r_pend', status: 'pending', content: '腰部发紧', ts: 9000),
      ]);
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'a_7');

      await store.mergeMemoriesFromServer([
        mem('c1', content: '左膝避免深蹲和跳跃', ts: 9000),
        mem('r_new', content: '避免过顶推举', ts: 9100),
      ]);
      expect(await store.loadTodayCachedPlan(now: today), isNull);
      await store.saveTodayCachedPlan(plan('a_8'), now: today);
      await store.mergeMemoriesFromServer([
        mem('r_new', status: 'pending', content: '避免过顶推举', ts: 9200),
      ]);
      expect(await store.loadTodayCachedPlan(now: today), isNull);
      expect((await store.loadRecords()).single.id, 'rec_keep');
      expect((await store.loadActiveSession())?.sessionId, 'sess_keep');

      await switchAccount(prefs, store, 'CTX-B');
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'b_1');
    },
  );

  test(
    'loadTodayCachedPlan validates legacy cache against environment and constraints',
    () async {
      final legacyRaw = jsonEncode({
        'day': '2026-07-24',
        'limitation': '暂无',
        'plan': plan('legacy').toJson(),
      });
      SharedPreferences.setMockInitialValues({
        'today_cached_plan_v1': legacyRaw,
      });
      final store = FitRelayStore();
      expect((await store.loadTodayCachedPlan(now: today))?.id, 'legacy');

      SharedPreferences.setMockInitialValues({
        'today_cached_plan_v1': legacyRaw,
        'profile_environment': '居家训练',
      });
      expect(await store.loadTodayCachedPlan(now: today), isNull);

      SharedPreferences.setMockInitialValues({
        'today_cached_plan_v1': legacyRaw,
        'coach_memories_v1': [jsonEncode(mem('m1').toJson())],
      });
      expect(await store.loadTodayCachedPlan(now: today), isNull);
    },
  );
}
