import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
  });

  testWidgets(
    'reducing a set decrements target sets without completing a set',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: fallbackPlan(60)),
        ),
      );
      await tester.pump();
      expect(find.text('第 1 组 / 共 3 组'), findsOneWidget);

      await tester.tap(find.text('调整'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('− 减一组'));
      await tester.pumpAndSettle();

      expect(find.text('第 1 组 / 共 2 组'), findsOneWidget);
      final saved = await FitRelayStore().loadActiveSession();
      expect(saved?.completedSets, 0);
    },
  );

  testWidgets('home shows resume card when an unfinished workout exists', (
    tester,
  ) async {
    final store = FitRelayStore();
    await store.saveActiveSession(
      ActiveWorkoutSession(
        sessionId: 'resume_test',
        plan: fallbackPlan(40),
        startedAtMs: DateTime.now().millisecondsSinceEpoch - 600000,
        currentExerciseIndex: 0,
        perExerciseSetIndex: const {0: 2},
        perExerciseLoadKg: const {0: 65},
        perExerciseReps: const {0: 10},
        perExerciseRestSeconds: const {0: 90},
        completedSetLogs: [
          CompletedSetLog(
            exerciseSlug: 'leg_press',
            exerciseName: '腿举',
            setIndex: 1,
            loadKg: 65,
            reps: 10,
            completedAtMs: DateTime.now().millisecondsSinceEpoch,
          ),
        ],
        skippedExerciseIndices: const [],
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: HomeScreen(
          date: DateTime(2026, 7, 24),
          environmentService: _DummyEnvironment(),
          store: store,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('开启首次训练'), findsNothing);
    expect(find.textContaining('已保存训练进度'), findsOneWidget);
    expect(find.textContaining('还在进行中'), findsOneWidget);
    expect(find.textContaining('已完成 1 组'), findsOneWidget);
    expect(find.text('继续训练  →'), findsOneWidget);
  });

  testWidgets('home treats a late workout from yesterday as yesterday', (
    tester,
  ) async {
    final store = FitRelayStore();
    final record = WorkoutRecord(
      id: 'late',
      completedAt: DateTime(2026, 7, 23, 23, 58).toUtc(),
      durationSeconds: 1800,
      completedSets: 3,
      completedSetsByExercise: const {'leg_press': 3},
    );
    final now = DateTime(2026, 7, 24, 0, 3);
    expect(record.daysSinceCompletion(now), 1);
    await store.saveWorkoutAndDeriveStats(record);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: HomeScreen(
          date: now,
          environmentService: _DummyEnvironment(),
          store: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('今日已记录'), findsNothing);
    expect(find.textContaining('距上次训练 1 天'), findsOneWidget);
  });

  testWidgets('switching exercises preserves per-exercise set progress', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: WorkoutScreen(plan: fallbackPlan(60)),
      ),
    );
    await tester.pump();
    // Complete 1 set of exercise 1 (leg_press), dismiss rest overlay.
    await tester.tap(find.byKey(const ValueKey('complete_set_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('休息 · 点击任意处跳过'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 组 / 共 3 组'), findsOneWidget);

    // Switch to exercise 2 and back to exercise 1.
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('器械推胸'));
    await tester.pumpAndSettle();
    expect(find.text('第 1 组 / 共 3 组'), findsOneWidget);

    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('腿举'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 组 / 共 3 组'), findsOneWidget);
  });

  testWidgets(
    'PlanScreen disables start/save, skips cache, and offers safe exit for empty plan',
    (tester) async {
      SharedPreferences.setMockInitialValues({'profile_limitation': '膝盖'});
      final store = FitRelayStore();
      const emptyPlan = WorkoutPlan(
        id: 'empty_1',
        title: '今日全身训练',
        goalSummary: '',
        coachMessage: '',
        estimatedMinutes: 0,
        source: 'local_fallback',
        exercises: [],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => PlanScreen(plan: emptyPlan, store: store),
                    ),
                  ),
                  child: const Text('打开空计划'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开空计划'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('plan_empty_state')), findsOneWidget);
      expect(find.text('当前条件下暂无合适动作'), findsOneWidget);
      expect(find.text('返回调整训练偏好/时间'), findsOneWidget);
      expect(find.textContaining('取消伤病'), findsNothing);
      expect(find.textContaining('清空限制'), findsNothing);

      final saveButton = tester.widget<IconButton>(
        find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '保存为课程包'),
      );
      expect(saveButton.onPressed, isNull);

      final startButton = tester.widget<SlideToStartButton>(
        find.byKey(const ValueKey('plan_slide_start_button')),
      );
      expect(startButton.enabled, isFalse);

      await tester.tap(find.byKey(const ValueKey('plan_slide_start_button')));
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(await store.loadTodayCachedPlan(), isNull);

      await tester.ensureVisible(
        find.byKey(const ValueKey('plan_empty_back_button')),
      );
      await tester.tap(find.byKey(const ValueKey('plan_empty_back_button')));
      await tester.pumpAndSettle();
      expect(find.byType(PlanScreen), findsNothing);
      expect(find.text('打开空计划'), findsOneWidget);
    },
  );

  testWidgets(
    'HomeScreen passes injected apiClient to PlanScreen for adjust and WorkoutScreen launch',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': 'https://custom.fitrelay.test',
      });
      final store = FitRelayStore();
      final today = DateTime(2026, 7, 24);
      await store.saveTodayCachedPlan(fallbackPlan(40), now: today);

      final requestedUrls = <String>[];
      final customApi = ApiClient(
        baseUrl: 'https://custom.fitrelay.test',
        store: store,
        client: MockClient((request) async {
          requestedUrls.add(request.url.toString());
          if (request.url.path == '/v1/coach/adjustments') {
            return http.Response(
              jsonEncode({
                'result_type': 'workout_plan',
                'request_id': 'req_custom_origin',
                'source': 'ai',
                'plan': {
                  'plan_id': 'plan_custom_adj',
                  'title': '轻量训练',
                  'goal_summary': '轻松完成',
                  'coach_message': '已按自定义服务下调强度',
                  'estimated_minutes': 25,
                  'exercises': [
                    {
                      'item_id': 'item_1',
                      'exercise_slug': 'machine_chest_press',
                      'name': '器械推胸',
                      'sets': 2,
                      'reps_min': 10,
                      'reps_max': 12,
                      'rest_seconds': 90,
                      'suggested_load_kg': 25,
                      'cue': '肩胛稳定',
                    },
                  ],
                },
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{}', 404);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: today,
            environmentService: _DummyEnvironment(),
            store: store,
            apiClient: customApi,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('cached_today_plan_banner')));
      await tester.pumpAndSettle();
      final planScreen = tester.widget<PlanScreen>(find.byType(PlanScreen));
      expect(planScreen.apiClient, same(customApi));

      await tester.ensureVisible(find.text('轻一点'));
      await tester.tap(find.text('轻一点'));
      await tester.pumpAndSettle();
      expect(
        requestedUrls,
        contains('https://custom.fitrelay.test/v1/coach/adjustments'),
      );
      expect(find.text('轻量训练'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('plan_slide_start_button')));
      await tester.pumpAndSettle();
      final workoutScreen = tester.widget<WorkoutScreen>(
        find.byType(WorkoutScreen),
      );
      expect(workoutScreen.apiClient, same(customApi));
    },
  );

  testWidgets(
    'direct empty workout, empty resume session, and empty minimize are guarded',
    (tester) async {
      final store = FitRelayStore();
      final today = DateTime(2026, 7, 24);
      const emptyPlan = WorkoutPlan(
        id: 'empty_direct',
        title: '空计划',
        goalSummary: '',
        coachMessage: '',
        estimatedMinutes: 0,
        source: 'local_fallback',
        exercises: [],
      );
      final emptySession = ActiveWorkoutSession(
        sessionId: 'empty_sess',
        plan: emptyPlan,
        startedAtMs: DateTime.now().millisecondsSinceEpoch - 60000,
        currentExerciseIndex: 0,
        perExerciseSetIndex: const {},
        perExerciseLoadKg: const {},
        perExerciseReps: const {},
        perExerciseRestSeconds: const {},
        completedSetLogs: const [],
        skippedExerciseIndices: const [],
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );

      ActiveWorkoutCoordinator.instance.minimizeWorkout(emptySession);
      expect(ActiveWorkoutCoordinator.instance.minimizedSession, isNull);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: emptyPlan, store: store),
        ),
      );
      await tester.pump();
      expect(find.text('当前计划暂无可执行动作'), findsOneWidget);
      expect(ActiveWorkoutCoordinator.instance.isWorkoutScreenOpen, isFalse);
      expect(await store.loadActiveSession(), isNull);

      await store.saveActiveSession(emptySession);
      await store.saveTodayCachedPlan(emptyPlan, now: today);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: today,
            environmentService: _DummyEnvironment(),
            store: store,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('还在进行中'), findsNothing);
      expect(
        find.byKey(const ValueKey('cached_today_plan_banner')),
        findsNothing,
      );
    },
  );
}

class _DummyEnvironment implements EnvironmentService {
  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async => EnvironmentSnapshot(
    locationLabel: '上海市',
    weatherLabel: '晴 26°',
    humidity: 55,
    updatedAt: DateTime(2026, 7, 24, 12),
  );
}
