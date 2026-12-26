import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

WorkoutPlan _sampleThreeExercisePlan({int? sessionMaxMinutes}) => WorkoutPlan(
  id: 'p_phrase_33m',
  title: '今日全身训练',
  goalSummary: '全身',
  coachMessage: '稳定',
  estimatedMinutes: 33,
  source: 'ai',
  sessionMaxMinutes: sessionMaxMinutes,
  exercises: const [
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const planner = LocalWorkoutPlanner();

  group('Relative shortening and time-shortage adjustment parsing', () {
    test(
      'distinguishes relative reductions from absolute targets and excludes sub-item edits',
      () {
        const relativeCases = <String, int>{
          '缩短10分钟': 10,
          '帮我压缩15分钟': 15,
          '再少练十分钟': 10,
          '减少5分钟': 5,
        };
        for (final entry in relativeCases.entries) {
          expect(
            CheckInParser.parseRemainingMinutes(entry.key),
            isNull,
            reason:
                'Relative phrase should not parse as absolute: ${entry.key}',
          );
          expect(
            CheckInParser.parseRelativeShortenMinutes(entry.key),
            entry.value,
            reason: entry.key,
          );
        }

        const absoluteCases = <String, int>{
          '缩短到10分钟': 10,
          '压缩到15分钟': 15,
          '休息完只剩15分钟': 15,
          '缩短到一刻钟': 15,
          '只剩三刻钟': 45,
          '只剩2刻钟': 30,
          '减少到10分钟': 10,
          '赶时间练15分钟': 15,
          '赶时间，练15分钟': 15,
        };
        for (final entry in absoluteCases.entries) {
          expect(
            CheckInParser.parseRemainingMinutes(entry.key),
            entry.value,
            reason: entry.key,
          );
          expect(
            CheckInParser.parseRelativeShortenMinutes(entry.key),
            isNull,
            reason:
                'Absolute phrase should not parse as relative: ${entry.key}',
          );
        }

        expect(CheckInParser.parseExplicitMinutes('只练一刻钟'), 15);
        expect(CheckInParser.parseExplicitMinutes('睡了一刻钟，今天练45分钟'), 45);
        const ignoredSubItemCases = <String>[
          '组间休息只剩两分钟',
          '每组休息缩短1分钟',
          '组间休息缩短1分钟',
          '每组休息减少1分钟',
          '把有氧缩短5分钟',
          '热身缩短3分钟',
          '减少5分钟有氧',
        ];
        for (final phrase in ignoredSubItemCases) {
          expect(
            CheckInParser.parseRemainingMinutes(phrase),
            isNull,
            reason: phrase,
          );
          expect(
            CheckInParser.parseRelativeShortenMinutes(phrase),
            isNull,
            reason: phrase,
          );
        }
      },
    );

    test(
      'LocalWorkoutPlanner.adjust deducts relative minutes from uncompleted work with floor 5 and cap preservation',
      () async {
        final plan33 = _sampleThreeExercisePlan();
        expect(estimatePlanMinutes(plan33.exercises), 33);

        // 33 - 10 = 23 minutes.
        final minusTen = await planner.adjust(
          plan33,
          const WorkoutAdjustmentRequest(type: 'free_text', rawText: '缩短10分钟'),
        );
        expect(minusTen.title, '缩短版训练');
        expect(minusTen.sessionMaxMinutes, 23);
        expect(estimatePlanMinutes(minusTen.exercises), lessThanOrEqualTo(23));
        expect(estimatePlanMinutes(minusTen.exercises), greaterThan(10));

        // With item_1 completed, uncompleted is 22 minutes -> 22 - 10 = 12.
        final minusTenWithDone = await planner.adjust(
          plan33,
          const WorkoutAdjustmentRequest(type: 'free_text', rawText: '再少练十分钟'),
          completedExerciseIndices: const {0},
        );
        expect(minusTenWithDone.sessionMaxMinutes, 12);
        expect(minusTenWithDone.exercises.first.slug, 'leg_press');
        expect(minusTenWithDone.exercises.first.sets, 4);
        expect(
          estimatePlanMinutes(minusTenWithDone.exercises.sublist(1)),
          lessThanOrEqualTo(12),
        );

        // Lower bound is 5 when deduction exceeds uncompleted duration (11 - 15 -> 5).
        final floored = await planner.adjust(
          plan33,
          const WorkoutAdjustmentRequest(
            type: 'free_text',
            rawText: '帮我压缩15分钟',
          ),
          completedExerciseIndices: const {0, 1},
        );
        expect(floored.sessionMaxMinutes, 5);
        expect(floored.exercises[0].sets, 4);
        expect(floored.exercises[1].sets, 4);
        expect(
          estimatePlanMinutes([floored.exercises[2]]),
          lessThanOrEqualTo(5),
        );

        // Never relaxes an existing tighter sessionMaxMinutes (33 - 5 = 28, capped at 20).
        final cappedPlan = _sampleThreeExercisePlan(sessionMaxMinutes: 20);
        final capped = await planner.adjust(
          cappedPlan,
          const WorkoutAdjustmentRequest(type: 'free_text', rawText: '减少5分钟'),
        );
        expect(capped.sessionMaxMinutes, 20);
        expect(estimatePlanMinutes(capped.exercises), lessThanOrEqualTo(20));

        // Explicit remainingMinutes wins without double subtraction.
        final explicitWins = await planner.adjust(
          plan33,
          const WorkoutAdjustmentRequest(
            type: 'shorten',
            remainingMinutes: 16,
            rawText: '缩短10分钟',
          ),
        );
        expect(explicitWins.sessionMaxMinutes, 16);
        expect(
          estimatePlanMinutes(explicitWins.exercises),
          lessThanOrEqualTo(16),
        );

        // Sub-item rest shortening must not trigger session shortening.
        final restOnly = await planner.adjust(
          plan33,
          const WorkoutAdjustmentRequest(
            type: 'free_text',
            rawText: '组间休息缩短1分钟',
          ),
        );
        expect(restOnly.title, isNot('缩短版训练'));
        expect(restOnly.sessionMaxMinutes, isNull);
        expect(restOnly.exercises, hasLength(3));
      },
    );

    test(
      'ApiClient.adjustPlan shares one computed relative target across cloud payload, validation, and local fallback without double subtracting',
      () async {
        SharedPreferences.setMockInitialValues({
          'access_token': 'rel_shorten_token_1234567890123456',
          'access_token_origin': 'https://api.test',
          'local_session_active': true,
        });

        final current = _sampleThreeExercisePlan(sessionMaxMinutes: 30);
        final sentPayloads = <Map<String, dynamic>>[];

        // Uncompleted exercises are item_2 + item_3 = 22 min; "缩短10分钟" -> 12 min.
        // Oversized cloud response (22 min uncompleted) must be rejected and
        // local fallback must use 12 min (not 12 - 10 = 2 -> 5).
        final overClient = MockClient((request) async {
          sentPayloads.add(jsonDecode(request.body) as Map<String, dynamic>);
          return _jsonResponse({
            'result_type': 'workout_plan',
            'request_id': 'req_rel_over',
            'source': 'ai',
            'plan': {
              'plan_id': 'p_rel_over',
              'title': '缩短版训练',
              'goal_summary': '精简',
              'coach_message': '已缩短',
              'estimated_minutes': 12,
              'exercises': [
                current.exercises[0].toJson(),
                current.exercises[1].toJson(),
                current.exercises[2].toJson(),
              ],
            },
          });
        });

        final fallback =
            await ApiClient(
              client: overClient,
              baseUrl: 'https://api.test',
            ).adjustPlan(
              current,
              type: 'free_text',
              rawText: '缩短10分钟',
              completedItemIds: const ['item_1'],
            );

        final sentAdj = sentPayloads.last['adjustment'] as Map<String, dynamic>;
        expect(sentAdj['remaining_minutes'], 12);
        expect(fallback.source, 'local_fallback');
        expect(fallback.sessionMaxMinutes, 12);
        expect(fallback.exercises.first.slug, 'leg_press');
        expect(fallback.exercises.first.sets, 4);
        final remainingAfterFallback = fallback.exercises.sublist(1);
        expect(
          estimatePlanMinutes(remainingAfterFallback),
          lessThanOrEqualTo(12),
        );
        // Should keep >5m of remaining work instead of double-subtracting down to 5m.
        expect(estimatePlanMinutes(remainingAfterFallback), greaterThan(5));

        // Compliant cloud response with uncompleted work <= 12m is accepted.
        final okClient = MockClient(
          (_) async => _jsonResponse({
            'result_type': 'workout_plan',
            'request_id': 'req_rel_ok',
            'source': 'ai',
            'plan': {
              'plan_id': 'p_rel_ok',
              'title': '缩短版训练',
              'goal_summary': '精简',
              'coach_message': '剩余约 11 分钟',
              'estimated_minutes': 22,
              'exercises': [
                current.exercises[0].toJson(),
                current.exercises[1].toJson(),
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
              rawText: '缩短10分钟',
              completedItemIds: const ['item_1'],
            );
        expect(accepted.source, 'ai');
        expect(accepted.sessionMaxMinutes, 12);
        expect(
          estimatePlanMinutes([accepted.exercises[1]]),
          lessThanOrEqualTo(12),
        );
      },
    );

    test(
      'unifies no-number time-shortage phrases to <=20m without relaxing shorter caps and keeps explicit hurry durations',
      () async {
        SharedPreferences.setMockInitialValues({
          'access_token': 'urgency_shorten_token_123456789012',
          'access_token_origin': 'https://api.test',
          'local_session_active': true,
        });

        final plan33 = _sampleThreeExercisePlan(sessionMaxMinutes: 40);
        final tighterPlan = _sampleThreeExercisePlan(sessionMaxMinutes: 15);

        for (final phrase in const ['时间不够', '来不及', '时间不多', '时间紧', '赶时间']) {
          final sentPayloads = <Map<String, dynamic>>[];
          final client = MockClient((request) async {
            sentPayloads.add(jsonDecode(request.body) as Map<String, dynamic>);
            return _jsonResponse({
              'result_type': 'workout_plan',
              'request_id': 'req_urg',
              'source': 'ai',
              'plan': {
                'plan_id': 'p_urg_over',
                'title': '今日全身训练',
                'goal_summary': '全身',
                'coach_message': '未缩时',
                'estimated_minutes': 33,
                'exercises': plan33.exercises.map((e) => e.toJson()).toList(),
              },
            });
          });
          final api = ApiClient(client: client, baseUrl: 'https://api.test');

          final shortened = await api.adjustPlan(
            plan33,
            type: 'free_text',
            rawText: phrase,
          );
          final sentAdj =
              sentPayloads.last['adjustment'] as Map<String, dynamic>;
          expect(sentAdj['remaining_minutes'], 20, reason: phrase);
          expect(shortened.source, 'local_fallback', reason: phrase);
          expect(shortened.sessionMaxMinutes, 20, reason: phrase);
          expect(
            estimatePlanMinutes(shortened.exercises),
            lessThanOrEqualTo(20),
            reason: phrase,
          );

          final preservedTight = await api.adjustPlan(
            tighterPlan,
            type: 'free_text',
            rawText: phrase,
          );
          final sentTightAdj =
              sentPayloads.last['adjustment'] as Map<String, dynamic>;
          expect(sentTightAdj['remaining_minutes'], 15, reason: phrase);
          expect(preservedTight.sessionMaxMinutes, 15, reason: phrase);
          expect(
            estimatePlanMinutes(preservedTight.exercises),
            lessThanOrEqualTo(15),
            reason: phrase,
          );
        }

        // Explicit hurry durations resolve to 15 rather than 20.
        for (final phrase in const ['赶时间练15分钟', '赶时间，练15分钟']) {
          final result = await planner.adjust(
            plan33,
            WorkoutAdjustmentRequest(type: 'free_text', rawText: phrase),
          );
          expect(result.sessionMaxMinutes, 15, reason: phrase);
          expect(
            estimatePlanMinutes(result.exercises),
            lessThanOrEqualTo(15),
            reason: phrase,
          );
        }
      },
    );
  });

  group('Co-occurring exercise/elapsed text with remaining time budget', () {
    test(
      'parses remaining minutes after negated or completed activity cues while preserving sub-item exclusions',
      () {
        const expected = <String, int>{
          '不要有氧只剩15分钟': 15,
          '不跑步只剩15分钟': 15,
          '热身完只剩15分钟': 15,
          '刚练了一组只剩15分钟': 15,
        };
        for (final entry in expected.entries) {
          expect(
            CheckInParser.parseRemainingMinutes(entry.key),
            entry.value,
            reason: entry.key,
          );
        }

        const excluded = <String>[
          '每组休息改成2分钟',
          '把有氧改成10分钟',
          '组间休息只剩两分钟',
          '已经练了20分钟，有点累',
          '多加15分钟有氧',
          '通勤40分钟，太累了',
        ];
        for (final phrase in excluded) {
          expect(
            CheckInParser.parseRemainingMinutes(phrase),
            isNull,
            reason: phrase,
          );
        }
      },
    );

    test(
      'LocalWorkoutPlanner.adjust applies both avoidance and time cap for combined clauses without shortening on rest/cardio edits',
      () async {
        const planWithCardio = WorkoutPlan(
          id: 'p_combo',
          title: '力量 + 有氧训练',
          goalSummary: '全身',
          coachMessage: '稳定',
          estimatedMinutes: 37,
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
              slug: 'incline_treadmill_walk',
              name: '跑步机快走',
              blockType: 'cardio',
              sets: 1,
              repsMin: 15,
              repsMax: 15,
              targetDurationSeconds: 900,
              restSeconds: 0,
              loadKg: 0,
              cue: '快走',
            ),
          ],
        );

        final noCardio15 = await planner.adjust(
          planWithCardio,
          const WorkoutAdjustmentRequest(
            type: 'free_text',
            rawText: '不要有氧只剩15分钟',
          ),
        );
        expect(noCardio15.sessionAvoidedFocus, contains('cardio'));
        expect(noCardio15.sessionMaxMinutes, 15);
        expect(noCardio15.exercises.any((e) => e.isCardio), isFalse);
        expect(
          estimatePlanMinutes(noCardio15.exercises),
          lessThanOrEqualTo(15),
        );

        final restEdit = await planner.adjust(
          planWithCardio,
          const WorkoutAdjustmentRequest(
            type: 'free_text',
            rawText: '组间休息只剩两分钟',
          ),
        );
        expect(restEdit.title, isNot('缩短版训练'));
        expect(restEdit.sessionMaxMinutes, isNull);
        expect(restEdit.exercises, hasLength(3));
      },
    );
  });

  group('Suffix avoidance degree-modifier false positives', () {
    test(
      'ignores degree modifiers while preserving true topic-first and prefix negations',
      () {
        const degreeModified = <String, List<String>>{
          '腿不要练太重': ['legs'],
          '有氧不要做太久': ['cardio'],
          '练胸和腿不想练太累': ['chest', 'legs'],
          '有氧不要太久': ['cardio'],
          '腿不要练得太重': ['legs'],
        };
        for (final entry in degreeModified.entries) {
          final parsed = CheckInParser.parse(entry.key);
          expect(parsed.avoidedFocus, isEmpty, reason: entry.key);
          expect(
            parsed.wantedFocus,
            unorderedEquals(entry.value),
            reason: entry.key,
          );
          expect(
            isAvoidCardioPreference(entry.key),
            isFalse,
            reason: entry.key,
          );
        }

        final trueNegations = <(String, List<String>, List<String>)>[
          ('腿部今天不能练', ['legs'], ['full_body']),
          ('今天腿先别练，来套核心', ['legs'], ['core']),
          ('不要有氧', ['cardio'], ['full_body']),
          ('腿部今天不能练只练胸', ['legs'], ['chest']),
        ];
        for (final (text, avoided, wanted) in trueNegations) {
          final parsed = CheckInParser.parse(text);
          expect(parsed.avoidedFocus, unorderedEquals(avoided), reason: text);
          expect(parsed.wantedFocus, unorderedEquals(wanted), reason: text);
        }
      },
    );

    test(
      'LocalWorkoutPlanner.adjust keeps legs on intensity modifier and avoids legs on true negation',
      () async {
        final plan = _sampleThreeExercisePlan();

        final lighterLegs = await planner.adjust(
          plan,
          const WorkoutAdjustmentRequest(type: 'free_text', rawText: '腿不要练太重'),
        );
        expect(lighterLegs.sessionAvoidedFocus, isEmpty);
        expect(
          lighterLegs.exercises.any((e) => muscleForExercise(e.slug) == '腿部'),
          isTrue,
        );
        expect(lighterLegs.exercises.first.loadKg, lessThan(80));

        final noLegsChest = await planner.adjust(
          plan,
          const WorkoutAdjustmentRequest(
            type: 'free_text',
            rawText: '腿部今天不能练只练胸',
          ),
        );
        expect(noLegsChest.sessionAvoidedFocus, contains('legs'));
        expect(
          noLegsChest.exercises.any((e) => muscleForExercise(e.slug) == '腿部'),
          isFalse,
        );
      },
    );
  });

  group('Same-day avoid-running preference and session persistence', () {
    test(
      'guards 特别跑步/分别跑步 false positives and preserves 不喜欢跑步 vs 不想跑步/不能跑步 semantics',
      () {
        expect(isAvoidRunningPreference('不喜欢跑步'), isTrue);
        expect(isAvoidRunningPreference('特别跑步'), isFalse);
        expect(isAvoidRunningPreference('分别跑步'), isFalse);
        expect(isAvoidRunningPreference('特别想跑步'), isFalse);

        final dislikeRun = CheckInParser.parse('今天 40 分钟，不喜欢跑步');
        expect(dislikeRun.avoidedFocus, isEmpty);
        expect(dislikeRun.wantedFocus, unorderedEquals(['full_body']));

        final explicitNoRun1 = CheckInParser.parse('今天 40 分钟，不想跑步');
        expect(explicitNoRun1.avoidedFocus, unorderedEquals(['cardio']));

        final explicitNoRun2 = CheckInParser.parse('今天 40 分钟，不能跑步');
        expect(explicitNoRun2.avoidedFocus, unorderedEquals(['cardio']));
      },
    );

    test(
      'WorkoutPlan sessionAvoidRunning roundtrips in cache, omits from wire JSON, and ignores untrusted envelope fields',
      () {
        const plan = WorkoutPlan(
          id: 'p_avoid_run',
          title: '今日全身训练',
          goalSummary: '全身',
          coachMessage: '稳定',
          estimatedMinutes: 30,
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
          sessionAvoidRunning: true,
        );

        final cachedJson = plan.toJson();
        expect(cachedJson['local_context'], {'avoid_running': true});
        final restored = _cacheRoundtrip(plan);
        expect(restored.sessionAvoidRunning, isTrue);

        final wireJson = plan.toJson(includeLocal: false);
        expect(wireJson.containsKey('local_context'), isFalse);

        // Malformed cache values default safely to false.
        final malformed = WorkoutPlan.fromJson({
          ...wireJson,
          'local_context': {'avoid_running': 'yes'},
        });
        expect(malformed.sessionAvoidRunning, isFalse);

        // External envelope local_context must never be trusted.
        final fromRemote = WorkoutPlan.fromEnvelope({
          'result_type': 'workout_plan',
          'source': 'ai',
          'plan': {
            ...wireJson,
            'local_context': {'avoid_running': true},
          },
        });
        expect(fromRemote.sessionAvoidRunning, isFalse);
      },
    );

    test(
      'same-day 不喜欢跑步 filters cloud candidates, validation, local generation, and subsequent adjustments without creating memories or leaking fields',
      () async {
        SharedPreferences.setMockInitialValues({});
        final store = FitRelayStore();
        final requests = <Map<String, dynamic>>[];
        var returnedExercises = <Map<String, dynamic>>[];

        final api = ApiClient(
          store: store,
          baseUrl: 'https://fit.test',
          client: MockClient((request) async {
            if (request.url.path == '/v1/installations') {
              return _jsonResponse({
                'installation_id': 'inst_day_no_run',
                'access_token': 'token_day_no_run_123456789012345',
              }, 201);
            }
            requests.add(jsonDecode(request.body) as Map<String, dynamic>);
            return _jsonResponse({
              'result_type': 'workout_plan',
              'request_id': 'req_day_no_run',
              'source': 'ai',
              'plan': {
                'plan_id': 'plan_day_no_run',
                'title': '今日训练',
                'goal_summary': '全身',
                'coach_message': '稳定',
                'estimated_minutes': 30,
                'exercises': returnedExercises,
              },
            });
          }),
        );

        await api.loginWithApiKey('ACCOUNT-SINGLE-DAY-NO-RUN');
        await store.toggleFrequentExercise('ex_run');
        await store.toggleFrequentExercise('incline_treadmill_walk');

        // 1. Same-day "不喜欢跑步" rejects cloud ex_run, excludes running from
        // outbound candidates/frequent, and persists sessionAvoidRunning locally.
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
        final rejectedRun = await api.generatePlan('今天 40 分钟，不喜欢跑步');
        final genReq = requests.last;
        final genCandidates =
            (genReq['available_exercise_slugs'] as List<dynamic>)
                .cast<String>();
        final genFrequent =
            ((genReq['frequent_exercise_slugs'] as List<dynamic>?) ?? const [])
                .cast<String>();
        expect(genCandidates.where(containsRunningWord), isEmpty);
        expect(genFrequent.where(containsRunningWord), isEmpty);
        expect(genFrequent, contains('incline_treadmill_walk'));
        expect(rejectedRun.source, 'local_fallback');
        expect(rejectedRun.sessionAvoidRunning, isTrue);
        expect(rejectedRun.exercises.any(isRunningExercise), isFalse);
        expect(await store.confirmedMemories(), isEmpty);

        // 2. Non-running cardio (incline_treadmill_walk) is still accepted.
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
        final acceptedWalk = _cacheRoundtrip(
          await api.generatePlan('今天 40 分钟，不喜欢跑步'),
        );
        expect(acceptedWalk.source, 'ai');
        expect(acceptedWalk.sessionAvoidRunning, isTrue);
        expect(
          acceptedWalk.exercises.map((e) => e.slug),
          contains('incline_treadmill_walk'),
        );
        expect(jsonEncode(acceptedWalk.toJson()), isNot(contains('不喜欢跑步')));

        // 3. Subsequent adjustment inherits sessionAvoidRunning across cache,
        // never sends local_context to cloud, and still rejects ex_run.
        returnedExercises = [
          acceptedWalk.exercises[0].toJson(),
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
        final adjusted = await api.adjustPlan(
          acceptedWalk,
          type: 'replace_exercise',
          targetItemId: 'item_2',
        );
        final adjReq = requests.last;
        final sentCurrentPlan = adjReq['current_plan'] as Map<String, dynamic>;
        final adjCandidates =
            (adjReq['available_exercise_slugs'] as List<dynamic>)
                .cast<String>();
        expect(sentCurrentPlan.containsKey('local_context'), isFalse);
        expect(adjCandidates.where(containsRunningWord), isEmpty);
        expect(adjusted.source, 'local_fallback');
        expect(adjusted.sessionAvoidRunning, isTrue);
        expect(adjusted.exercises.any(isRunningExercise), isFalse);
        expect(adjusted.exercises.any((e) => e.isCardio), isTrue);
        expect(await store.confirmedMemories(), isEmpty);

        // 4. LocalWorkoutPlanner.generate directly honors same-day 不喜欢跑步
        // while keeping non-running cardio even when treadmill walk is disliked.
        final localGen =
            (await planner.generate(
                      WorkoutPlanningContext(
                        profile: UserProfile(),
                        parsedCheckIn: CheckInParser.parse('今天 50 分钟，不喜欢跑步'),
                        memories: const [],
                        capabilities: const {},
                        muscleStates: const [],
                        frequentSlugs: const {'ex_run'},
                        dislikedSlugs: const {'incline_treadmill_walk'},
                      ),
                    )
                    as WorkoutPlanResult)
                .plan;
        expect(localGen.sessionAvoidRunning, isTrue);
        expect(localGen.exercises.any(isRunningExercise), isFalse);
        expect(localGen.exercises.any((e) => e.isCardio), isTrue);

        // 5. A fresh plan on the same account does not inherit single-day avoidRunning.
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
        final freshPlan = await api.generatePlan('今天 40 分钟，有氧');
        expect(freshPlan.source, 'ai');
        expect(freshPlan.sessionAvoidRunning, isFalse);
        expect(freshPlan.exercises.single.slug, 'ex_run');
      },
    );
  });
}
