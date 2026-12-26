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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a short local plan fits even with remembered long rests', () async {
    const planner = LocalWorkoutPlanner();
    final presets = {
      for (final e in exerciseCatalog)
        e.slug: ExerciseTrainingPreset(
          exerciseSlug: e.slug,
          sets: 5,
          restSeconds: 180,
          updatedAtMs: 1,
        ),
    };
    for (final minutes in [10, 15, 35]) {
      final result = await planner.generate(
        WorkoutPlanningContext(
          profile: UserProfile(defaultEnvironment: '居家训练'),
          parsedCheckIn: CheckInParser.parse('今天只有$minutes分钟，力量加有氧'),
          memories: const [],
          capabilities: const {},
          muscleStates: const [],
          exercisePresets: presets,
        ),
      );
      final plan = (result as WorkoutPlanResult).plan;
      expect(plan.exercises, isNotEmpty);
      expect(estimatePlanMinutes(plan.exercises), lessThanOrEqualTo(minutes));
      expect(plan.estimatedMinutes, lessThanOrEqualTo(minutes));
      expect(
        plan.exercises
            .where((e) => !e.isCardio)
            .every((e) => e.restSeconds == 180),
        isTrue,
      );
      if (minutes == 35) expect(plan.exercises.any((e) => e.isCardio), isTrue);
    }
  });

  const oversized = WorkoutPlan(
    id: 'plan',
    title: '力量训练',
    goalSummary: '',
    coachMessage: '',
    estimatedMinutes: 10,
    source: 'ai',
    exercises: [
      WorkoutExercise(
        itemId: 'one',
        slug: 'leg_press',
        name: '腿举',
        sets: 5,
        repsMin: 10,
        repsMax: 12,
        restSeconds: 180,
        loadKg: 0,
        cue: '',
      ),
    ],
  );
  for (final adjust in [false, true]) {
    test(
      'check the work behind an online time estimate, adjust=$adjust',
      () async {
        SharedPreferences.setMockInitialValues({
          'access_token': 'sample_budget_test_session_123456789',
          'access_token_origin': 'https://api.test',
          'local_session_active': true,
        });
        String? endpoint;
        final api = ApiClient(
          baseUrl: 'https://api.test',
          client: MockClient((request) async {
            endpoint = request.url.path;
            return http.Response(
              jsonEncode({
                'result_type': 'workout_plan',
                'source': 'ai',
                'request_id': 'time_budget',
                'plan': oversized.toJson(),
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
        );
        final plan = adjust
            ? await api.adjustPlan(
                oversized,
                type: 'shorten',
                remainingMinutes: 10,
              )
            : await api.generatePlan('今天只有10分钟');
        expect(endpoint, adjust ? '/v1/coach/adjustments' : '/v1/coach/plans');
        expect(plan.exercises, isNotEmpty);
        expect(estimatePlanMinutes(plan.exercises), lessThanOrEqualTo(10));
        expect(plan.estimatedMinutes, lessThanOrEqualTo(10));
      },
    );
  }
}
