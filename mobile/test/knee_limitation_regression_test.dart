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

void main() {
  test(
    'catalog tags leg curl, leg press variations and machine_leg_curl as knee_stress',
    () {
      const kneeStressSlugs = [
        'ex_lever_seated_leg_curl',
        'machine_leg_curl',
        'leg_press',
        'ex_sled_45_leg_press',
        'ex_lever_leg_extension',
        'lever_lying_leg_curl',
        'seated_leg_press',
      ];
      for (final slug in kneeStressSlugs) {
        expect(
          riskTagsForSlug(slug),
          contains('knee_stress'),
          reason: '$slug should be tagged with knee_stress',
        );
      }

      const customChineseCurl = ExerciseCatalogEntry(
        slug: 'custom_curl',
        sourceId: 'custom_1',
        name: '坐姿腿弯举',
        muscle: '腿部',
        equipment: ExerciseEquipment.machine,
        level: '入门友好',
        images: ['assets/exercises/machine_leg_curl.jpg'],
        instructions: [],
        cue: '',
        defaultLoadKg: 25,
      );
      expect(riskTagsForEntry(customChineseCurl), contains('knee_stress'));

      // Non-knee-stress staples remain unaffected.
      expect(
        riskTagsForSlug('machine_chest_press'),
        isNot(contains('knee_stress')),
      );
      expect(riskTagsForSlug('lat_pulldown'), isNot(contains('knee_stress')));
      expect(
        riskTagsForSlug('incline_treadmill_walk'),
        isNot(contains('knee_stress')),
      );
      expect(
        isExerciseBlocked(
          const WorkoutExercise(
            slug: 'incline_treadmill_walk',
            name: '跑步机快走',
            blockType: 'cardio',
            sets: 1,
            repsMin: 10,
            repsMax: 10,
            restSeconds: 0,
            loadKg: 0,
            cue: '',
          ),
          blockedTags: const {'knee_stress'},
        ),
        isFalse,
      );
    },
  );

  test(
    'selectCandidateExerciseSlugs honors knee constraint and never falls back to blocked exercises',
    () {
      final candidates = selectCandidateExerciseSlugs(
        avoidedAreas: const {},
        constraints: const {'膝盖'},
        preferences: const ['machine_training'],
        wantedFocus: const ['full_body'],
        avoidedFocus: const [],
        frequentSlugs: const {'ex_lever_seated_leg_curl', 'machine_leg_curl'},
      );
      expect(candidates, isNotEmpty);
      expect(candidates, isNot(contains('ex_lever_seated_leg_curl')));
      expect(candidates, isNot(contains('machine_leg_curl')));
      expect(candidates, isNot(contains('leg_press')));
      expect(candidates, isNot(contains('ex_sled_45_leg_press')));
      for (final slug in candidates) {
        expect(
          riskTagsForSlug(slug),
          isNot(contains('knee_stress')),
          reason: '$slug leaked through knee constraint',
        );
      }

      // If every catalog exercise is blocked or disliked, return empty rather than leaking blocked items.
      final allSlugs = {
        ...exerciseNames.keys,
        ...exerciseCatalog.map((e) => e.slug),
      };
      final exhausted = selectCandidateExerciseSlugs(
        avoidedAreas: const {'膝盖'},
        constraints: const {'膝盖'},
        preferences: const [],
        wantedFocus: const [],
        avoidedFocus: const [
          'chest',
          'back',
          'shoulders',
          'arms',
          'core',
          'cardio',
        ],
        dislikedSlugs: allSlugs
            .where((s) => !riskTagsForSlug(s).contains('knee_stress'))
            .toSet(),
      );
      expect(exhausted, isEmpty);
    },
  );

  test(
    'LocalWorkoutPlanner skips leg curl/press for profile knee limitation and does not fill with blocked fallback',
    () async {
      const planner = LocalWorkoutPlanner();
      final result = await planner.generate(
        WorkoutPlanningContext(
          profile: UserProfile(limitation: '膝盖'),
          parsedCheckIn: CheckInParser.parse('今天 40 分钟'),
          memories: const [],
          capabilities: const {},
          muscleStates: const [],
          frequentSlugs: const {
            'ex_lever_seated_leg_curl',
            'machine_leg_curl',
            'leg_press',
          },
        ),
      );
      expect(result, isA<WorkoutPlanResult>());
      final plan = (result as WorkoutPlanResult).plan;
      expect(plan.exercises, isNotEmpty);
      for (final ex in plan.exercises) {
        expect(
          isExerciseBlocked(ex, blockedTags: const {'knee_stress'}),
          isFalse,
          reason: '${ex.slug} (${ex.name}) violates knee limitation',
        );
      }

      // Exhaust all non-knee-stress exercises -> planner must not pick a knee-stress fallback.
      final nonKneeSlugs = {
        ...exerciseNames.keys,
        ...exerciseCatalog.map((e) => e.slug),
      }.where((s) => !riskTagsForSlug(s).contains('knee_stress')).toSet();
      final emptyResult = await planner.generate(
        WorkoutPlanningContext(
          profile: UserProfile(limitation: '膝盖'),
          parsedCheckIn: CheckInParser.parse('今天 40 分钟，不做有氧'),
          memories: const [],
          capabilities: const {},
          muscleStates: const [],
          dislikedSlugs: nonKneeSlugs,
        ),
      );
      final emptyPlan = (emptyResult as WorkoutPlanResult).plan;
      expect(emptyPlan.exercises, isEmpty);
    },
  );

  test(
    'ApiClient rejects online AI plan violating profile limitation after hydration and explicit avoided areas',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': 'https://api.test',
        'profile_limitation': '膝盖',
      });
      final store = FitRelayStore();
      await store.saveExercisePreset(
        slug: 'ex_lever_seated_leg_curl',
        loadKg: 35,
        sets: 4,
        restSeconds: 75,
      );

      Map<String, dynamic>? sentBody;
      Object? fallbackError;
      final client = MockClient((request) async {
        sentBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_knee_ai',
            'source': 'ai',
            'plan': {
              'plan_id': 'plan_knee_ai',
              'title': '今日训练',
              'goal_summary': '全身力量',
              'coach_message': '控制节奏',
              'estimated_minutes': 40,
              'exercises': [
                {
                  'item_id': 'item_1',
                  'exercise_slug': 'ex_lever_seated_leg_curl',
                  'name': '坐姿腿弯举',
                  'sets': 4,
                  'reps_min': 10,
                  'reps_max': 12,
                  'rest_seconds': 90,
                  'cue': '保持稳定',
                },
                {
                  'item_id': 'item_2',
                  'exercise_slug': 'machine_chest_press',
                  'name': '器械推胸',
                  'sets': 4,
                  'reps_min': 10,
                  'reps_max': 12,
                  'rest_seconds': 90,
                  'cue': '肩胛稳定',
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final api = ApiClient(
        client: client,
        baseUrl: 'https://api.test',
        store: store,
        onFallback: (err) => fallbackError = err,
      );
      final plan = await api.generatePlan('今天 40 分钟');

      final available = (sentBody?['available_exercise_slugs'] as List<dynamic>)
          .cast<String>();
      expect(available, isNot(contains('ex_lever_seated_leg_curl')));
      expect(available, isNot(contains('machine_leg_curl')));
      expect(available, isNot(contains('leg_press')));

      expect(fallbackError, isA<ApiException>());
      expect(plan.source, 'local_fallback');
      expect(plan.fallbackNotice, contains('本地规则'));
      expect(
        plan.exercises.any(
          (ex) => isExerciseBlocked(ex, blockedTags: const {'knee_stress'}),
        ),
        isFalse,
      );

      // Explicit avoided area (painAreas) without profile limitation is also enforced.
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': 'https://api.test',
        'profile_limitation': '暂无',
      });
      final explicitPainResult = await ApiClient(
        client: client,
        baseUrl: 'https://api.test',
      ).generatePlanResult('今天 40 分钟', painAreas: const ['膝盖']);
      final explicitPainPlan = (explicitPainResult as WorkoutPlanResult).plan;
      expect(explicitPainPlan.source, 'local_fallback');
      expect(
        explicitPainPlan.exercises.any(
          (ex) => isExerciseBlocked(ex, blockedTags: const {'knee_stress'}),
        ),
        isFalse,
      );

      final explicitAvoidedFocusResult = await ApiClient(
        client: client,
        baseUrl: 'https://api.test',
      ).generatePlanResult('今天 40 分钟', avoidedFocus: const ['legs']);
      final explicitAvoidedFocusPlan =
          (explicitAvoidedFocusResult as WorkoutPlanResult).plan;
      expect(explicitAvoidedFocusPlan.source, 'local_fallback');
      expect(
        explicitAvoidedFocusPlan.exercises.every(
          (ex) => muscleForExercise(ex.slug) != '腿部',
        ),
        isTrue,
      );
    },
  );

  test(
    'ApiClient.adjustPlan rejects blocked AI adjustment, preserves completed items, and drops unreplaceable blocked items',
    () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': 'https://api.test',
        'profile_limitation': '膝盖',
      });
      const currentPlan = WorkoutPlan(
        id: 'plan_adj_1',
        title: '今日训练',
        goalSummary: '全身力量',
        coachMessage: '控制节奏',
        estimatedMinutes: 40,
        source: 'ai',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 30,
            cue: '肩胛稳定',
          ),
          WorkoutExercise(
            itemId: 'item_2',
            slug: 'lat_pulldown',
            name: '高位下拉',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 40,
            cue: '拉向锁骨',
          ),
        ],
      );

      Object? fallbackError;
      final client = MockClient((_) async {
        return http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_adj_knee',
            'source': 'ai',
            'plan': {
              'plan_id': 'plan_adj_1',
              'title': '今日训练',
              'goal_summary': '全身力量',
              'coach_message': '已调整',
              'estimated_minutes': 40,
              'exercises': [
                currentPlan.exercises[0].toJson(),
                {
                  'item_id': 'item_2',
                  'exercise_slug': 'machine_leg_curl',
                  'name': '坐姿腿弯举',
                  'sets': 4,
                  'reps_min': 10,
                  'reps_max': 12,
                  'rest_seconds': 75,
                  'cue': '控制回程',
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final adjusted =
          await ApiClient(
            client: client,
            baseUrl: 'https://api.test',
            onFallback: (err) => fallbackError = err,
          ).adjustPlan(
            currentPlan,
            type: 'replace_exercise',
            targetItemId: 'item_2',
            completedItemIds: const ['item_1'],
          );

      expect(fallbackError, isA<ApiException>());
      expect(adjusted.source, 'local_fallback');
      expect(adjusted.exercises.first.slug, 'machine_chest_press');
      expect(
        adjusted.exercises
            .skip(1)
            .any(
              (ex) => isExerciseBlocked(ex, blockedTags: const {'knee_stress'}),
            ),
        isFalse,
      );

      // Local adjust drops blocked uncompleted exercise if no safe replacement exists.
      const planner = LocalWorkoutPlanner();
      final nonKneeSlugs = {
        ...exerciseNames.keys,
        ...exerciseCatalog.map((e) => e.slug),
      }.where((s) => !riskTagsForSlug(s).contains('knee_stress')).toSet();
      const blockedPlan = WorkoutPlan(
        id: 'plan_adj_2',
        title: '今日训练',
        goalSummary: '',
        coachMessage: '',
        estimatedMinutes: 20,
        source: 'ai',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'ex_lever_seated_leg_curl',
            name: '坐姿腿弯举',
            sets: 4,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 75,
            loadKg: 25,
            cue: '',
          ),
        ],
      );
      final filtered = await planner.adjust(
        blockedPlan,
        const WorkoutAdjustmentRequest(type: 'avoid_area', avoidArea: '膝盖'),
        constraints: const {'膝盖'},
        dislikedSlugs: nonKneeSlugs,
      );
      expect(filtered.exercises, isEmpty);
    },
  );
}
