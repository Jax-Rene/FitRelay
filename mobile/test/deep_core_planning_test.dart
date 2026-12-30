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

const requestText = '我想练普拉提深层肌肉';
const planner = LocalWorkoutPlanner();

Future<WorkoutPlan> offline({
  String text = requestText,
  int minutes = 40,
  int energy = 4,
  Set<String> disliked = const {},
}) async {
  final result = await planner.generate(
    WorkoutPlanningContext(
      profile: UserProfile(spokenIntroduction: '平时偏好器械和有氧'),
      parsedCheckIn: CheckInParser.parse(
        text,
        overrideMinutes: minutes,
        overrideEnergy: energy,
      ),
      memories: const [],
      capabilities: const {},
      muscleStates: const [],
      frequentSlugs: const {'leg_press', 'machine_chest_press'},
      dislikedSlugs: disliked,
      exercisePresets: const {
        'ex_dead_bug': ExerciseTrainingPreset(
          exerciseSlug: 'ex_dead_bug',
          sets: 6,
          loadKg: 10,
          updatedAtMs: 1,
        ),
      },
    ),
  );
  return (result as WorkoutPlanResult).plan;
}

void checkMatPlan(WorkoutPlan plan, int budget) {
  expect(plan.trainingStyle, TrainingStyle.matPilates);
  expect(plan.title, contains('普拉提'));
  expect(plan.exercises, isNotEmpty);
  expect(plan.exercises.map((e) => e.slug), contains('ex_pelvic_tilt'));
  var seconds = 0;
  for (final ex in plan.exercises) {
    expect(ex.isCardio, isFalse);
    expect(ex.blockType, 'core');
    expect(isHomeBodyweightExerciseSlug(ex.slug), isTrue);
    expect(ex.loadKg, 0);
    expect(ex.sets, inInclusiveRange(1, 3));
    expect(ex.targetDurationSeconds, inInclusiveRange(30, 75));
    expect(ex.cue, contains('呼'));
    seconds +=
        ex.targetDurationSeconds! * ex.sets + ex.restSeconds * (ex.sets - 1);
  }
  expect(seconds, lessThanOrEqualTo(budget * 60));
  expect(plan.estimatedMinutes, estimatePlanMinutes(plan.exercises));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'offline time, exercise choices and intensity respect the current goal',
    () async {
      for (final minutes in [10, 11, 15, 20, 25, 40, 60, 100]) {
        checkMatPlan(await offline(minutes: minutes), minutes);
      }
      final gentle = await offline(energy: 2);
      expect(gentle.exercises.every((ex) => ex.sets <= 2), isTrue);
      final core = await offline(text: '今天练腹横肌');
      expect(core.trainingStyle, TrainingStyle.deepCore);
      expect(core.title, isNot(contains('普拉提')));
    },
  );

  test(
    'blocked, avoided and conflicting requests never add unrelated lifts',
    () async {
      final filtered = await offline(
        text: '普拉提，不练腿，不做有氧',
        disliked: {'ex_dead_bug'},
      );
      expect(filtered.exercises, isNotEmpty);
      expect(
        filtered.exercises.every(
          (ex) => ex.primaryMuscle == '核心' && ex.slug != 'ex_dead_bug',
        ),
        isTrue,
      );
      final conflict = await offline(text: '普拉提，避开核心');
      expect(conflict.exercises, isEmpty);
      expect(conflict.estimatedMinutes, 0);
      expect(conflict.coachMessage, contains('没有匹配'));
      final highRisk = await ApiClient().generatePlanResult('胸痛，想练普拉提');
      expect(highRisk, isA<StopGuidanceResult>());
    },
  );

  test(
    'a restored mat plan keeps completed items and exclusions when shortened',
    () async {
      final cached = WorkoutPlan.fromJson((await offline()).toJson());
      expect(
        cached.toJson(includeLocal: false),
        isNot(contains('local_context')),
      );
      final shorter = await planner.adjust(
        cached,
        const WorkoutAdjustmentRequest(
          type: 'shorten',
          remainingMinutes: 5,
          rawText: '不练腿',
        ),
        completedExerciseIndices: const {0},
      );
      expect(shorter.exercises.first, same(cached.exercises.first));
      expect(shorter.trainingStyle, TrainingStyle.matPilates);
      final rest = shorter.exercises.skip(1).toList();
      expect(rest, isNotEmpty);
      expect(
        rest.every((ex) => ex.isTimed && ex.primaryMuscle == '核心'),
        isTrue,
      );
      expect(estimatePlanMinutes(rest), lessThanOrEqualTo(5));
    },
  );

  for (final scenario in [
    'valid',
    'wrong slug',
    'wrong block',
    'wrong load',
    'timeout',
    'legacy fallback',
  ]) {
    test('online mat request and response with $scenario', () async {
      SharedPreferences.setMockInitialValues({
        'access_token': 'sample_mat_test_session_123456789',
        'access_token_origin': 'https://api.test',
        'local_session_active': true,
      });
      Map<String, dynamic>? sent;
      final api = ApiClient(
        baseUrl: 'https://api.test',
        client: MockClient((request) async {
          sent = jsonDecode(request.body) as Map<String, dynamic>;
          if (scenario == 'timeout') return http.Response('{}', 503);
          final exercises = [
            for (final slug in [
              'ex_pelvic_tilt',
              'ex_dead_bug',
              scenario == 'wrong slug'
                  ? 'leg_press'
                  : 'ex_pelvic_tilt_into_bridge',
            ])
              {
                'exercise_slug': slug,
                'block_type': scenario == 'wrong block' ? 'strength' : 'core',
                'sets': 2,
                'rest_seconds': 20,
                'target_duration_seconds': 60,
                if (scenario == 'wrong load') 'suggested_load_kg': 25,
                'cue': '呼气时控制骨盆',
              },
          ];
          return http.Response(
            jsonEncode({
              'result_type': 'workout_plan',
              'source': scenario == 'legacy fallback'
                  ? 'deterministic_fallback'
                  : 'ai',
              'plan': {
                'plan_id': 'online',
                'title': '普拉提',
                'goal_summary': '深层核心',
                'coach_message': '保持呼吸顺畅',
                'estimated_minutes': 7,
                'session_type': 'mixed',
                'exercises': exercises,
              },
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      final plan = await api.generatePlan('20分钟，$requestText');
      expect(sent?['checkin']['training_style'], 'mat_pilates');
      expect(sent?['checkin']['wanted_focus'], ['core']);
      expect(sent?['available_exercise_slugs'], contains('ex_dead_bug'));
      expect(sent?['available_exercise_slugs'], isNot(contains('leg_press')));
      expect(sent, isNot(contains('preferred_sets_per_exercise')));
      expect(sent?['exercise_capabilities'], isEmpty);
      expect(plan.source, scenario == 'valid' ? 'ai' : 'local_fallback');
      checkMatPlan(plan, 20);
    });
  }
}
