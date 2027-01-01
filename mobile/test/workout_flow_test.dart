import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:suilian_ai/widgets/start_training_button.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/account/account_screen.dart';
import 'package:suilian_ai/features/course_packs/course_packs_screen.dart';
import 'package:suilian_ai/features/history/history_screen.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/home/main_tab_shell.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
  });

  testWidgets(
    'typed constraints reach preview, request, local fallback and saved intent',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FitRelayStore();
      final sent = <Map<String, dynamic>>[];
      final api = ApiClient(
        store: store,
        baseUrl: 'https://checkin.test',
        client: MockClient((request) async {
          if (request.url.path == '/v1/installations') {
            return http.Response(
              jsonEncode({
                'installation_id': 'test-install',
                'access_token': 'local_test_token_for_typed_checkin',
              }),
              201,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path == '/v1/coach/plans') {
            sent.add(
              jsonDecode(utf8.decode(request.bodyBytes))
                  as Map<String, dynamic>,
            );
          }
          // Exercise the same check-in through the offline fallback.
          return http.Response('{}', 503);
        }),
      );
      await api.loginWithApiKey('LOCAL-TEST');
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 7, 24),
            environmentService: _DummyEnvironment(),
            store: store,
            apiClient: api,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String text) async {
        final target = find.textContaining(text).first;
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byKey(const ValueKey('home_adjust')));
      await tester.pumpAndSettle();
      await tap('60');
      await tap('不练腿');
      await tap('文字补充');
      await tester.enterText(
        find.byKey(const ValueKey('home_checkin_text_input')),
        '今天只有25分钟，没睡好，不做有氧',
      );
      await tester.pumpAndSettle();
      final preview = find
          .textContaining('让 Kimo 重新规划 · 25 分钟')
          .evaluate()
          .length;
      await tap('让 Kimo 重新规划');
      final checkin = sent.single['checkin'] as Map<String, dynamic>;
      expect(checkin['available_minutes'], 25);
      expect(checkin['energy_level'], 2);
      expect(checkin['avoided_focus'], unorderedEquals(['legs', 'cardio']));
      expect(checkin['wanted_focus'], isNot(contains('cardio')));
      expect(preview, 1);
      final plan = tester.widget<PlanScreen>(find.byType(PlanScreen)).plan;
      expect(plan.estimatedMinutes, lessThanOrEqualTo(25));
      expect(plan.exercises, isNotEmpty);
      expect(plan.exercises.where((e) => e.isCardio), isEmpty);
      final intent = await store.loadLastIntent();
      expect(intent?.availableMinutes, 25);
      expect(intent?.energyLevel, 2);
      expect(intent?.avoidedFocus, unorderedEquals(['legs', 'cardio']));
      expect(tester.takeException(), isNull);
    },
  );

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

      final startButton = tester.widget<StartTrainingButton>(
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

      await tester.ensureVisible(
        find.byKey(const ValueKey('cached_today_plan_banner')),
      );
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

  testWidgets(
    'WorkoutScreen forwards injected apiClient to SummaryScreen for summary creation',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const customBase = 'https://custom.fitrelay.test/sub';
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': customBase,
        'local_session_active': true,
      });
      final store = FitRelayStore();
      final requestedUrls = <String>[];
      final customApi = ApiClient(
        baseUrl: customBase,
        store: store,
        client: MockClient((request) async {
          requestedUrls.add(request.url.toString());
          if (request.url.path == '/sub/v1/coach/summaries') {
            return http.Response(
              jsonEncode({
                'headline': '自定义服务复盘标题',
                'factual_message': '完成 1 组腿举。',
                'coach_comment': '自定义服务端点评',
                'grounded_facts': ['完成 1 组腿举。'],
                'memory_candidates': [],
                'source': 'ai',
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{}', 404);
        }),
      );

      const singleSetPlan = WorkoutPlan(
        id: 'plan_finish_custom_api',
        title: '快练',
        goalSummary: '测试透传',
        coachMessage: '稳定',
        estimatedMinutes: 10,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'leg_press',
            name: '腿举',
            sets: 1,
            repsMin: 10,
            repsMax: 10,
            restSeconds: 0,
            loadKg: 60,
            cue: '',
          ),
        ],
      );

      // Match application startup: migrate the pre-isolation token before
      // mounting an account-bound screen, not during its first action.
      final restored = await AccountPreferences.restoreSession(
        await SharedPreferences.getInstance(),
        expectedOrigin: customApi.baseUrl,
        defaultOrigin: customApi.baseUrl,
        credentialStore: customApi.credentialStore,
      );
      expect(restored.isScoped && restored.isStillActive(), isTrue);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(
            plan: singleSetPlan,
            store: store,
            apiClient: customApi,
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();

      final summary = tester.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.apiClient, same(customApi));
      expect(requestedUrls, contains('$customBase/v1/coach/summaries'));
      expect(find.text('自定义服务端点评'), findsOneWidget);
    },
  );

  testWidgets(
    'MainTabShell and HomeScreen forward injected apiClient through Account -> CoursePacks and History/Home -> Summary',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const customBase = 'https://custom.fitrelay.test/app';
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': customBase,
        'local_session_active': true,
      });

      final requestedSummaryUrls = <String>[];
      final store = FitRelayStore();
      final customApi = ApiClient(
        baseUrl: customBase,
        store: store,
        client: MockClient((request) async {
          if (request.url.path == '/app/v1/coach/summaries') {
            requestedSummaryUrls.add(request.url.toString());
            return http.Response(
              jsonEncode({
                'headline': '自定义服务复盘',
                'factual_message': '已完成 3 组。',
                'coach_comment': '来自自定义服务的更新点评',
                'grounded_facts': ['已完成 3 组。'],
                'memory_candidates': [],
                'source': 'ai',
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (request.url.path == '/app/v1/course-packs') {
            return http.Response(
              jsonEncode({'course_packs': []}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (request.url.path == '/app/v1/exercise-presets') {
            return http.Response(
              jsonEncode({'exercise_presets': {}}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (request.url.path == '/app/v1/coach/chat') {
            return http.Response(
              jsonEncode({'messages': [], 'memories': []}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response('{}', 404);
        }),
      );
      store.attachRemoteSync(customApi);

      final record = WorkoutRecord(
        id: 'rec_custom_api',
        completedAt: DateTime(2026, 7, 23, 18),
        durationSeconds: 900,
        completedSets: 3,
        completedSetsByExercise: const {'leg_press': 3},
        planTitle: '自定义历史记录',
      );
      await store.saveWorkoutAndDeriveStats(record);

      // 1. MainTabShell -> History tab & Account tab -> CoursePacksScreen.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: MainTabShell(
            onLogout: () async {},
            apiClient: customApi,
            updateService: UpdateService(baseUrl: customApi.baseUrl),
            store: store,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('记录'));
      await tester.pumpAndSettle();
      final tabHistory = tester.widget<HistoryScreen>(
        find.byType(HistoryScreen),
      );
      expect(tabHistory.apiClient, same(customApi));

      await tester.tap(find.text('我的'));
      await tester.pumpAndSettle();
      final tabAccount = tester.widget<AccountScreen>(
        find.byType(AccountScreen),
      );
      expect(tabAccount.apiClient, same(customApi));

      final accountScrollable = find
          .descendant(
            of: find.byType(AccountScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      final accountPacksEntry = find.descendant(
        of: find.byType(AccountScreen),
        matching: find.text('我的课程包'),
      );
      await tester.scrollUntilVisible(
        accountPacksEntry,
        250,
        scrollable: accountScrollable,
      );
      await tester.tap(accountPacksEntry);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CoursePacksScreen>(find.byType(CoursePacksScreen))
            .apiClient,
        same(customApi),
      );

      // 2. Standalone HomeScreen -> Account -> CoursePacks, Home -> Summary,
      //    and Home -> History -> Summary (including summary refresh request).
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('standalone-home'),
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 7, 24),
            environmentService: _DummyEnvironment(),
            store: store,
            apiClient: customApi,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byTooltip('个人中心'));
      await tester.tap(find.byTooltip('个人中心'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<AccountScreen>(find.byType(AccountScreen)).apiClient,
        same(customApi),
      );
      final standaloneAccountScrollable = find
          .descendant(
            of: find.byType(AccountScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      final standalonePacksEntry = find.descendant(
        of: find.byType(AccountScreen),
        matching: find.text('我的课程包'),
      );
      await tester.scrollUntilVisible(
        standalonePacksEntry,
        250,
        scrollable: standaloneAccountScrollable,
      );
      await tester.tap(standalonePacksEntry);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CoursePacksScreen>(find.byType(CoursePacksScreen))
            .apiClient,
        same(customApi),
      );
      Navigator.of(
        tester.element(find.byType(CoursePacksScreen)),
      ).popUntil((route) => route.isFirst);
      await tester.pumpAndSettle();

      final homeScrollable = find
          .descendant(
            of: find.byType(HomeScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.text('自定义历史记录'),
        250,
        scrollable: homeScrollable,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('自定义历史记录'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('自定义历史记录'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SummaryScreen>(find.byType(SummaryScreen)).apiClient,
        same(customApi),
      );

      final moodChip = find
          .descendant(
            of: find.byType(SummaryScreen),
            matching: find.byType(ChoiceChip),
          )
          .first;
      await tester.scrollUntilVisible(
        moodChip,
        200,
        scrollable: find
            .descendant(
              of: find.byType(SummaryScreen),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(moodChip);
      await tester.pumpAndSettle();
      expect(requestedSummaryUrls, contains('$customBase/v1/coach/summaries'));
      expect(find.text('来自自定义服务的更新点评'), findsOneWidget);

      Navigator.of(tester.element(find.byType(SummaryScreen))).pop();
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('全部 ›').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部 ›').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<HistoryScreen>(find.byType(HistoryScreen)).apiClient,
        same(customApi),
      );

      await tester.tap(
        find.descendant(
          of: find.byType(HistoryScreen),
          matching: find.text('自定义历史记录'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<SummaryScreen>(find.byType(SummaryScreen)).apiClient,
        same(customApi),
      );

      // Optional constructors without apiClient remain valid.
      expect(const HistoryScreen().apiClient, isNull);
      expect(AccountScreen(onLogout: () async {}).apiClient, isNull);
      expect(SummaryScreen.fromRecord(record).apiClient, isNull);
    },
  );

  testWidgets('exercise list shows live cardio minutes and keeps strength kg', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final plan = WorkoutPlan.fromJson({
      'exercises': [
        <String, dynamic>{
          'exercise_slug': 'leg_press',
          'sets': 3,
          'suggested_load_kg': 60,
        },
        <String, dynamic>{
          'exercise_slug': 'incline_treadmill_walk',
          'name': '跑步机快走',
          'block_type': 'cardio',
          'target_duration_seconds': 900,
        },
      ],
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: WorkoutScreen(plan: plan),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(find.text('已完成 0 / 3 组 · 60 kg'), findsOneWidget);
    expect(find.text('已完成 0 / 1 组 · 15 分钟'), findsOneWidget);
    expect(find.text('已完成 0 / 1 组 · 0 kg'), findsNothing);
    await tester.tap(find.text('跑步机快走'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reps_plus_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(find.text('已完成 0 / 1 组 · 16 分钟'), findsOneWidget);
    expect(find.text('已完成 0 / 3 组 · 60 kg'), findsOneWidget);
  });

  testWidgets(
    'completed workout slot blocks swap with feedback and dislikes without replacing',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FitRelayStore();
      final plan = WorkoutPlan.fromJson({
        'exercises': [
          <String, dynamic>{
            'exercise_slug': 'leg_press',
            'sets': 1,
            'rest_seconds': 0,
            'suggested_load_kg': 60,
          },
          <String, dynamic>{
            'exercise_slug': 'machine_chest_press',
            'sets': 2,
            'suggested_load_kg': 30,
          },
        ],
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: plan, store: store),
        ),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('腿举'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('换动作'));
      await tester.pumpAndSettle();
      expect(find.text('这个动作已经完成，不能再替换。'), findsOneWidget);
      expect(find.text('换掉「腿举」'), findsNothing);

      await tester.tap(find.text('调整'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('以后不再推荐「腿举」'));
      await tester.tap(find.text('以后不再推荐「腿举」'));
      await tester.pumpAndSettle();
      expect(find.text('已屏蔽 腿举，后续不再为你规划'), findsOneWidget);
      final saved = await store.loadActiveSession();
      expect(saved?.plan.exercises.first.slug, 'leg_press');
      expect(saved?.completedSets, 1);
      expect(
        (await store.loadExercisePreferences()).isDisliked('leg_press'),
        isTrue,
      );
    },
  );

  testWidgets(
    'completed slot blocks repeat tap/long-press, navigates to next pending exercise, and +1 set logs set 2 once',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FitRelayStore();
      final plan = WorkoutPlan.fromJson({
        'exercises': [
          <String, dynamic>{
            'exercise_slug': 'leg_press',
            'sets': 1,
            'rest_seconds': 0,
            'suggested_load_kg': 10,
          },
          <String, dynamic>{
            'exercise_slug': 'machine_leg_curl',
            'sets': 4,
            'rest_seconds': 0,
            'suggested_load_kg': 30,
          },
        ],
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: plan, store: store),
        ),
      );
      await tester.pump();

      // Complete 1/1 leg press -> auto-advances to seated leg curl without stale reaction text.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.text('坐姿腿弯举'), findsOneWidget);
      expect(find.text('第 1 组 / 共 4 组'), findsOneWidget);
      expect(find.textContaining('准备第二组'), findsNothing);

      // Return to completed leg press via exercise list.
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      expect(find.text('全部动作 · 1/5 组'), findsOneWidget);
      expect(find.text('已完成 1 / 1 组 · 10 kg'), findsOneWidget);
      await tester.tap(
        find.descendant(of: find.byType(ListTile), matching: find.text('腿举')),
      );
      await tester.pumpAndSettle();

      expect(find.text('已完成 1 / 1 组'), findsOneWidget);
      expect(find.text('已完成 · 继续训练'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_forward_rounded), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsNothing);

      // Long-pressing a completed slot must not open effort picker or double-log.
      await tester.longPress(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.text('这组体感如何？'), findsNothing);
      var saved = await store.loadActiveSession();
      expect(saved?.completedSets, 1);
      expect(saved?.completedSetLogs.length, 1);
      expect(saved?.completedSetsBySlot?[0], 1);
      expect(saved?.completedSetLogs.single.setIndex, 1);

      // Short-tapping a completed slot navigates to the next pending exercise without logging.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.text('坐姿腿弯举'), findsOneWidget);
      expect(find.text('第 1 组 / 共 4 组'), findsOneWidget);
      saved = await store.loadActiveSession();
      expect(saved?.completedSets, 1);
      expect(saved?.completedSetLogs.length, 1);
      expect(saved?.completedSetsBySlot?[0], 1);

      // Return to completed leg press and manually add one set (1/1 -> 2/2).
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(ListTile), matching: find.text('腿举')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('调整'));
      await tester.pumpAndSettle();
      expect(find.text('已完成 1/1 组，可加一组继续'), findsOneWidget);
      expect(find.text('− 减一组'), findsNothing);
      expect(find.text('跳过本动作'), findsNothing);

      await tester.tap(find.text('＋ 加一组（现 1 组）'));
      await tester.pumpAndSettle();
      expect(find.text('第 2 组 / 共 2 组'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);

      // Completing the added set logs setIndex 2 exactly once and returns to seated leg curl.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.text('坐姿腿弯举'), findsOneWidget);
      saved = await store.loadActiveSession();
      expect(saved?.completedSets, 2);
      expect(saved?.completedSetsBySlot?[0], 2);
      expect(
        saved?.completedSetLogs
            .map((log) => (log.exerciseSlug, log.setIndex))
            .toList(),
        [('leg_press', 1), ('leg_press', 2)],
      );

      // Returning again shows 2/2 completed and does not log a third set.
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(ListTile), matching: find.text('腿举')),
      );
      await tester.pumpAndSettle();
      expect(find.text('已完成 2 / 2 组'), findsOneWidget);
      expect(find.text('已完成 · 继续训练'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.text('坐姿腿弯举'), findsOneWidget);
      expect((await store.loadActiveSession())?.completedSets, 2);
    },
  );

  testWidgets(
    'out-of-order last exercise returns to earlier unfinished slot and honors skipped slots',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FitRelayStore();
      final offlineApi = ApiClient(
        baseUrl: 'https://offline.fitrelay.test',
        store: store,
        client: MockClient((_) async => http.Response('{}', 503)),
      );
      final plan = WorkoutPlan.fromJson({
        'exercises': [
          <String, dynamic>{
            'exercise_slug': 'leg_press',
            'sets': 1,
            'rest_seconds': 0,
            'suggested_load_kg': 40,
          },
          <String, dynamic>{
            'exercise_slug': 'machine_chest_press',
            'sets': 1,
            'rest_seconds': 0,
            'suggested_load_kg': 30,
          },
          <String, dynamic>{
            'exercise_slug': 'machine_leg_curl',
            'sets': 1,
            'rest_seconds': 0,
            'suggested_load_kg': 25,
          },
        ],
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: plan, store: store, apiClient: offlineApi),
        ),
      );
      await tester.pump();

      // Explicitly skip the middle exercise, landing on the last exercise.
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(ListTile), matching: find.text('器械推胸')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('调整'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('跳过本动作'));
      await tester.pumpAndSettle();

      expect(find.text('坐姿腿弯举'), findsOneWidget);
      expect(find.text('完成最后一组'), findsNothing);

      // Completing the last exercise cycles back to unfinished slot 0 instead of auto-finishing.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.byType(SummaryScreen), findsNothing);
      expect(find.text('腿举'), findsOneWidget);
      expect(find.text('第 1 组 / 共 1 组'), findsOneWidget);
      expect(find.text('完成最后一组'), findsOneWidget);

      final saved = await store.loadActiveSession();
      expect(saved?.completedSets, 1);
      expect(saved?.completedSetLogs.single.exerciseSlug, 'machine_leg_curl');
      expect(saved?.completedSetLogs.single.setIndex, 1);
      expect(saved?.skippedExerciseIndices, contains(1));
      expect(saved?.skippedExerciseIndices, isNot(contains(2)));

      // Finishing slot 0 ends the workout without forcing the explicitly skipped slot 1.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.byType(SummaryScreen), findsOneWidget);
      expect(
        tester.widget<SummaryScreen>(find.byType(SummaryScreen)).completedSets,
        2,
      );
    },
  );

  testWidgets(
    'resumed completed slot requires explicit finish confirmation and never double-logs',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FitRelayStore();
      final offlineApi = ApiClient(
        baseUrl: 'https://offline.fitrelay.test',
        store: store,
        client: MockClient((_) async => http.Response('{}', 503)),
      );
      final plan = WorkoutPlan.fromJson({
        'exercises': [
          <String, dynamic>{
            'exercise_slug': 'leg_press',
            'sets': 1,
            'rest_seconds': 0,
            'suggested_load_kg': 20,
          },
        ],
      });
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final resumed = ActiveWorkoutSession(
        sessionId: 'completed_cache_sess',
        plan: plan,
        startedAtMs: nowMs - 300000,
        currentExerciseIndex: 0,
        perExerciseSetIndex: const {0: 2},
        completedSetsBySlot: const {0: 1},
        perExerciseLoadKg: const {0: 20},
        perExerciseReps: const {0: 12},
        perExerciseRestSeconds: const {0: 0},
        completedSetLogs: [
          CompletedSetLog(
            exerciseSlug: 'leg_press',
            exerciseName: '腿举',
            setIndex: 1,
            loadKg: 20,
            reps: 12,
            completedAtMs: nowMs - 60000,
          ),
        ],
        skippedExerciseIndices: const [0],
        updatedAtMs: nowMs,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(
            plan: plan,
            resumeSession: resumed,
            store: store,
            apiClient: offlineApi,
          ),
        ),
      );
      await tester.pump();

      expect(find.text('已完成 1 / 1 组'), findsOneWidget);
      expect(find.text('第 2 组 / 共 1 组'), findsNothing);
      expect(find.text('已完成 · 结束训练'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_forward_rounded), findsOneWidget);

      await tester.longPress(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.text('这组体感如何？'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.text('结束本次训练？'), findsOneWidget);

      await tester.tap(find.text('继续查看'));
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsOneWidget);
      final saved = await store.loadActiveSession();
      expect(saved?.completedSets, 1);
      expect(saved?.completedSetLogs.length, 1);
      expect(saved?.skippedExerciseIndices, isEmpty);

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存并结束'));
      await tester.pumpAndSettle();
      expect(find.byType(SummaryScreen), findsOneWidget);
      expect(
        tester.widget<SummaryScreen>(find.byType(SummaryScreen)).completedSets,
        1,
      );
    },
  );

  testWidgets(
    'duplicate slugs stay isolated by slot and completed cardio shows clear duration state',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FitRelayStore();
      final plan = WorkoutPlan.fromJson({
        'exercises': [
          <String, dynamic>{
            'item_id': 'slot_1',
            'exercise_slug': 'leg_press',
            'sets': 1,
            'rest_seconds': 0,
            'suggested_load_kg': 50,
          },
          <String, dynamic>{
            'item_id': 'slot_2',
            'exercise_slug': 'leg_press',
            'sets': 1,
            'rest_seconds': 0,
            'suggested_load_kg': 50,
          },
          <String, dynamic>{
            'item_id': 'slot_3',
            'exercise_slug': 'incline_treadmill_walk',
            'name': '跑步机快走',
            'block_type': 'cardio',
            'target_duration_seconds': 900,
          },
        ],
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: plan, store: store),
        ),
      );
      await tester.pump();

      // Completing slot 0 advances to slot 1 (same slug, still pending).
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.text('腿举 · 2/3'), findsOneWidget);
      expect(find.text('第 1 组 / 共 1 组'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);

      // Jump to cardio slot 2 and complete it -> cycles back to pending slot 1.
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(ListTile),
          matching: find.text('跑步机快走'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('有氧 · 15 分钟'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.text('腿举 · 2/3'), findsOneWidget);

      // Return to completed cardio slot 2 and verify clear state & adjust sheet.
      await tester.tap(find.text('全部'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(ListTile),
          matching: find.text('跑步机快走'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('已完成 · 15 分钟'), findsOneWidget);
      expect(find.text('已完成 · 继续训练'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_forward_rounded), findsOneWidget);

      await tester.tap(find.text('调整'));
      await tester.pumpAndSettle();
      expect(find.text('本项有氧已完成（15 分钟）'), findsOneWidget);
      expect(find.textContaining('＋ 加一组'), findsNothing);
      expect(find.text('− 减一组'), findsNothing);
      expect(find.text('跳过本动作'), findsNothing);

      final saved = await store.loadActiveSession();
      expect(saved?.completedSets, 2);
      expect(saved?.completedSetsBySlot?[0], 1);
      expect(saved?.completedSetsBySlot?[1], isNull);
      expect(saved?.completedSetsBySlot?[2], 1);
    },
  );

  testWidgets(
    'blocked cardio manual replacement in workout is rejected without logging',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FitRelayStore();
      await store.saveMemory(
        const CoachMemory(
          id: 'no_cardio',
          type: MemoryType.constraint,
          content: '不能做有氧',
          source: 'user',
          confidence: 1,
          status: 'confirmed',
          createdAtMs: 1,
          updatedAtMs: 1,
        ),
      );
      final cardio = catalogEntryForSlug(homeBodyweightCardioSlug)!;
      final initialPlan = fallbackPlan(40);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: initialPlan, store: store),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('换动作'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('浏览全部动作库  ›'));
      await tester.tap(find.text('浏览全部动作库  ›'));
      await tester.pumpAndSettle();
      tester.state<NavigatorState>(find.byType(Navigator)).pop(cardio);
      await tester.pumpAndSettle();
      expect(find.text(cardioExcludedByConstraintMessage), findsOneWidget);
      expect(
        (await store.loadExercisePreferences()).usageCount(cardio.slug),
        0,
      );
      expect(
        (await store.loadActiveSession())?.plan.exercises.first.slug,
        initialPlan.exercises.first.slug,
      );
    },
  );

  testWidgets(
    'PlanScreen ignores in-flight adjust, stale mutations, and start after account epoch changes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const origin = 'https://custom.fitrelay.test';
      SharedPreferences.setMockInitialValues({
        'access_token': 'abcdefghijklmnopqrstuvwxyz1234567890',
        'access_token_origin': origin,
      });
      final prefs = await SharedPreferences.getInstance();
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'PLAN-EPOCH-ACCOUNT-A',
      );

      final store = FitRelayStore();
      final adjustCompleter = Completer<http.Response>();
      final api = ApiClient(
        baseUrl: origin,
        store: store,
        client: MockClient((request) async {
          if (request.url.path == '/v1/coach/adjustments') {
            return adjustCompleter.future;
          }
          return http.Response('{}', 404);
        }),
      );

      const planA = WorkoutPlan(
        id: 'plan_account_a',
        title: '力量训练',
        goalSummary: '账号 A 计划',
        coachMessage: '保持动作节奏',
        estimatedMinutes: 30,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'leg_press',
            name: '腿举',
            sets: 3,
            repsMin: 8,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 60,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'item_2',
            slug: 'machine_chest_press',
            name: '器械推胸',
            sets: 3,
            repsMin: 8,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 35,
            cue: '',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PlanScreen(plan: planA, store: store, apiClient: api),
        ),
      );
      await tester.pumpAndSettle();
      expect((await store.loadTodayCachedPlan())?.id, 'plan_account_a');

      // Start an async adjustment, then switch accounts before it resolves.
      await tester.ensureVisible(find.text('轻一点'));
      await tester.tap(find.text('轻一点'));
      await tester.pump();

      await tester.ensureVisible(find.text('腿举'));
      await tester.tap(find.text('腿举'));
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('正在调整计划，请稍候。'), findsOneWidget);
      expect(find.text('调整重量或组数'), findsNothing);

      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'PLAN-EPOCH-ACCOUNT-B',
      );
      expect(await store.loadTodayCachedPlan(), isNull);

      adjustCompleter.complete(
        http.Response(
          jsonEncode({
            'result_type': 'workout_plan',
            'request_id': 'req_stale_adj',
            'source': 'ai',
            'plan': {
              'plan_id': 'plan_stale_adj',
              'title': '旧账号调整结果',
              'goal_summary': '不应写入新账号',
              'coach_message': '已调轻',
              'estimated_minutes': 20,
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
                  'cue': '',
                },
              ],
            },
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      await tester.pumpAndSettle();

      // The in-flight adjustment must not update UI or leak into Account B.
      expect(find.text('旧账号调整结果'), findsNothing);
      expect(find.text('力量训练'), findsOneWidget);
      expect(await store.loadTodayCachedPlan(), isNull);

      // Expired PlanScreen must block start navigation and mutations.
      await tester.tap(find.byKey(const ValueKey('plan_slide_start_button')));
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(find.byType(PlanScreen), findsOneWidget);

      await tester.ensureVisible(find.text('＋ 有氧'));
      await tester.tap(find.text('＋ 有氧'));
      await tester.pumpAndSettle();
      expect(await store.loadTodayCachedPlan(), isNull);

      await tester.ensureVisible(find.text('腿举'));
      await tester.tap(find.text('腿举'));
      await tester.pumpAndSettle();
      // A stale row is no longer allowed to open a menu in the first place.
      expect(find.text('从计划中移除'), findsNothing);
      expect(find.text('调整重量或组数'), findsNothing);
      expect(find.text('不喜欢此动作'), findsNothing);
      expect(find.text('查看动作演示'), findsNothing);
      expect(find.text('腿举'), findsOneWidget);
      expect(await store.loadExercisePresets(), isEmpty);
      expect(
        (await store.loadExercisePreferences()).isDisliked('leg_press'),
        isFalse,
      );
      expect(await store.loadTodayCachedPlan(), isNull);
    },
  );

  testWidgets(
    'PlanScreen blocks in-flight add, in-flight start on epoch change, and start when route is covered mid-flight',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const origin = 'https://custom.fitrelay.test';
      final prefs = await SharedPreferences.getInstance();
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'PLAN-START-ACCOUNT-A',
      );

      final gatedStore = _GatedStore();
      const cardioPlan = WorkoutPlan(
        id: 'plan_cardio_gate',
        title: '力量 + 有氧训练',
        goalSummary: '测试中途中止',
        coachMessage: '稳定推进',
        estimatedMinutes: 30,
        source: 'local_fallback',
        exercises: [
          WorkoutExercise(
            itemId: 'item_1',
            slug: 'leg_press',
            name: '腿举',
            sets: 3,
            repsMin: 8,
            repsMax: 12,
            restSeconds: 90,
            loadKg: 60,
            cue: '',
          ),
          WorkoutExercise(
            itemId: 'item_2',
            slug: 'incline_treadmill_walk',
            name: '跑步机快走',
            blockType: 'cardio',
            sets: 1,
            repsMin: 10,
            repsMax: 10,
            targetDurationSeconds: 600,
            restSeconds: 0,
            loadKg: 0,
            loadBasis: 'explore',
            cue: '',
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PlanScreen(plan: cardioPlan, store: gatedStore),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Mid-flight route push before next frame must block _startWorkout via live isCurrent.
      gatedStore.memoriesGate = Completer<void>();
      gatedStore.memoriesReached = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('plan_slide_start_button')));
      await tester.pump();
      expect(gatedStore.memoriesReached!.isCompleted, isTrue);
      Navigator.of(tester.element(find.byType(PlanScreen))).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('已切换页面')),
        ),
      );
      // Resolve before a frame rebuilds _ModalScopeStatus.
      gatedStore.memoriesGate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('已切换页面'), findsOneWidget);
      expect(find.byType(WorkoutScreen), findsNothing);

      // Return to PlanScreen so we can test mid-flight epoch switch.
      Navigator.of(tester.element(find.text('已切换页面'))).pop();
      await tester.pumpAndSettle();

      // 2. Mid-flight epoch change during _startWorkout must block navigation.
      gatedStore.memoriesGate = Completer<void>();
      gatedStore.memoriesReached = Completer<void>();
      await tester.tap(find.byKey(const ValueKey('plan_slide_start_button')));
      await tester.pump();
      expect(gatedStore.memoriesReached!.isCompleted, isTrue);
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'PLAN-START-ACCOUNT-B',
      );
      gatedStore.memoriesGate!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(find.byType(PlanScreen), findsOneWidget);

      // 3. Mid-flight epoch change during _addExerciseFromLibrary must not write choice or cache.
      final freshStore = FitRelayStore();
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('add_epoch_app'),
          theme: AppTheme.light,
          home: PlanScreen(plan: cardioPlan, store: freshStore),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('＋ 加动作'));
      await tester.tap(find.text('＋ 加动作'));
      await tester.pumpAndSettle();

      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'PLAN-START-ACCOUNT-C',
      );
      final addedEntry = catalogEntryForSlug('machine_chest_press')!;
      tester.state<NavigatorState>(find.byType(Navigator)).pop(addedEntry);
      await tester.pumpAndSettle();
      expect(
        (await freshStore.loadExercisePreferences()).usageCount(
          'machine_chest_press',
        ),
        0,
      );
      expect(await freshStore.loadTodayCachedPlan(), isNull);
    },
  );

  testWidgets(
    'PlanScreen syncs generic title when strength is removed or added and preserves pack titles',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      const cardioExercise = WorkoutExercise(
        itemId: 'item_cardio',
        slug: 'incline_treadmill_walk',
        name: '跑步机快走',
        blockType: 'cardio',
        sets: 1,
        repsMin: 10,
        repsMax: 10,
        targetDurationSeconds: 600,
        restSeconds: 0,
        loadKg: 0,
        loadBasis: 'explore',
        cue: '',
      );
      const strengthExercise = WorkoutExercise(
        itemId: 'item_strength',
        slug: 'leg_press',
        name: '腿举',
        sets: 3,
        repsMin: 8,
        repsMax: 12,
        restSeconds: 90,
        loadKg: 60,
        cue: '',
      );
      final cardioDisplay = exerciseDisplayName(
        cardioExercise.slug,
        fallbackName: cardioExercise.name,
      );

      // 1. Generic strength + cardio -> remove last strength -> cardio only -> add strength -> strength + cardio.
      const genericMix = WorkoutPlan(
        id: 'plan_generic_mix',
        title: '力量 + 有氧训练',
        goalSummary: '全身力量加有氧',
        coachMessage: '先力量后有氧',
        estimatedMinutes: 30,
        source: 'local_fallback',
        exercises: [strengthExercise, cardioExercise],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PlanScreen(plan: genericMix, store: store),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('力量 + 有氧训练'), findsOneWidget);

      await tester.tap(find.text('腿举'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从计划中移除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认移除'));
      await tester.pumpAndSettle();

      expect(find.text('有氧训练'), findsOneWidget);
      expect(find.text('力量 + 有氧训练'), findsNothing);
      expect((await store.loadTodayCachedPlan())?.title, '有氧训练');

      // Cardio duration adjustment keeps cardio-only title and updates minutes.
      await tester.tap(find.text(cardioDisplay));
      await tester.pumpAndSettle();
      await tester.tap(find.text('调整时长'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('增加训练时长'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存调整'));
      await tester.pumpAndSettle();
      expect(find.text('有氧训练'), findsOneWidget);
      expect(find.text('11 分钟 · 稳态有氧'), findsOneWidget);

      // Adding the first strength exercise restores the mixed title.
      await tester.ensureVisible(find.text('＋ 加动作'));
      await tester.tap(find.text('＋ 加动作'));
      await tester.pumpAndSettle();
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .pop(catalogEntryForSlug('machine_chest_press')!);
      await tester.pumpAndSettle();

      expect(find.text('力量 + 有氧训练'), findsOneWidget);
      expect(find.text('有氧训练'), findsNothing);
      expect((await store.loadTodayCachedPlan())?.title, '力量 + 有氧训练');

      // 2. Custom course pack preserves its title even if it matches a template title.
      const customPack = WorkoutPlan(
        id: 'pack_custom_mix',
        title: '力量 + 有氧训练',
        goalSummary: '自定义课包',
        coachMessage: '',
        estimatedMinutes: 30,
        source: 'course_pack',
        exercises: [strengthExercise, cardioExercise],
      );
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('custom_pack_title_app'),
          theme: AppTheme.light,
          home: PlanScreen(plan: customPack, store: store),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('腿举'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从计划中移除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认移除'));
      await tester.pumpAndSettle();
      expect(find.text('力量 + 有氧训练'), findsOneWidget);
      expect(find.text('有氧训练'), findsNothing);

      // 3. Built-in lower body pack still toggles cardio suffix and preserves its built-in name when strength is removed.
      const builtinLowerPack = WorkoutPlan(
        id: 'pack_builtin_lower_body_1',
        title: '下肢力量 + 有氧',
        goalSummary: '内置课包',
        coachMessage: '',
        estimatedMinutes: 30,
        source: 'course_pack',
        exercises: [strengthExercise, cardioExercise],
      );
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('builtin_pack_title_app'),
          theme: AppTheme.light,
          home: PlanScreen(plan: builtinLowerPack, store: store),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('取消有氧'));
      await tester.tap(find.text('取消有氧'));
      await tester.pumpAndSettle();
      expect(find.text('下肢力量训练'), findsOneWidget);
      await tester.ensureVisible(find.text('＋ 有氧'));
      await tester.tap(find.text('＋ 有氧'));
      await tester.pumpAndSettle();
      expect(find.text('下肢力量 + 有氧'), findsOneWidget);

      await tester.tap(find.text('腿举'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从计划中移除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认移除'));
      await tester.pumpAndSettle();
      expect(find.text('下肢力量 + 有氧'), findsOneWidget);
      expect(find.text('有氧训练'), findsNothing);
    },
  );
}

class _GatedStore extends FitRelayStore {
  Completer<void>? memoriesGate;
  Completer<void>? memoriesReached;

  @override
  Future<List<CoachMemory>> confirmedMemories() async {
    final gate = memoriesGate;
    if (gate != null && !gate.isCompleted) {
      if (memoriesReached != null && !memoriesReached!.isCompleted) {
        memoriesReached!.complete();
      }
      await gate.future;
    }
    return super.confirmedMemories();
  }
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
