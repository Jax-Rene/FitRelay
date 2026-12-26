import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/checkin_parser.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';

http.Response _jsonResponse(Map<String, dynamic> body, [int status = 200]) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const planner = LocalWorkoutPlanner();

  test(
    'extractShortenRequestMinutes parses explicit shorten phrases and ignores rest/sleep/elapsed durations',
    () {
      const expectedShortens = <String, int>{
        '只剩15分钟': 15,
        '只剩 15 分钟': 15,
        '只剩十五分钟': 15,
        '只有20分钟': 20,
        '改成十五分钟': 15,
        '缩到10分钟': 10,
        '还有半小时': 30,
        '临时只剩 15 分钟。': 15,
        '昨晚睡了五小时，今天只剩15分钟': 15,
        '休息两分钟，但今天缩到15分钟': 15,
        '已经练了20分钟，现在只剩15分钟': 15,
        '赶时间，15分钟': 15,
        '只剩五分钟': 5,
      };
      for (final entry in expectedShortens.entries) {
        expect(
          extractShortenRequestMinutes(entry.key),
          entry.value,
          reason: entry.key,
        );
      }

      const nonShortens = <String>[
        '休息两分钟',
        '组间休息改成2分钟',
        '每组休息90秒',
        '睡了五小时',
        '昨晚只睡了5小时，今天太累了',
        '开了两小时会，状态差',
        '已经练了20分钟，有点累',
        '多加15分钟有氧',
        '把有氧改成10分钟',
      ];
      for (final phrase in nonShortens) {
        expect(extractShortenRequestMinutes(phrase), isNull, reason: phrase);
      }
    },
  );

  test(
    'CheckInParser.parseRemainingMinutes shares duration parsing without relaxing homepage check-in single-digit minutes',
    () {
      const expectedRemaining = <String, int>{
        '只剩5分钟': 5,
        '只剩五分钟': 5,
        '只剩八分钟': 8,
        '只剩1小时15分钟': 75,
        '只剩一小时零五分钟': 65,
        '只剩1.5小时': 90,
        '1.5小时': 90,
        '只剩15min': 15,
        '通勤40分钟，只剩15分钟': 15,
      };
      for (final entry in expectedRemaining.entries) {
        expect(
          CheckInParser.parseRemainingMinutes(entry.key),
          entry.value,
          reason: entry.key,
        );
        expect(
          extractShortenRequestMinutes(entry.key),
          entry.value,
          reason: entry.key,
        );
      }

      const ignoredRemaining = <String>[
        '通勤40分钟，太累了',
        '熬夜2小时，状态差',
        '休息5分钟',
        '组间休息改成2分钟',
        '把有氧改成10分钟',
      ];
      for (final phrase in ignoredRemaining) {
        expect(
          CheckInParser.parseRemainingMinutes(phrase),
          isNull,
          reason: phrase,
        );
      }

      // Homepage check-in parsing must still reject single-digit minute spans
      // while keeping standard and compound durations unchanged.
      expect(CheckInParser.parseExplicitMinutes('只剩5分钟'), isNull);
      expect(CheckInParser.parseExplicitMinutes('只剩五分钟'), isNull);
      expect(CheckInParser.parseExplicitMinutes('休息两分钟'), isNull);
      expect(CheckInParser.parseExplicitMinutes('今天练十五分钟'), 15);
      expect(CheckInParser.parseExplicitMinutes('今天1小时15分钟'), 75);
    },
  );

  test(
    'LocalWorkoutPlanner.adjust treats rest/sleep free text as non-shorten and honors free-text shorten cap',
    () async {
      const current = WorkoutPlan(
        id: 'p_local_ft',
        title: '今日全身训练',
        goalSummary: '全身',
        coachMessage: '稳定',
        estimatedMinutes: 33,
        source: 'ai',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'leg_press',
            name: '腿举',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 80,
            cue: '稳定',
          ),
          WorkoutExercise(
            itemId: 'item_2',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '稳定',
          ),
          WorkoutExercise(
            itemId: 'item_3',
            slug: 'lat_pulldown',
            name: '高位下拉',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 35,
            cue: '稳定',
          ),
        ],
      );

      final restAndHeavy = await planner.adjust(
        current,
        const WorkoutAdjustmentRequest(
          type: 'free_text',
          rawText: '休息两分钟，这组太重了',
        ),
      );
      expect(restAndHeavy.title, isNot('缩短版训练'));
      expect(restAndHeavy.exercises, hasLength(3));
      expect(restAndHeavy.exercises[0].loadKg, lessThan(80));

      final sleepAndTired = await planner.adjust(
        current,
        const WorkoutAdjustmentRequest(
          type: 'free_text',
          rawText: '昨晚睡了五小时，今天太累了',
        ),
      );
      expect(sleepAndTired.title, isNot('缩短版训练'));
      expect(sleepAndTired.exercises, hasLength(3));
      expect(sleepAndTired.exercises[0].sets, 3);

      final chineseShorten = await planner.adjust(
        current,
        const WorkoutAdjustmentRequest(type: 'free_text', rawText: '改成十五分钟'),
      );
      expect(chineseShorten.title, '缩短版训练');
      expect(
        estimatePlanMinutes(chineseShorten.exercises),
        lessThanOrEqualTo(15),
      );
      expect(chineseShorten.estimatedMinutes, lessThanOrEqualTo(15));
    },
  );

  test(
    'ApiClient.adjustPlan enforces free-text shorten budget on cloud responses and preserves completed work on fallback',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'free_text_shorten_token_123456789012',
        'access_token_origin': 'https://api.test',
        'local_session_active': true,
      });

      const current = WorkoutPlan(
        id: 'p_ft_adj',
        title: '今日全身训练',
        goalSummary: '全身',
        coachMessage: '稳定',
        estimatedMinutes: 43,
        source: 'ai',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'leg_press',
            name: '腿举',
            sets: 5,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 180,
            loadKg: 80,
            cue: '稳定',
          ),
          WorkoutExercise(
            itemId: 'item_2',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 5,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 180,
            loadKg: 45,
            cue: '稳定',
          ),
        ],
      );

      // 1. Free-text "只剩15分钟" rejects an oversized AI plan even when nominal
      // estimated_minutes claims 15, and falls back to a truly <=15m plan.
      Map<String, dynamic>? sentBody;
      Object? fallbackError;
      final overClient = MockClient((request) async {
        sentBody = jsonDecode(request.body) as Map<String, dynamic>;
        return _jsonResponse({
          'result_type': 'workout_plan',
          'request_id': 'req_ft_over',
          'source': 'ai',
          'plan': {
            'plan_id': 'p_ft_over',
            'title': '缩短版训练',
            'goal_summary': '精简',
            'coach_message': '已缩到 15 分钟',
            'estimated_minutes': 15,
            'exercises': [
              current.exercises[0].toJson(),
              current.exercises[1].toJson(),
            ],
          },
        });
      });

      final fallenBack =
          await ApiClient(
            client: overClient,
            baseUrl: 'https://api.test',
            onFallback: (err) => fallbackError = err,
          ).adjustPlan(
            current,
            type: 'free_text',
            rawText: '只剩15分钟',
            completedItemIds: const ['item_1'],
            completedExerciseIndices: const {0},
          );

      final adjustmentPayload =
          sentBody?['adjustment'] as Map<String, dynamic>?;
      expect(adjustmentPayload?['remaining_minutes'], 15);
      expect(fallbackError, isA<ApiException>());
      expect(fallenBack.source, 'local_fallback');
      expect(fallenBack.fallbackNotice, contains('本地规则'));
      expect(fallenBack.exercises, hasLength(2));
      // Completed slot is untouched.
      expect(fallenBack.exercises[0].itemId, 'item_1');
      expect(fallenBack.exercises[0].slug, 'leg_press');
      expect(fallenBack.exercises[0].sets, 5);
      expect(fallenBack.exercises[0].loadKg, 80);
      expect(fallenBack.exercises[0].restSeconds, 180);
      // Remaining slot preserves itemId/load/rest and fits <= 15 minutes.
      expect(fallenBack.exercises[1].itemId, 'item_2');
      expect(fallenBack.exercises[1].loadKg, 45);
      expect(fallenBack.exercises[1].restSeconds, 180);
      expect(
        estimatePlanMinutes([fallenBack.exercises[1]]),
        lessThanOrEqualTo(15),
      );

      // 2. Chinese free-text "只剩十五分钟" accepts a compliant cloud response
      // whose uncompleted slot fits <= 15 minutes even if total includes completed work.
      final okClient = MockClient(
        (_) async => _jsonResponse({
          'result_type': 'workout_plan',
          'request_id': 'req_ft_ok',
          'source': 'ai',
          'plan': {
            'plan_id': 'p_ft_ok',
            'title': '缩短版训练',
            'goal_summary': '精简剩余',
            'coach_message': '剩余约 14 分钟',
            'estimated_minutes': 35,
            'exercises': [
              current.exercises[0].toJson(),
              current.exercises[1].copyWith(sets: 3).toJson(),
            ],
          },
        }),
      );
      final accepted =
          await ApiClient(
            client: okClient,
            baseUrl: 'https://api.test',
          ).adjustPlan(
            current,
            type: 'free_text',
            rawText: '只剩十五分钟',
            completedItemIds: const ['item_1'],
            completedExerciseIndices: const {0},
          );
      expect(accepted.source, 'ai');
      expect(accepted.exercises[0].sets, 5);
      expect(accepted.exercises[1].sets, 3);
      expect(
        estimatePlanMinutes([accepted.exercises[1]]),
        lessThanOrEqualTo(15),
      );
    },
  );

  test(
    'avoid-running preference spans cloud generate, cloud adjust, completed preservation, and quick swap without harming cardio or crunches',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = FitRelayStore();
      final requests = <Map<String, dynamic>>[];
      var returnedExercises = <Map<String, dynamic>>[];

      var tokenSeq = 0;
      final api = ApiClient(
        store: store,
        baseUrl: 'https://fit.test',
        client: MockClient((request) async {
          if (request.url.path == '/v1/installations') {
            return _jsonResponse({
              'installation_id': 'inst_run_pref_${++tokenSeq}',
              'access_token': 'token_run_pref_${tokenSeq}_12345678901234',
            }, 201);
          }
          requests.add(jsonDecode(request.body) as Map<String, dynamic>);
          return _jsonResponse({
            'result_type': 'workout_plan',
            'request_id': 'req_run_pref',
            'source': 'ai',
            'plan': {
              'plan_id': 'plan_run_pref',
              'title': '测试计划',
              'goal_summary': '测试',
              'coach_message': '测试',
              'estimated_minutes': 35,
              'exercises': returnedExercises,
            },
          });
        }),
      );

      await api.loginWithApiKey('ACCOUNT-A-NO-RUN');
      await store.saveProfile(UserProfile(spokenIntroduction: '家住3号楼，不喜欢跑步'));
      await store.toggleFrequentExercise('ex_run');
      await store.toggleFrequentExercise('ex_crunch_floor');

      // 1. Cloud generate returning ex_run is rejected; outbound candidates &
      // frequent slugs exclude running, and raw private profile note is not leaked.
      returnedExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'machine_chest_press',
          'sets': 4,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
        },
        {
          'item_id': 'item_2',
          'exercise_slug': 'ex_run',
          'name': 'Run',
          'block_type': 'cardio',
          'sets': 1,
          'reps_min': 15,
          'reps_max': 15,
          'target_duration_seconds': 900,
          'rest_seconds': 0,
        },
      ];
      final genFallback = await api.generatePlan('今天 40 分钟力量加有氧');
      final genBody = requests.last;
      final genProfilePrefs =
          ((genBody['profile'] as Map<String, dynamic>)['preferences']
                  as List<dynamic>)
              .cast<String>();
      final genCandidates =
          (genBody['available_exercise_slugs'] as List<dynamic>).cast<String>();
      final genFrequent =
          ((genBody['frequent_exercise_slugs'] as List<dynamic>?) ?? const [])
              .cast<String>();

      expect(genProfilePrefs, contains('avoid_running'));
      expect(genProfilePrefs.join(' '), isNot(contains('家住3号楼')));
      expect(genCandidates.where(containsRunningWord), isEmpty);
      expect(genFrequent.where(containsRunningWord), isEmpty);
      expect(genFrequent, contains('ex_crunch_floor'));
      expect(genFallback.source, 'local_fallback');
      expect(genFallback.fallbackNotice, contains('偏好'));
      expect(genFallback.exercises.any(isRunningExercise), isFalse);
      // Rejecting running still allows non-running cardio.
      expect(genFallback.exercises.any((e) => e.isCardio), isTrue);

      // 2. Cloud generate returning crunch + incline treadmill walk IS accepted.
      returnedExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'ex_crunch_floor',
          'sets': 3,
          'reps_min': 12,
          'reps_max': 12,
          'rest_seconds': 60,
        },
        {
          'item_id': 'item_2',
          'exercise_slug': 'incline_treadmill_walk',
          'name': '跑步机快走',
          'block_type': 'cardio',
          'sets': 1,
          'reps_min': 10,
          'reps_max': 10,
          'target_duration_seconds': 600,
          'rest_seconds': 0,
        },
      ];
      final genOk = await api.generatePlan('今天 40 分钟核心加有氧');
      expect(genOk.source, 'ai');
      expect(
        genOk.exercises.map((e) => e.slug),
        containsAll(const ['ex_crunch_floor', 'incline_treadmill_walk']),
      );

      // 3. Confirmed preference memory also enforces adjustPlan filtering,
      // rejects uncompleted running, and preserves already-completed running.
      await store.saveProfile(UserProfile());
      await store.saveMemory(
        const CoachMemory(
          id: 'mem_no_run',
          type: MemoryType.preference,
          content: '不喜欢跑步',
          source: 'user',
          confidence: 0.95,
          status: 'confirmed',
          createdAtMs: 1,
          updatedAtMs: 1,
        ),
      );
      const activePlanWithCompletedRun = WorkoutPlan(
        id: 'p_completed_run',
        title: '今日训练',
        goalSummary: '全身',
        coachMessage: '稳定',
        estimatedMinutes: 30,
        source: 'ai',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'ex_run',
            name: 'Run',
            blockType: 'cardio',
            sets: 1,
            repsMin: 10,
            repsMax: 10,
            targetDurationSeconds: 600,
            restSeconds: 0,
            loadKg: 0,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'item_2',
            slug: 'incline_treadmill_walk',
            name: '跑步机快走',
            blockType: 'cardio',
            sets: 1,
            repsMin: 10,
            repsMax: 10,
            targetDurationSeconds: 600,
            restSeconds: 0,
            loadKg: 0,
            cue: '',
          ),
        ],
      );

      // Uncompleted slot replaced with ex_short_stride_run -> rejected; local
      // fallback keeps completed item_1 (ex_run) and swaps uncompleted item_2 to non-running.
      returnedExercises = [
        activePlanWithCompletedRun.exercises[0].toJson(),
        {
          'item_id': 'item_2',
          'exercise_slug': 'ex_short_stride_run',
          'name': 'Short Stride Run',
          'block_type': 'cardio',
          'sets': 1,
          'reps_min': 10,
          'reps_max': 10,
          'target_duration_seconds': 600,
          'rest_seconds': 0,
        },
      ];
      final adjFallback = await api.adjustPlan(
        activePlanWithCompletedRun,
        type: 'replace_exercise',
        targetItemId: 'item_2',
        completedItemIds: const ['item_1'],
        completedExerciseIndices: const {0},
      );
      final adjCandidates =
          (requests.last['available_exercise_slugs'] as List<dynamic>)
              .cast<String>();
      expect(adjCandidates.where(containsRunningWord), isEmpty);
      expect(adjFallback.source, 'local_fallback');
      expect(adjFallback.exercises, hasLength(2));
      // Completed running exercise must never be deleted.
      expect(adjFallback.exercises[0].itemId, 'item_1');
      expect(adjFallback.exercises[0].slug, 'ex_run');
      // Uncompleted replacement must be non-running cardio.
      expect(adjFallback.exercises[1].isCardio, isTrue);
      expect(isRunningExercise(adjFallback.exercises[1]), isFalse);

      // Compliant cloud adjust keeping completed ex_run + non-running item_2 IS accepted.
      returnedExercises = [
        activePlanWithCompletedRun.exercises[0].toJson(),
        {
          'item_id': 'item_2',
          'exercise_slug': 'ex_walk_elliptical_cross_trainer',
          'name': '椭圆机有氧',
          'block_type': 'cardio',
          'sets': 1,
          'reps_min': 10,
          'reps_max': 10,
          'target_duration_seconds': 600,
          'rest_seconds': 0,
        },
      ];
      final adjOk = await api.adjustPlan(
        activePlanWithCompletedRun,
        type: 'replace_exercise',
        targetItemId: 'item_2',
        completedItemIds: const ['item_1'],
        completedExerciseIndices: const {0},
      );
      expect(adjOk.source, 'ai');
      expect(adjOk.exercises[0].slug, 'ex_run');
      expect(adjOk.exercises[1].slug, 'ex_walk_elliptical_cross_trainer');

      // 4. Account isolation + affirmative control: another account without
      // avoid-running preference (and even with an unconfirmed memory) CAN still run.
      await api.loginWithApiKey('ACCOUNT-B-ALLOW-RUN');
      await store.saveMemory(
        const CoachMemory(
          id: 'mem_pending_no_run',
          type: MemoryType.preference,
          content: '不喜欢跑步',
          source: 'chat',
          confidence: 0.5,
          status: 'pending',
          createdAtMs: 2,
          updatedAtMs: 2,
        ),
      );
      returnedExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'ex_run',
          'name': 'Run',
          'block_type': 'cardio',
          'sets': 1,
          'reps_min': 15,
          'reps_max': 15,
          'target_duration_seconds': 900,
          'rest_seconds': 0,
        },
      ];
      final accountBGen = await api.generatePlan('今天 40 分钟有氧');
      expect(accountBGen.source, 'ai');
      expect(accountBGen.exercises.single.slug, 'ex_run');

      final accountBAdj = await api.adjustPlan(
        activePlanWithCompletedRun,
        type: 'replace_exercise',
        targetItemId: 'item_2',
      );
      expect(accountBAdj.source, 'ai');
      expect(accountBAdj.exercises.single.slug, 'ex_run');
    },
  );

  test(
    'quick swap, replacement, and local adjust respect avoidRunning while affirmative control allows running',
    () async {
      const currentCardio = WorkoutExercise(
        itemId: 'item_c',
        slug: 'incline_treadmill_walk',
        name: '跑步机快走',
        blockType: 'cardio',
        sets: 1,
        repsMin: 10,
        repsMax: 10,
        targetDurationSeconds: 600,
        restSeconds: 0,
        loadKg: 0,
        cue: '',
      );
      const runningFrequent = {
        'ex_run',
        'ex_short_stride_run',
        'ex_run_equipment',
      };

      // With avoidRunning: true, candidates and replacements exclude running
      // while still returning non-running cardio options.
      final filteredSwaps = planner.pickQuickSwapCandidates(
        current: currentCardio,
        excludeSlugs: const {},
        frequentSlugs: runningFrequent,
        avoidRunning: true,
        limit: 5,
      );
      expect(filteredSwaps, isNotEmpty);
      expect(filteredSwaps.any((c) => isRunningCatalogEntry(c.entry)), isFalse);

      final filteredReplacement = planner.pickReplacementExercise(
        current: currentCardio,
        excludeSlugs: const {},
        frequentSlugs: runningFrequent,
        avoidRunning: true,
      );
      expect(filteredReplacement, isNotNull);
      expect(filteredReplacement!.isCardio, isTrue);
      expect(isRunningExercise(filteredReplacement), isFalse);

      // Local adjust replace_exercise also honors avoidRunning: true.
      const cardioPlan = WorkoutPlan(
        id: 'p_cardio_swap',
        title: '有氧训练',
        goalSummary: '',
        coachMessage: '',
        estimatedMinutes: 10,
        source: 'ai',
        exercises: [currentCardio],
      );
      final localReplaced = await planner.adjust(
        cardioPlan,
        const WorkoutAdjustmentRequest(
          type: 'replace_exercise',
          targetItemId: 'item_c',
          avoidRunning: true,
        ),
        frequentSlugs: runningFrequent,
      );
      expect(localReplaced.exercises, hasLength(1));
      expect(localReplaced.exercises.single.isCardio, isTrue);
      expect(isRunningExercise(localReplaced.exercises.single), isFalse);

      // Crunches and trunk exercises are never filtered out by avoidRunning.
      const currentCore = WorkoutExercise(
        itemId: 'item_core',
        slug: 'ex_dead_bug',
        name: '死虫式',
        sets: 3,
        repsMin: 12,
        repsMax: 12,
        restSeconds: 60,
        loadKg: 0,
        cue: '',
      );
      final coreSwaps = planner.pickQuickSwapCandidates(
        current: currentCore,
        excludeSlugs: const {},
        frequentSlugs: const {'ex_crunch_floor', 'ex_trunk_rotation'},
        avoidRunning: true,
        limit: 5,
      );
      expect(coreSwaps.map((c) => c.entry.slug), contains('ex_crunch_floor'));

      // Affirmative control: with avoidRunning: false, frequent running IS eligible.
      final allowedSwaps = planner.pickQuickSwapCandidates(
        current: currentCardio,
        excludeSlugs: const {},
        frequentSlugs: const {'ex_run'},
        avoidRunning: false,
        limit: 3,
      );
      expect(allowedSwaps.map((c) => c.entry.slug), contains('ex_run'));

      final allowedReplacement = planner.pickReplacementExercise(
        current: currentCardio,
        excludeSlugs: const {},
        frequentSlugs: const {'ex_run'},
        avoidRunning: false,
      );
      expect(allowedReplacement?.slug, 'ex_run');
    },
  );
}
