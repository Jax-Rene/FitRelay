import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/checkin_parser.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';

class _PresetStubStore extends FitRelayStore {
  _PresetStubStore(this._presets);

  final Map<String, ExerciseTrainingPreset> _presets;

  @override
  Future<Map<String, ExerciseTrainingPreset>> loadExercisePresets() async =>
      _presets;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const planner = LocalWorkoutPlanner();

  Map<String, ExerciseTrainingPreset> allPresets({
    int? sets,
    int? restSeconds,
    double? loadKg,
  }) => {
    for (final slug in {
      ...exerciseNames.keys,
      ...exerciseCatalog.map((e) => e.slug),
    })
      slug: ExerciseTrainingPreset(
        exerciseSlug: slug,
        sets: sets,
        restSeconds: restSeconds,
        loadKg: loadKg,
        updatedAtMs: 1,
      ),
  };

  test(
    'LocalWorkoutPlanner fits budget across durations, rests, cardio prefs, and environments',
    () async {
      final presetConfigs = <Map<String, ExerciseTrainingPreset>>[
        const {},
        allPresets(sets: 5, restSeconds: 180, loadKg: 42.5),
        allPresets(sets: 6, restSeconds: 300, loadKg: 55),
      ];
      final checkins = [
        (suffix: '想练胸和背', explicitCardio: false, avoidCardio: false),
        (suffix: '力量加有氧', explicitCardio: true, avoidCardio: false),
        (suffix: '不想练有氧', explicitCardio: false, avoidCardio: true),
      ];

      for (final env in const ['商业健身房', '居家训练']) {
        for (final minutes in const [10, 15, 30, 34, 35, 50]) {
          for (final presets in presetConfigs) {
            for (final item in checkins) {
              final result = await planner.generate(
                WorkoutPlanningContext(
                  profile: UserProfile(defaultEnvironment: env),
                  parsedCheckIn: CheckInParser.parse(
                    '今天$minutes分钟，${item.suffix}',
                  ),
                  memories: const [],
                  capabilities: const {},
                  muscleStates: const [],
                  exercisePresets: presets,
                ),
              );
              final plan = (result as WorkoutPlanResult).plan;
              final actualMinutes = estimatePlanMinutes(plan.exercises);
              final reason =
                  'env=$env min=$minutes presets=${presets.isNotEmpty} ${item.suffix}';

              expect(plan.exercises, isNotEmpty, reason: reason);
              expect(
                plan.exercises.every((e) => e.sets >= 1),
                isTrue,
                reason: reason,
              );
              expect(actualMinutes, lessThanOrEqualTo(minutes), reason: reason);
              expect(plan.estimatedMinutes, actualMinutes, reason: reason);

              // Remembered rest and load must remain untouched.
              for (final ex in plan.exercises.where((e) => !e.isCardio)) {
                final preset = presets[ex.slug];
                if (preset?.restSeconds != null) {
                  expect(ex.restSeconds, preset!.restSeconds, reason: reason);
                }
                if (preset?.loadKg != null) {
                  expect(ex.loadKg, preset!.loadKg, reason: reason);
                }
              }

              final hasCardio = plan.exercises.any((e) => e.isCardio);
              if (item.avoidCardio || minutes < 35) {
                expect(hasCardio, isFalse, reason: reason);
                expect(plan.title, isNot(contains('有氧')), reason: reason);
              }
              if (item.explicitCardio && minutes >= 35) {
                expect(hasCardio, isTrue, reason: reason);
                expect(plan.title, '力量 + 有氧训练', reason: reason);
              }
              if (!hasCardio) {
                expect(plan.title, isNot(contains('有氧')), reason: reason);
              }
            }
          }
        }
      }
    },
  );

  test(
    'LocalWorkoutPlanner preserves empty plan semantics when all exercises are disliked',
    () async {
      final allSlugs = {
        ...exerciseNames.keys,
        ...exerciseCatalog.map((e) => e.slug),
      };
      final result = await planner.generate(
        WorkoutPlanningContext(
          profile: UserProfile(),
          parsedCheckIn: CheckInParser.parse('今天 20 分钟'),
          memories: const [],
          capabilities: const {},
          muscleStates: const [],
          dislikedSlugs: allSlugs,
        ),
      );
      final plan = (result as WorkoutPlanResult).plan;
      expect(plan.exercises, isEmpty);
      expect(plan.estimatedMinutes, 0);
      expect(plan.title, isNot(contains('有氧')));
    },
  );

