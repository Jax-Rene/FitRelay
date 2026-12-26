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
      for (final text in ['今天练全身 40 分钟', '40 分钟力量加有氧', '40 分钟，不想练腿']) {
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
        final plan = (result as WorkoutPlanResult).plan;
        final slugs = plan.exercises.map((e) => e.slug).toList();
        expectHomeExercises(slugs);
        expect(slugs, isNot(contains('push_up')));
        if (text.contains('有氧')) {
          expect(slugs, contains(homeBodyweightCardioSlug));
          expect(
            plan.exercises.any(
              (e) => e.slug == homeBodyweightCardioSlug && e.isCardio,
            ),
            isTrue,
          );
        }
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

  test(
    'catalog filters agree with the localized workout for each risk tag',
    () {
      final tags = normalizeAreaToRiskTags(const ['肩颈', '膝盖', '腰部', '手腕']);
      expect(tags, hasLength(4));
      for (final entry in exerciseCatalog) {
        final exercise = WorkoutExercise.fromJson({
          'exercise_slug': entry.slug,
        });
        final risks = riskTagsForEntry(entry);
        for (final tag in tags) {
          expect(
            isExerciseBlocked(exercise, blockedTags: {tag}),
            risks.contains(tag),
            reason: '${entry.slug} (${exercise.name}) $tag',
          );
        }
      }
    },
  );

  test(
    'home constraints keep risk tags consistent across shoulder, knee and lower back',
    () async {
      expect(
        riskTagsForSlug('ex_bodyweight_kneeling_triceps_extension'),
        containsAll(const ['knee_stress', 'shoulder_overhead']),
      );

      for (final area in const ['肩颈', '膝盖', '腰部']) {
        final blockedTags = normalizeAreaToRiskTags([area]);
        final candidates = selectCandidateExerciseSlugs(
          avoidedAreas: {area},
          constraints: {area},
          preferences: const [],
          wantedFocus: const ['arms', 'legs', 'back'],
          avoidedFocus: const [],
          homeOnly: true,
        );
        expectHomeExercises(candidates);
        if (area == '肩颈' || area == '膝盖') {
          expect(
            candidates,
            isNot(contains('ex_bodyweight_kneeling_triceps_extension')),
          );
        }
        if (area == '腰部') {
          expect(candidates, isNot(contains('ex_lower_back_curl')));
        }
        for (final slug in candidates) {
          final hydrated = WorkoutExercise.fromJson({'exercise_slug': slug});
          expect(
            isExerciseBlocked(hydrated, blockedTags: blockedTags),
            isFalse,
            reason: '$area candidate $slug (${hydrated.name})',
          );
        }

        final generated = await const LocalWorkoutPlanner().generate(
          WorkoutPlanningContext(
            profile: UserProfile(defaultEnvironment: '居家训练', limitation: area),
            parsedCheckIn: CheckInParser.parse('今天练手臂和背 40 分钟'),
            daysSinceLastWorkout: 1,
            memories: const [],
            capabilities: const {},
            muscleStates: const [],
          ),
        );
        expect(generated, isA<WorkoutPlanResult>());
        final plan = (generated as WorkoutPlanResult).plan;
        final generatedSlugs = plan.exercises.map((e) => e.slug).toList();
        expectHomeExercises(generatedSlugs);
        for (final exercise in plan.exercises) {
          expect(
            isExerciseBlocked(exercise, blockedTags: blockedTags),
            isFalse,
            reason: '$area generated ${exercise.slug} (${exercise.name})',
          );
        }

        final adjusted = await const LocalWorkoutPlanner().adjust(
          plan,
          const WorkoutAdjustmentRequest(
            type: 'reduce_intensity',
            homeOnly: true,
          ),
          constraints: {area},
        );
        expect(adjusted.exercises.map((e) => e.slug), generatedSlugs);
      }
    },
  );

  test(
    'home quick swap and replacement stay bodyweight-only and respect dislikes and constraints',
    () {
      const planner = LocalWorkoutPlanner();
      final currentLeg = WorkoutExercise.fromJson({
        'exercise_slug': 'ex_low_glute_bridge_on_floor',
        'sets': 4,
      });
      final kneeBlocked = normalizeAreaToRiskTags(const ['膝盖']);

      final quickSwaps = planner.pickQuickSwapCandidates(
        homeOnly: true,
        current: currentLeg,
        excludeSlugs: const {'ex_glute_bridge_march'},
        constraints: const {'膝盖'},
      );
      final quickSwapSlugs = quickSwaps.map((c) => c.entry.slug).toList();
      expectHomeExercises(quickSwapSlugs);
      expect(quickSwapSlugs, isNot(contains(currentLeg.slug)));
      expect(quickSwapSlugs, isNot(contains('ex_glute_bridge_march')));
      for (final slug in quickSwapSlugs) {
        expect(muscleForExercise(slug), '腿部');
        expect(
          isExerciseBlocked(
            WorkoutExercise.fromJson({'exercise_slug': slug}),
            blockedTags: kneeBlocked,
          ),
          isFalse,
        );
      }

      final legReplacement = planner.pickReplacementExercise(
        homeOnly: true,
        current: currentLeg,
        excludeSlugs: const {'ex_glute_bridge_march'},
        constraints: const {'膝盖'},
      );
      expect(legReplacement, isNotNull);
      final replacement = legReplacement!;
      expectHomeExercises([replacement.slug]);
      expect(replacement.slug, isNot(currentLeg.slug));
      expect(replacement.slug, isNot('ex_glute_bridge_march'));
      expect(muscleForExercise(replacement.slug), '腿部');
      expect(isExerciseBlocked(replacement, blockedTags: kneeBlocked), isFalse);

      final gymTriceps = WorkoutExercise.fromJson({
        'exercise_slug': 'ex_cable_pushdown',
        'sets': 4,
      });
      expect(
        planner.pickQuickSwapCandidates(
          homeOnly: true,
          current: gymTriceps,
          excludeSlugs: const {},
          constraints: const {'肩颈'},
        ),
        isEmpty,
      );
      expect(
        planner.pickReplacementExercise(
          homeOnly: true,
          current: gymTriceps,
          excludeSlugs: const {},
          constraints: const {'肩颈'},
        ),
        isNull,
      );
    },
  );
}
