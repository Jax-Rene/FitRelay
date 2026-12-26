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
  TestWidgetsFlutterBinding.ensureInitialized();

  void expectHomeExercises(Iterable<String> slugs) {
    expect(slugs, isNotEmpty);
    for (final slug in slugs) {
      final entry = catalogEntryForSlug(slug);
      expect(entry?.equipment, ExerciseEquipment.bodyweight, reason: slug);
      // A bodyweight label alone does not rule out a bench or a pull-up bar.
      expect(slug, isNot(matches(r'bench|pull_up|chin_up|hanging|dips_floor')));
      expect(
        hasChineseCharacters(exerciseDisplayName(slug)),
        isTrue,
        reason: slug,
      );
    }
  }

  test(
    'home rules handle frequent machines, no-equipment substitutes and cardio',
    () async {
      for (final text in ['今天练全身 40 分钟', '25 分钟力量加有氧', '40 分钟，不想练腿']) {
        final result = await const LocalWorkoutPlanner().generate(
          WorkoutPlanningContext(
            profile: UserProfile(defaultEnvironment: '居家训练'),
            parsedCheckIn: CheckInParser.parse(text),
            daysSinceLastWorkout: 1,
            memories: const [],
            capabilities: const {},
            muscleStates: const [],
            frequentSlugs: const {
              'machine_chest_press',
              'ex_pull_up',
              'leg_press',
            },
            dislikedSlugs: const {'push_up'},
          ),
        );
        expect(result, isA<WorkoutPlanResult>());
        final slugs = (result as WorkoutPlanResult).plan.exercises.map(
          (e) => e.slug,
        );
        expectHomeExercises(slugs);
        expect(slugs, isNot(contains('push_up')));
        if (text.contains('不想练腿')) {
          expect(slugs.map(muscleForExercise), isNot(contains('腿部')));
        }
      }
    },
  );

  test(
    'home filters requests and rejects machine responses without changing gym preferences',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = FitRelayStore();
      final requests = <Map<String, dynamic>>[];
      var responseSlug = 'leg_press';
      http.Response json(Map<String, dynamic> body, [int status = 200]) =>
          http.Response(
            jsonEncode(body),
            status,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
      final api = ApiClient(
        store: store,
        baseUrl: 'https://fit.test',
        client: MockClient((request) async {
          if (request.url.path == '/v1/installations') {
            return json({
              'installation_id': 'installation',
              'access_token': 'token_for_local_environment_tests',
            }, 201);
          }
          requests.add(jsonDecode(request.body) as Map<String, dynamic>);
          return json({
            'result_type': 'workout_plan',
            'source': 'ai',
            'plan': {
              'plan_id': 'test_plan',
              'title': '测试计划',
              'goal_summary': '测试',
              'coach_message': '测试',
              'estimated_minutes': 20,
              'exercises': [
                {
                  'item_id': 'one',
                  'exercise_slug': responseSlug,
                  'sets': 3,
                  'reps_min': 10,
                  'reps_max': 12,
                  'rest_seconds': 90,
                },
              ],
            },
          });
        }),
      );
      await api.loginWithApiKey('ENVIRONMENT-TEST');
      await store.saveProfile(UserProfile(defaultEnvironment: '居家训练'));
      final home = await api.generatePlan('今天 20 分钟');
      expectHomeExercises(
        requests.single['available_exercise_slugs'].cast<String>(),
      );
      expect(requests.single['disliked_exercise_slugs'] ?? [], isEmpty);
      expectHomeExercises(home.exercises.map((e) => e.slug));

      responseSlug = 'ex_pull_up';
      final adjusted = await api.adjustPlan(
        home,
        type: 'shorten',
        remainingMinutes: 15,
      );
      expectHomeExercises(
        requests.last['available_exercise_slugs'].cast<String>(),
      );
      expectHomeExercises(adjusted.exercises.map((e) => e.slug));

      responseSlug = 'leg_press';
      await store.saveProfile(UserProfile());
      final gym = await api.generatePlan('今天 20 分钟');
      expect(requests.last['available_exercise_slugs'], contains('leg_press'));
      expect(gym.source, 'ai');
      expect(gym.exercises.single.slug, 'leg_press');
    },
  );
}
