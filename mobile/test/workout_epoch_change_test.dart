import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/main_tab_shell.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  const channel = MethodChannel('ai.suilian.suilian_ai/workout_notification');
  const origin = 'https://workout-isolation.test';
  final coordinator = ActiveWorkoutCoordinator.instance;
  const mini = ValueKey('persistent_workout_mini_bar');

  for (final minimized in [true, false]) {
    testWidgets(
      'account switch cancels native timers immediately (minimized: $minimized)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        await AccountPreferences.activateForLogin(
          prefs,
          origin: origin,
          apiKey: 'test-login-one',
        );
        final messenger = tester.binding.defaultBinaryMessenger;
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return null;
        });
        addTearDown(() {
          coordinator.resetForTest();
          messenger.setMockMethodCallHandler(channel, null);
        });
        final store = FitRelayStore();
        final api = ApiClient(
          baseUrl: origin,
          store: store,
          client: MockClient((_) async => http.Response('{}', 503)),
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        if (minimized) {
          final state = ActiveWorkoutSession(
            sessionId: 'timed-in-first',
            startedAtMs: now,
            updatedAtMs: now,
            plan: WorkoutPlan(
              id: 'p',
              title: '晚间骑行',
              goalSummary: '',
              coachMessage: '',
              estimatedMinutes: 2,
              source: 'course_pack',
              exercises: const [
                WorkoutExercise(
                  itemId: 'a',
                  slug: 'elliptical',
                  name: '椭圆机',
                  sets: 2,
                  loadKg: 0,
                  repsMin: 1,
                  repsMax: 1,
                  restSeconds: 15,
                  cue: '',
                  blockType: 'cardio',
                ),
              ],
            ),
            currentExerciseIndex: 0,
            perExerciseSetIndex: const {0: 2},
            perExerciseLoadKg: const {0: 0},
            perExerciseReps: const {0: 1},
            perExerciseRestSeconds: const {0: 15},
            completedSetLogs: const [],
            skippedExerciseIndices: const [],
            restEndsAtMs: now + 15000,
          );
          coordinator.minimizeWorkout(state);
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.light,
              home: MainTabShell(
                onLogout: () async {},
                store: store,
                apiClient: api,
                updateService: UpdateService(baseUrl: origin),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(mini), findsOneWidget);
        } else {
          coordinator.markWorkoutOpened();
        }
        expect(coordinator.hasLiveWorkout, isTrue);
        await AccountPreferences.activateForLogin(
          prefs,
          origin: origin,
          apiKey: 'test-login-two',
        );
        // No store revision or widget replacement should be needed for cleanup.
        expect(coordinator.hasLiveWorkout, isFalse);
        expect(coordinator.isWorkoutScreenOpen, isFalse);
        expect(coordinator.minimizedSession, isNull);
        expect(
          calls.where((s) => s == 'stopWorkoutNotification'),
          hasLength(1),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(mini), findsNothing);
        expect(find.text('晚间骑行'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
