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

WorkoutPlan _cacheRoundtrip(WorkoutPlan plan) => WorkoutPlan.fromJson(
  jsonDecode(jsonEncode(plan.toJson())) as Map<String, dynamic>,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const planner = LocalWorkoutPlanner();

  test(
    'WorkoutPlan local context roundtrips in cache, strips from network JSON, tolerates legacy/corrupted cache, and ignores untrusted envelope fields',
    () {
      const plan = WorkoutPlan(
        id: 'p_ctx',
        title: '高效短时训练',
        goalSummary: '上肢稳定',
        coachMessage: '控制节奏',
        estimatedMinutes: 18,
        source: 'ai',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'lat_pulldown',
            name: '高位下拉',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 35,
            cue: '稳定',
          ),
        ],
        sessionAvoidedFocus: ['legs', 'cardio'],
        sessionBlockedRiskTags: ['knee_stress'],
        sessionMaxMinutes: 25,
      );

      final cachedJson = plan.toJson();
      expect(cachedJson['local_context'], {
        'avoided_focus': ['legs', 'cardio'],
        'blocked_risk_tags': ['knee_stress'],
        'max_minutes': 25,
      });

      final restored = _cacheRoundtrip(plan);
      expect(restored.sessionAvoidedFocus, ['legs', 'cardio']);
      expect(restored.sessionBlockedRiskTags, ['knee_stress']);
      expect(restored.sessionMaxMinutes, 25);

      // Network payload omits local_context completely.
      final wireJson = plan.toJson(includeLocal: false);
      expect(wireJson.containsKey('local_context'), isFalse);

      // copyWith preserves context by default and supports explicit clear.
      final renamed = restored.copyWith(title: '新标题');
      expect(renamed.sessionAvoidedFocus, ['legs', 'cardio']);
      expect(renamed.sessionBlockedRiskTags, ['knee_stress']);
      expect(renamed.sessionMaxMinutes, 25);

      final cleared = renamed.copyWith(clearSessionMaxMinutes: true);
      expect(cleared.sessionMaxMinutes, isNull);
      expect(cleared.sessionAvoidedFocus, ['legs', 'cardio']);

      // Legacy cache without local_context stays empty/null.
      final legacy = WorkoutPlan.fromJson(wireJson);
      expect(legacy.sessionAvoidedFocus, isEmpty);
      expect(legacy.sessionBlockedRiskTags, isEmpty);
      expect(legacy.sessionMaxMinutes, isNull);
      expect(legacy.toJson().containsKey('local_context'), isFalse);

      // Malformed local_context fields never throw and reject raw/non-canonical text.
      final malformedNonMap = WorkoutPlan.fromJson({
        ...wireJson,
        'local_context': 'bad_value',
      });
      expect(malformedNonMap.sessionAvoidedFocus, isEmpty);
      expect(malformedNonMap.sessionBlockedRiskTags, isEmpty);
      expect(malformedNonMap.sessionMaxMinutes, isNull);

      final malformedFields = WorkoutPlan.fromJson({
        ...wireJson,
        'local_context': {
          'avoided_focus': ['legs', 123, null, '家住3号楼不能练腿', 'cardio'],
          'blocked_risk_tags': ['knee_stress', '今天膝盖好痛', 42],
          'max_minutes': '25',
        },
      });
      expect(malformedFields.sessionAvoidedFocus, ['legs', 'cardio']);
      expect(malformedFields.sessionBlockedRiskTags, ['knee_stress']);
      expect(malformedFields.sessionMaxMinutes, isNull);

      final negativeCap = WorkoutPlan.fromJson({
        ...wireJson,
        'local_context': {'max_minutes': -10},
      });
      expect(negativeCap.sessionMaxMinutes, isNull);

      // fromEnvelope never trusts external local_context fields.
      final fromRemote = WorkoutPlan.fromEnvelope({
        'result_type': 'workout_plan',
        'source': 'ai',
        'local_context': {
          'avoided_focus': ['chest'],
          'blocked_risk_tags': ['wrist_load'],
          'max_minutes': 15,
        },
        'plan': {
          ...wireJson,
          'local_context': {
            'avoided_focus': ['legs'],
            'blocked_risk_tags': ['knee_stress'],
            'max_minutes': 20,
          },
        },
      });
      expect(fromRemote.sessionAvoidedFocus, isEmpty);
      expect(fromRemote.sessionBlockedRiskTags, isEmpty);
      expect(fromRemote.sessionMaxMinutes, isNull);
    },
  );

  test(
    'remote generate -> cache -> adjust inherits avoided focus, risk tags, and minute cap without leaking local fields to network or next plan',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = FitRelayStore();
      final requests = <Map<String, dynamic>>[];
      var responseSource = 'repaired_ai';
      var responseEstimatedMinutes = 18;
      var responseExercises = <Map<String, dynamic>>[];

      final api = ApiClient(
        store: store,
        baseUrl: 'https://fit.test',
        client: MockClient((request) async {
          if (request.url.path == '/v1/installations') {
            return _jsonResponse({
              'installation_id': 'inst_session_ctx',
              'access_token': 'token_session_ctx_1234567890123456',
            }, 201);
          }
          requests.add(jsonDecode(request.body) as Map<String, dynamic>);
          return _jsonResponse({
            'result_type': 'workout_plan',
            'request_id': 'req_session_ctx',
            'source': responseSource,
            'plan': {
              'plan_id': 'plan_session_ctx',
              'title': '高效短时训练',
              'goal_summary': '上肢稳定',
              'coach_message': '控制节奏',
              'estimated_minutes': responseEstimatedMinutes,
              'exercises': responseExercises,
              // External local_context must be ignored by fromEnvelope.
              'local_context': {
                'avoided_focus': ['chest'],
                'max_minutes': 99,
              },
            },
          });
        }),
      );

      await api.loginWithApiKey('ACCOUNT-SESSION-CTX');

      // 1. Round 1 (repaired_ai): "今天 25 分钟，不能练腿" -> compliant upper-body plan.
      responseSource = 'repaired_ai';
      responseEstimatedMinutes = 18;
      responseExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'lat_pulldown',
          'name': '高位下拉',
          'sets': 3,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
          'suggested_load_kg': 35,
          'cue': '稳定',
        },
        {
          'item_id': 'item_2',
          'exercise_slug': 'machine_chest_press',
          'name': '器械推胸',
          'sets': 3,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
          'suggested_load_kg': 30,
          'cue': '稳定',
        },
      ];
      final initialPlan = await api.generatePlan('今天 25 分钟，不能练腿');
      expect(initialPlan.source, 'repaired_ai');
      expect(initialPlan.sessionAvoidedFocus, ['legs']);
      expect(initialPlan.sessionBlockedRiskTags, isEmpty);
      expect(initialPlan.sessionMaxMinutes, 25);

      final cachedPlan = _cacheRoundtrip(initialPlan);
      expect(cachedPlan.sessionAvoidedFocus, ['legs']);
      expect(cachedPlan.sessionMaxMinutes, 25);

      // 2a. Tap "轻一点": AI wrongly returns leg_press -> rejected; local fallback
      // stays non-legs, <= 25 min, preserves context, and does not become shorten.
      responseSource = 'ai';
      responseEstimatedMinutes = 18;
      responseExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'leg_press',
          'name': '腿举',
          'sets': 3,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
          'suggested_load_kg': 60,
          'cue': '稳定',
        },
      ];
      final legRejected = await api.adjustPlan(
        cachedPlan,
        type: 'reduce_intensity',
      );
      final legAdjReq = requests.last;
      final sentCurrentPlan = legAdjReq['current_plan'] as Map<String, dynamic>;
      final sentAdjustment = legAdjReq['adjustment'] as Map<String, dynamic>;
      final sentCandidates =
          (legAdjReq['available_exercise_slugs'] as List<dynamic>)
              .cast<String>();
      expect(sentCurrentPlan.containsKey('local_context'), isFalse);
      expect(sentAdjustment.containsKey('remaining_minutes'), isFalse);
      expect(
        sentCandidates.where((s) => muscleForExercise(s) == '腿部'),
        isEmpty,
      );
      expect(legRejected.source, 'local_fallback');
      expect(legRejected.title, isNot('缩短版训练'));
      expect(
        legRejected.exercises.any((e) => muscleForExercise(e.slug) == '腿部'),
        isFalse,
      );
      expect(legRejected.sessionAvoidedFocus, ['legs']);
      expect(legRejected.sessionMaxMinutes, 25);

      // 2b. Tap "轻一点": AI returns nominal 48 min -> rejected by inherited 25m cap.
      responseEstimatedMinutes = 48;
      responseExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'lat_pulldown',
          'name': '高位下拉',
          'sets': 2,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
          'suggested_load_kg': 30,
          'cue': '稳定',
        },
      ];
      final overMinutesRejected = await api.adjustPlan(
        cachedPlan,
        type: 'reduce_intensity',
      );
      expect(overMinutesRejected.source, 'local_fallback');
      expect(overMinutesRejected.fallbackNotice, contains('超出'));
      expect(overMinutesRejected.title, isNot('缩短版训练'));
      expect(overMinutesRejected.estimatedMinutes, lessThanOrEqualTo(25));
      expect(overMinutesRejected.sessionMaxMinutes, 25);
      expect(overMinutesRejected.sessionAvoidedFocus, ['legs']);

      // 2c. Tap "轻一点": compliant AI response (<= 25m, no legs) IS accepted and
      // keeps inherited context.
      responseEstimatedMinutes = 13;
      responseExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'lat_pulldown',
          'name': '高位下拉',
          'sets': 2,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
          'suggested_load_kg': 30,
          'cue': '稳定',
        },
        {
          'item_id': 'item_2',
          'exercise_slug': 'machine_chest_press',
          'name': '器械推胸',
          'sets': 2,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
          'suggested_load_kg': 27.5,
          'cue': '稳定',
        },
      ];
      final compliantReduce = await api.adjustPlan(
        cachedPlan,
        type: 'reduce_intensity',
      );
      expect(compliantReduce.source, 'ai');
      expect(compliantReduce.exercises.first.sets, 2);
      expect(compliantReduce.sessionAvoidedFocus, ['legs']);
      expect(compliantReduce.sessionMaxMinutes, 25);

      // 2d. Explicit shorten updates minute cap from 25 -> 15; subsequent
      // replace_exercise inherits 15 without sending remaining_minutes.
      responseEstimatedMinutes = 13;
      final shortened = await api.adjustPlan(
        compliantReduce,
        type: 'shorten',
        remainingMinutes: 15,
      );
      expect(shortened.source, 'ai');
      expect(shortened.sessionMaxMinutes, 15);
      expect(shortened.sessionAvoidedFocus, ['legs']);

      responseEstimatedMinutes = 22;
      final replaceOverShortenedCap = await api.adjustPlan(
        shortened,
        type: 'replace_exercise',
        targetItemId: 'item_2',
      );
      final replaceAdj = requests.last['adjustment'] as Map<String, dynamic>;
      expect(replaceAdj.containsKey('remaining_minutes'), isFalse);
      expect(replaceOverShortenedCap.source, 'local_fallback');
      expect(replaceOverShortenedCap.title, isNot('缩短版训练'));
      expect(
        estimatePlanMinutes(replaceOverShortenedCap.exercises),
        lessThanOrEqualTo(15),
      );
      expect(replaceOverShortenedCap.sessionMaxMinutes, 15);
      expect(replaceOverShortenedCap.sessionAvoidedFocus, ['legs']);

      // 3. "不能做有氧" -> cache -> "轻一点" rejects incline_treadmill_walk.
      responseSource = 'ai';
      responseEstimatedMinutes = 18;
      responseExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'lat_pulldown',
          'name': '高位下拉',
          'sets': 3,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
          'suggested_load_kg': 35,
          'cue': '稳定',
        },
      ];
      final noCardioPlan = _cacheRoundtrip(
        await api.generatePlan('今天 25 分钟，不能做有氧'),
      );
      expect(noCardioPlan.sessionAvoidedFocus, ['cardio']);
      expect(noCardioPlan.sessionMaxMinutes, 25);

      responseEstimatedMinutes = 19;
      responseExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'lat_pulldown',
          'name': '高位下拉',
          'sets': 2,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
          'suggested_load_kg': 30,
          'cue': '稳定',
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
          'cue': '快走',
        },
      ];
      final cardioRejected = await api.adjustPlan(
        noCardioPlan,
        type: 'reduce_intensity',
      );
      final noCardioCandidates =
          (requests.last['available_exercise_slugs'] as List<dynamic>)
              .cast<String>();
      expect(noCardioCandidates.where(isCardioExercise), isEmpty);
      expect(cardioRejected.source, 'local_fallback');
      expect(cardioRejected.exercises.any((e) => e.isCardio), isFalse);
      expect(cardioRejected.sessionAvoidedFocus, ['cardio']);
      expect(cardioRejected.sessionMaxMinutes, 25);

      // 4. A brand-new plan on the SAME account must NOT inherit prior exclusions.
      responseEstimatedMinutes = 19;
      responseExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'leg_press',
          'name': '腿举',
          'sets': 3,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
          'suggested_load_kg': 60,
          'cue': '稳定',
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
          'cue': '快走',
        },
      ];
      final freshPlan = await api.generatePlan('今天 40 分钟，全身训练');
      expect(freshPlan.source, 'ai');
      expect(freshPlan.sessionAvoidedFocus, isEmpty);
      expect(freshPlan.sessionBlockedRiskTags, isEmpty);
      expect(freshPlan.sessionMaxMinutes, 40);
      expect(
        freshPlan.exercises.map((e) => e.slug),
        containsAll(const ['leg_press', 'incline_treadmill_walk']),
      );
    },
  );

  test(
    'local generate -> cache -> adjust preserves discomfort risk tags, merges exclusions, protects completed slots, and leaves legacy plans unchanged',
    () async {
      final generatedResult = await planner.generate(
        WorkoutPlanningContext(
          profile: UserProfile(),
          parsedCheckIn: CheckInParser.parse('家住3号楼，今天 25 分钟，膝盖有点不舒服，不能练腿'),
          memories: const [],
          capabilities: const {},
          muscleStates: const [],
        ),
      );
      final generated = (generatedResult as WorkoutPlanResult).plan;
      expect(generated.sessionAvoidedFocus, ['legs']);
      expect(generated.sessionBlockedRiskTags, ['knee_stress']);
      expect(generated.sessionMaxMinutes, 25);
      // Raw check-in note must never appear in serialized local cache.
      expect(jsonEncode(generated.toJson()), isNot(contains('家住3号楼')));
      expect(jsonEncode(generated.toJson()), isNot(contains('膝盖有点不舒服')));

      final restored = _cacheRoundtrip(generated);
      // Add another discomfort area during adjustment and verify merge + completed preservation.
      final firstSlotBefore = restored.exercises.first;
      final afterAvoidBack = await planner.adjust(
        restored,
        const WorkoutAdjustmentRequest(type: 'avoid_area', avoidArea: '腰'),
        completedExerciseIndices: const {0},
      );
      expect(afterAvoidBack.sessionAvoidedFocus, ['legs']);
      expect(
        afterAvoidBack.sessionBlockedRiskTags,
        containsAll(const ['knee_stress', 'lower_back_load']),
      );
      expect(afterAvoidBack.sessionMaxMinutes, 25);
      expect(afterAvoidBack.exercises.first.slug, firstSlotBefore.slug);
      expect(afterAvoidBack.exercises.first.sets, firstSlotBefore.sets);
      expect(afterAvoidBack.exercises.first.loadKg, firstSlotBefore.loadKg);

      // Subsequent reduce_intensity preserves completed slot untouched and keeps cap/exclusions.
      final afterReduce = await planner.adjust(
        afterAvoidBack,
        const WorkoutAdjustmentRequest(type: 'reduce_intensity'),
        completedExerciseIndices: const {0},
      );
      expect(afterReduce.title, isNot('缩短版训练'));
      expect(afterReduce.exercises.first.slug, firstSlotBefore.slug);
      expect(afterReduce.exercises.first.sets, firstSlotBefore.sets);
      expect(afterReduce.exercises.first.loadKg, firstSlotBefore.loadKg);
      expect(afterReduce.sessionAvoidedFocus, ['legs']);
      expect(
        afterReduce.sessionBlockedRiskTags,
        containsAll(const ['knee_stress', 'lower_back_load']),
      );
      expect(afterReduce.sessionMaxMinutes, 25);

      // Legacy plan without session context keeps old behavior on reduce_intensity.
      const legacyPlan = WorkoutPlan(
        id: 'p_legacy',
        title: '今日全身训练',
        goalSummary: '全身',
        coachMessage: '稳定',
        estimatedMinutes: 42,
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
            loadKg: 40,
            cue: '稳定',
          ),
        ],
      );
      final legacyReduced = await planner.adjust(
        legacyPlan,
        const WorkoutAdjustmentRequest(type: 'reduce_intensity'),
      );
      expect(legacyReduced.sessionMaxMinutes, isNull);
      expect(legacyReduced.exercises, hasLength(2));
      expect(legacyReduced.exercises[0].sets, 4);
      expect(legacyReduced.exercises[1].sets, 4);
    },
  );

  test(
    'profile and confirmed memory cardio refusal excludes cardio everywhere without leaking notes, preserves avoid-running walkability, and honors explicit same-day cardio without relaxing constraints',
    () async {
      // Unit checks on preference parsing.
      final dislikeCardioPrefs = collectProfilePreferences(
        UserProfile(spokenIntroduction: '家住3号楼，我不喜欢有氧，请别安排有氧'),
        const [],
      );
      expect(dislikeCardioPrefs, contains('avoid_cardio'));
      expect(dislikeCardioPrefs, isNot(contains('cardio_after_strength')));
      expect(dislikeCardioPrefs.join(' '), isNot(contains('家住3号楼')));

      final dislikeRunningOnlyPrefs = collectProfilePreferences(
        UserProfile(spokenIntroduction: '我不喜欢跑步'),
        const [],
      );
      expect(dislikeRunningOnlyPrefs, contains('avoid_running'));
      expect(dislikeRunningOnlyPrefs, isNot(contains('avoid_cardio')));

      final positiveCardioPrefs = collectProfilePreferences(
        UserProfile(spokenIntroduction: '平时喜欢力量后加有氧'),
        const [],
      );
      expect(positiveCardioPrefs, contains('cardio_after_strength'));
      expect(positiveCardioPrefs, isNot(contains('avoid_cardio')));

      // Local generation with profile cardio refusal excludes cardio even at 50 min.
      final localNoCardio =
          (await planner.generate(
                    WorkoutPlanningContext(
                      profile: UserProfile(spokenIntroduction: '我不喜欢有氧，请别安排有氧'),
                      parsedCheckIn: CheckInParser.parse('今天 50 分钟，全身训练'),
                      memories: const [],
                      capabilities: const {},
                      muscleStates: const [],
                    ),
                  )
                  as WorkoutPlanResult)
              .plan;
      expect(localNoCardio.exercises, isNotEmpty);
      expect(localNoCardio.exercises.any((e) => e.isCardio), isFalse);

      // Cloud generate & adjust tests.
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
              'installation_id': 'inst_cardio_${++tokenSeq}',
              'access_token': 'token_cardio_${tokenSeq}_1234567890123456',
            }, 201);
          }
          requests.add(jsonDecode(request.body) as Map<String, dynamic>);
          return _jsonResponse({
            'result_type': 'workout_plan',
            'request_id': 'req_cardio_pref',
            'source': 'ai',
            'plan': {
              'plan_id': 'plan_cardio_pref',
              'title': '今日训练',
              'goal_summary': '稳定完成',
              'coach_message': '控制节奏',
              'estimated_minutes': 30,
              'exercises': returnedExercises,
            },
          });
        }),
      );

      await api.loginWithApiKey('ACCOUNT-NO-CARDIO');
      await store.saveProfile(
        UserProfile(
          limitation: '膝盖',
          spokenIntroduction: '家住3号楼，我不喜欢有氧，请别安排有氧',
        ),
      );
      await store.toggleFrequentExercise('incline_treadmill_walk');
      await store.toggleFrequentExercise('lat_pulldown');

      // 1. Default check-in rejects cardio in AI response, candidates, frequent,
      // and never sends cardio_after_strength or raw spokenIntroduction.
      returnedExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'lat_pulldown',
          'name': '高位下拉',
          'sets': 3,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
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
      final genBlocked = await api.generatePlan('今天 50 分钟，全身训练');
      final genReq = requests.last;
      final genProfilePrefs =
          ((genReq['profile'] as Map<String, dynamic>)['preferences']
                  as List<dynamic>)
              .cast<String>();
      final genCandidates =
          (genReq['available_exercise_slugs'] as List<dynamic>).cast<String>();
      final genFrequent =
          ((genReq['frequent_exercise_slugs'] as List<dynamic>?) ?? const [])
              .cast<String>();
      expect(genProfilePrefs, contains('avoid_cardio'));
      expect(genProfilePrefs, isNot(contains('cardio_after_strength')));
      expect(genProfilePrefs.join(' '), isNot(contains('家住3号楼')));
      expect(genCandidates.where(isCardioExercise), isEmpty);
      expect(genFrequent.where(isCardioExercise), isEmpty);
      expect(genBlocked.source, 'local_fallback');
      expect(genBlocked.exercises.any((e) => e.isCardio), isFalse);

      // 2. Adjust also excludes cardio in candidates/validation/fallback while
      // preserving an already-completed cardio slot.
      const planWithCompletedCardio = WorkoutPlan(
        id: 'p_done_cardio',
        title: '今日训练',
        goalSummary: '',
        coachMessage: '',
        estimatedMinutes: 25,
        source: 'ai',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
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
          WorkoutExercise(
            itemId: 'item_2',
            slug: 'lat_pulldown',
            name: '高位下拉',
            sets: 3,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 35,
            cue: '',
          ),
        ],
      );
      returnedExercises = [
        planWithCompletedCardio.exercises[0].toJson(),
        {
          'item_id': 'item_2',
          'exercise_slug': 'elliptical',
          'name': '椭圆机有氧',
          'block_type': 'cardio',
          'sets': 1,
          'reps_min': 10,
          'reps_max': 10,
          'target_duration_seconds': 600,
          'rest_seconds': 0,
        },
      ];
      final adjBlocked = await api.adjustPlan(
        planWithCompletedCardio,
        type: 'reduce_intensity',
        completedItemIds: const ['item_1'],
        completedExerciseIndices: const {0},
      );
      final adjCandidates =
          (requests.last['available_exercise_slugs'] as List<dynamic>)
              .cast<String>();
      expect(adjCandidates.where(isCardioExercise), isEmpty);
      expect(adjBlocked.source, 'local_fallback');
      expect(adjBlocked.exercises[0].slug, 'incline_treadmill_walk');
      expect(adjBlocked.exercises[1].isCardio, isFalse);

      // 3. Explicit same-day positive cardio ("力量加有氧") is honored, while
      // knee limitation (ex_run) and explicit exclusion ("不能练腿") stay enforced.
      returnedExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'lat_pulldown',
          'name': '高位下拉',
          'sets': 3,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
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
      final explicitCardioAccepted = await api.generatePlan(
        '今天 40 分钟，力量加有氧，不能练腿',
      );
      expect(explicitCardioAccepted.source, 'ai');
      expect(
        explicitCardioAccepted.exercises.map((e) => e.slug),
        contains('incline_treadmill_walk'),
      );
      expect(explicitCardioAccepted.sessionAvoidedFocus, ['legs']);

      // Same-day positive cardio must NOT relax knee limitation (ex_run) or legs exclusion.
      returnedExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'leg_press',
          'name': '腿举',
          'sets': 3,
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
          'reps_min': 10,
          'reps_max': 10,
          'target_duration_seconds': 600,
          'rest_seconds': 0,
        },
      ];
      final stillSafe = await api.generatePlan('今天 40 分钟，力量加有氧，不能练腿');
      expect(stillSafe.source, 'local_fallback');
      expect(stillSafe.exercises.any(isRunningExercise), isFalse);
      expect(
        stillSafe.exercises.any((e) => muscleForExercise(e.slug) == '腿部'),
        isFalse,
      );
      expect(
        stillSafe.exercises.any(
          (e) => riskTagsForSlug(e.slug).contains('knee_stress'),
        ),
        isFalse,
      );
      expect(stillSafe.exercises.any((e) => e.isCardio), isTrue);

      // 4. Confirmed preference memory ("不要有氧") excludes cardio; avoid-running
      // alone still accepts incline_treadmill_walk.
      await store.saveProfile(UserProfile(spokenIntroduction: '不喜欢跑步'));
      returnedExercises = [
        {
          'item_id': 'item_1',
          'exercise_slug': 'lat_pulldown',
          'name': '高位下拉',
          'sets': 3,
          'reps_min': 10,
          'reps_max': 12,
          'rest_seconds': 90,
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
      final walkStillAllowed = await api.generatePlan('今天 40 分钟，全身训练');
      expect(walkStillAllowed.source, 'ai');
      expect(
        walkStillAllowed.exercises.map((e) => e.slug),
        contains('incline_treadmill_walk'),
      );

      // Pending memory does not block cardio; confirmed memory does.
      await store.saveMemory(
        const CoachMemory(
          id: 'mem_pending_no_cardio',
          type: MemoryType.preference,
          content: '不要有氧',
          source: 'chat',
          confidence: 0.6,
          status: 'pending',
          createdAtMs: 1,
          updatedAtMs: 1,
        ),
      );
      final pendingStillAllowed = await api.generatePlan('今天 40 分钟，全身训练');
      expect(pendingStillAllowed.source, 'ai');

      await store.saveMemory(
        const CoachMemory(
          id: 'mem_confirmed_no_cardio',
          type: MemoryType.preference,
          content: '不要有氧',
          source: 'user',
          confidence: 0.95,
          status: 'confirmed',
          createdAtMs: 2,
          updatedAtMs: 2,
        ),
      );
      final confirmedBlocked = await api.generatePlan('今天 40 分钟，全身训练');
      expect(confirmedBlocked.source, 'local_fallback');
      expect(confirmedBlocked.exercises.any((e) => e.isCardio), isFalse);
      expect(
        hasAvoidCardioPreference(UserProfile(), const [
          CoachMemory(
            id: 'm1',
            type: MemoryType.preference,
            content: '不做有氧',
            source: 'user',
            confidence: 1,
            status: 'confirmed',
            createdAtMs: 1,
            updatedAtMs: 1,
          ),
        ]),
        isTrue,
      );
    },
  );
}