  test(
    'ApiClient.generatePlanResult rejects nominal or post-preset over-budget AI plans and keeps compliant ones',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'budget_reg_token_12345678901234567890',
        'access_token_origin': 'https://api.test',
        'local_session_active': true,
      });

      // 1. Nominal estimated_minutes exceeds requested 15 minutes.
      final nominalOverClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_nom',
            'source': 'repaired_ai',
            'plan': {
              'plan_id': 'p_nom',
              'title': '短时力量',
              'goal_summary': '短时',
              'coach_message': '控制节奏',
              'estimated_minutes': 25,
              'exercises': [
                {
                  'exercise_slug': 'machine_chest_press',
                  'sets': 2,
                  'reps_min': 10,
                  'reps_max': 12,
                  'rest_seconds': 60,
                  'cue': '稳定',
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      final nominalFallback = await ApiClient(
        client: nominalOverClient,
        baseUrl: 'https://api.test',
      ).generatePlan('今天 15 分钟');
      expect(nominalFallback.source, 'local_fallback');
      expect(nominalFallback.fallbackNotice, contains('超出'));
      expect(nominalFallback.fallbackNotice, contains('本地规则'));
      expect(
        estimatePlanMinutes(nominalFallback.exercises),
        lessThanOrEqualTo(15),
      );
      expect(nominalFallback.estimatedMinutes, lessThanOrEqualTo(15));

      // 2. Post-preset rest causes real duration to exceed 10 minutes while nominal stays 10.
      final store = _PresetStubStore({
        'machine_chest_press': const ExerciseTrainingPreset(
          exerciseSlug: 'machine_chest_press',
          restSeconds: 180,
          updatedAtMs: 1,
        ),
      });
      final presetOverClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_preset_over',
            'source': 'ai',
            'plan': {
              'plan_id': 'p_preset',
              'title': '短时力量',
              'goal_summary': '短时',
              'coach_message': '控制节奏',
              'estimated_minutes': 10,
              'exercises': [
                {
                  'exercise_slug': 'machine_chest_press',
                  'sets': 3,
                  'reps_min': 10,
                  'reps_max': 12,
                  'rest_seconds': 60,
                  'cue': '稳定',
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      final presetFallback = await ApiClient(
        client: presetOverClient,
        baseUrl: 'https://api.test',
        store: store,
      ).generatePlan('今天 10 分钟');
      expect(presetFallback.source, 'local_fallback');
      expect(presetFallback.fallbackNotice, contains('超出'));
      expect(
        estimatePlanMinutes(presetFallback.exercises),
        lessThanOrEqualTo(10),
      );
      expect(presetFallback.estimatedMinutes, lessThanOrEqualTo(10));

      // 3. Compliant AI plan preserves source and estimatedMinutes.
      final okClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_ok',
            'source': 'repaired_ai',
            'plan': {
              'plan_id': 'p_ok',
              'title': '今日训练',
              'goal_summary': '稳步完成',
              'coach_message': '保持控制',
              'estimated_minutes': 28,
              'exercises': [
                {
                  'exercise_slug': 'lat_pulldown',
                  'sets': 3,
                  'reps_min': 10,
                  'reps_max': 12,
                  'rest_seconds': 90,
                  'cue': '稳定',
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      final okPlan = await ApiClient(
        client: okClient,
        baseUrl: 'https://api.test',
      ).generatePlan('今天 30 分钟');
      expect(okPlan.source, 'repaired_ai');
      expect(okPlan.estimatedMinutes, 28);
    },
  );

  test(
    'ApiClient.adjustPlan shorten validates only uncompleted slots and preserves completed work on fallback',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'budget_adj_token_12345678901234567890',
        'access_token_origin': 'https://api.test',
        'local_session_active': true,
      });

      const current = WorkoutPlan(
        id: 'p_curr',
        title: '今日全身训练',
        goalSummary: '全身',
        coachMessage: '稳定',
        estimatedMinutes: 35,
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

      // 1. Completed slot is 21m, uncompleted slot is 10m <= remainingMinutes(10):
      // must NOT double-count completed slot, so AI plan is accepted.
      final compliantClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_adj_ok',
            'source': 'ai',
            'plan': {
              'plan_id': 'p_adj_ok',
              'title': '缩短版训练',
              'goal_summary': '精简剩余',
              'coach_message': '剩余约 10 分钟',
              'estimated_minutes': 31,
              'exercises': [
                current.exercises[0].toJson(),
                current.exercises[1].copyWith(sets: 2).toJson(),
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      final accepted =
          await ApiClient(
            client: compliantClient,
            baseUrl: 'https://api.test',
          ).adjustPlan(
            current,
            type: 'shorten',
            remainingMinutes: 10,
            completedItemIds: const ['item_1'],
            completedExerciseIndices: const {0},
          );
      expect(accepted.source, 'ai');
      expect(accepted.exercises.length, 2);
      expect(accepted.exercises[0].sets, 5);
      expect(accepted.exercises[1].sets, 2);

      // 2. Uncompleted slot alone is 21m > remainingMinutes(10):
      // falls back locally while preserving completed slot and user load/rest.
      final overClient = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_adj_over',
            'source': 'ai',
            'plan': {
              'plan_id': 'p_adj_over',
              'title': '缩短版训练',
              'goal_summary': '精简剩余',
              'coach_message': '剩余约 10 分钟',
              'estimated_minutes': 10,
              'exercises': [
                current.exercises[0].toJson(),
                current.exercises[1].toJson(),
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      final fallenBack =
          await ApiClient(
            client: overClient,
            baseUrl: 'https://api.test',
          ).adjustPlan(
            current,
            type: 'shorten',
            remainingMinutes: 10,
            completedItemIds: const ['item_1'],
            completedExerciseIndices: const {0},
          );
      expect(fallenBack.source, 'local_fallback');
      expect(fallenBack.fallbackNotice, contains('本地规则'));
      expect(fallenBack.exercises.length, 2);
      expect(fallenBack.exercises[0].slug, 'leg_press');
      expect(fallenBack.exercises[0].sets, 5);
      expect(fallenBack.exercises[0].loadKg, 80);
      expect(fallenBack.exercises[1].loadKg, 45);
      expect(fallenBack.exercises[1].restSeconds, 180);
      expect(
        estimatePlanMinutes([fallenBack.exercises[1]]),
        lessThanOrEqualTo(10),
      );
    },
  );
}
