import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/home/main_tab_shell.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/set_timer.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
  });

  tearDown(() {
    ActiveWorkoutCoordinator.instance.resetForTest();
  });

  ApiClient offlineApi(FitRelayStore store) => ApiClient(
    baseUrl: 'https://offline.fitrelay.test',
    store: store,
    client: MockClient((_) async => http.Response('{}', 503)),
  );

  WorkoutPlan cardioPlan({String title = '跑步机有氧'}) => WorkoutPlan(
    id: 'plan_cardio',
    title: title,
    goalSummary: '稳态有氧',
    coachMessage: '',
    estimatedMinutes: 20,
    source: 'local_fallback',
    exercises: const [
      WorkoutExercise(
        itemId: 'cardio_1',
        slug: 'incline_treadmill_walk',
        name: '跑步机快走',
        blockType: 'cardio',
        sets: 1,
        repsMin: 20,
        repsMax: 20,
        targetDurationSeconds: 1200,
        restSeconds: 0,
        loadKg: 0,
        cue: '',
      ),
    ],
  );

  WorkoutPlan strengthPlan({
    String title = '下肢力量训练',
    String slug = 'leg_press',
    String name = '腿举',
    int sets = 3,
    int restSeconds = 90,
  }) => WorkoutPlan(
    id: 'plan_strength_$slug',
    title: title,
    goalSummary: '力量强化',
    coachMessage: '',
    estimatedMinutes: 30,
    source: 'local_fallback',
    exercises: [
      WorkoutExercise(
        itemId: 'strength_1',
        slug: slug,
        name: name,
        sets: sets,
        repsMin: 8,
        repsMax: 12,
        restSeconds: restSeconds,
        loadKg: 60,
        cue: '',
      ),
    ],
  );

  ActiveWorkoutSession makeCardioSession({
    required String sessionId,
    required int nowMs,
    required bool running,
    String title = '跑步机有氧',
  }) => ActiveWorkoutSession(
    sessionId: sessionId,
    plan: cardioPlan(title: title),
    startedAtMs: nowMs - 120000,
    currentExerciseIndex: 0,
    perExerciseSetIndex: const {0: 1},
    perExerciseLoadKg: const {0: 0},
    perExerciseReps: const {0: 20},
    perExerciseRestSeconds: const {0: 0},
    completedSetLogs: const [],
    skippedExerciseIndices: const [],
    setTimer: SetTimer(
      itemId: 'cardio_1',
      setIndex: 1,
      targetSeconds: 1200,
      elapsedMs: 120000,
      startedAtMs: running ? nowMs : null,
    ),
    updatedAtMs: nowMs,
  );

  ActiveWorkoutSession makeStrengthSession({
    required String sessionId,
    required int nowMs,
    String title = '下肢力量训练',
    String slug = 'leg_press',
    String name = '腿举',
    int sets = 3,
    int currentSet = 2,
    int completedSets = 1,
    int restSeconds = 90,
    int? restEndsAtMs,
  }) => ActiveWorkoutSession(
    sessionId: sessionId,
    plan: strengthPlan(
      title: title,
      slug: slug,
      name: name,
      sets: sets,
      restSeconds: restSeconds,
    ),
    startedAtMs: nowMs - 180000,
    currentExerciseIndex: 0,
    perExerciseSetIndex: {0: currentSet},
    completedSetsBySlot: completedSets > 0 ? {0: completedSets} : const {},
    perExerciseLoadKg: const {0: 60},
    perExerciseReps: const {0: 10},
    perExerciseRestSeconds: {0: restSeconds},
    completedSetLogs: [
      for (var i = 1; i <= completedSets; i++)
        CompletedSetLog(
          exerciseSlug: slug,
          exerciseName: name,
          setIndex: i,
          loadKg: 60,
          reps: 10,
          completedAtMs: nowMs - 60000,
        ),
    ],
    skippedExerciseIndices: const [],
    restEndsAtMs: restEndsAtMs,
    updatedAtMs: nowMs,
  );

  testWidgets(
    'minimized running cardio overrides completed-today hero, avoids countdown duplication, and blocks duplicate starts',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      final today = DateTime(2026, 7, 24, 15, 0);
      await store.saveWorkoutAndDeriveStats(
        WorkoutRecord(
          id: 'today_morning_done',
          completedAt: DateTime(2026, 7, 24, 9, 30),
          durationSeconds: 1800,
          completedSets: 9,
          completedSetsByExercise: const {'leg_press': 9},
          planTitle: '上午力量训练',
        ),
      );

      final nowMs = clock.now().millisecondsSinceEpoch;
      final minimized = makeCardioSession(
        sessionId: 'cardio_minimized',
        nowMs: nowMs,
        running: true,
      );
      ActiveWorkoutCoordinator.instance.minimizeWorkout(minimized);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: today,
            environmentService: _DummyEnvironment(),
            store: store,
            apiClient: offlineApi(store),
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Must not contradict the live workout with completed-today or restart copy.
      expect(find.textContaining('练完了'), findsNothing);
      expect(find.text('重新开练'), findsNothing);
      expect(find.text('今日已记录'), findsNothing);
      expect(find.text('继续训练  →'), findsNothing);
      expect(find.text('放弃本次进度'), findsNothing);

      // Surface the plan name once, with a single current-exercise status.
      expect(find.textContaining('动作 1/1'), findsOneWidget);
      expect(find.byKey(const ValueKey('live_plan_title')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('home_minimized_workout_card')),
        findsOneWidget,
      );
      expect(find.text('有氧 · 计时中'), findsOneWidget);
      expect(find.text('跑步机有氧'), findsOneWidget);
      expect(find.text('当前动作：跑步机快走 · 第 1/1 组'), findsOneWidget);
      expect(find.textContaining('点底部'), findsNothing);

      // Home must not duplicate a ticking mm:ss countdown.
      expect(find.textContaining(RegExp(r'\b\d{1,2}:\d{2}\b')), findsNothing);

      // Tapping a quick course pack start button must not overwrite the live workout.
      final packStart = find.byKey(const ValueKey('home_pack_start_0'));
      await tester.ensureVisible(packStart);
      await tester.tap(packStart);
      await tester.pumpAndSettle();

      expect(find.byType(WorkoutScreen), findsNothing);
      expect(find.text('请从底部继续当前训练，结束后再开练'), findsOneWidget);
      expect(
        ActiveWorkoutCoordinator.instance.minimizedSession?.sessionId,
        'cardio_minimized',
      );
    },
  );

  testWidgets(
    'minimizedSession takes priority over stale persisted _activeSession and reflects paused, resting, and strength states',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      final nowMs = clock.now().millisecondsSinceEpoch;
      // Persist an older strength session on disk.
      await store.saveActiveSession(
        makeStrengthSession(
          sessionId: 'stale_persisted',
          nowMs: nowMs - 600000,
          title: '旧缓存计划',
          currentSet: 1,
          completedSets: 0,
        ),
      );

      // 1. Paused cardio in coordinator takes priority over persisted session.
      ActiveWorkoutCoordinator.instance.minimizeWorkout(
        makeCardioSession(
          sessionId: 'live_paused_cardio',
          nowMs: nowMs,
          running: false,
          title: '晚间跑步机',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 7, 24),
            environmentService: _DummyEnvironment(),
            store: store,
            apiClient: offlineApi(store),
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('旧缓存计划'), findsNothing);
      expect(find.textContaining('动作 1/1'), findsOneWidget);
      expect(find.byKey(const ValueKey('live_plan_title')), findsOneWidget);
      expect(find.text('有氧 · 已暂停'), findsOneWidget);
      expect(find.text('晚间跑步机'), findsOneWidget);
      expect(find.text('当前动作：跑步机快走 · 第 1/1 组'), findsOneWidget);

      // 2. Switch minimized session to resting strength.
      ActiveWorkoutCoordinator.instance.minimizeWorkout(
        makeStrengthSession(
          sessionId: 'live_resting_strength',
          nowMs: nowMs,
          title: '腿部强化',
          slug: 'leg_press',
          name: '腿举',
          sets: 3,
          currentSet: 2,
          completedSets: 1,
          restEndsAtMs: nowMs + 45000,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('组间休息中'), findsOneWidget);
      expect(find.text('腿部强化'), findsOneWidget);
      expect(find.text('当前动作：腿举 · 第 2/3 组 · 已完成 1 组'), findsOneWidget);
      expect(find.textContaining(RegExp(r'\b\d{1,2}:\d{2}\b')), findsNothing);

      // 3. Switch minimized session to active strength (not resting).
      ActiveWorkoutCoordinator.instance.minimizeWorkout(
        makeStrengthSession(
          sessionId: 'live_active_strength',
          nowMs: nowMs,
          title: '胸背训练',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 4,
          currentSet: 2,
          completedSets: 1,
          restEndsAtMs: null,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('力量训练中'), findsOneWidget);
      expect(find.text('胸背训练'), findsOneWidget);
      expect(find.text('当前动作：器械推胸 · 第 2/4 组 · 已完成 1 组'), findsOneWidget);
    },
  );

  testWidgets(
    'switching accounts ignores previous account minimized and persisted sessions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const origin = 'https://account-isolation.test';
      final prefs = await SharedPreferences.getInstance();
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'HOME-MINIMIZED-ACCOUNT-A',
      );

      final store = FitRelayStore();
      final nowMs = clock.now().millisecondsSinceEpoch;
      final sessionA = makeCardioSession(
        sessionId: 'acct_a_cardio',
        nowMs: nowMs,
        running: true,
        title: '账号A有氧训练',
      );
      await store.saveActiveSession(sessionA);
      ActiveWorkoutCoordinator.instance.minimizeWorkout(sessionA);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 7, 24),
            environmentService: _DummyEnvironment(),
            store: store,
            apiClient: offlineApi(store),
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('账号A有氧训练'), findsOneWidget);
      expect(find.text('有氧 · 计时中'), findsOneWidget);

      // Switch to Account B without clearing ActiveWorkoutCoordinator first.
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'HOME-MINIMIZED-ACCOUNT-B',
      );
      store.handleAccountSwitch();
      await tester.pumpAndSettle();

      expect(find.text('账号A有氧训练'), findsNothing);
      expect(find.text('有氧 · 计时中'), findsNothing);
      expect(
        find.byKey(const ValueKey('home_minimized_workout_card')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('home_direct_start')), findsOneWidget);

      // Account B's own minimized workout is displayed normally.
      final sessionB = makeStrengthSession(
        sessionId: 'acct_b_strength',
        nowMs: nowMs,
        title: '账号B力量训练',
        slug: 'lat_pulldown',
        name: '高位下拉',
        sets: 4,
        currentSet: 2,
        completedSets: 1,
      );
      ActiveWorkoutCoordinator.instance.minimizeWorkout(sessionB);
      await tester.pumpAndSettle();

      expect(find.text('账号B力量训练'), findsOneWidget);
      expect(find.text('力量训练中'), findsOneWidget);
      expect(find.text('当前动作：高位下拉 · 第 2/4 组 · 已完成 1 组'), findsOneWidget);
    },
  );

  testWidgets(
    'restoring and finishing a workout from MainTabShell mini-bar refreshes Home without stale cache',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      final api = offlineApi(store);
      final now = DateTime.now();
      final earlierToday = DateTime(now.year, now.month, now.day);
      await store.saveWorkoutAndDeriveStats(
        WorkoutRecord(
          id: 'today_first_session',
          completedAt: earlierToday,
          durationSeconds: 1800,
          completedSets: 4,
          completedSetsByExercise: const {'leg_press': 4},
          planTitle: '上午力量训练',
        ),
      );

      final nowMs = clock.now().millisecondsSinceEpoch;
      final liveSession = makeStrengthSession(
        sessionId: 'second_session_live',
        nowMs: nowMs,
        title: '下午加练',
        slug: 'leg_press',
        name: '腿举',
        sets: 1,
        currentSet: 1,
        completedSets: 0,
        restSeconds: 0,
      );
      await store.saveActiveSession(liveSession);
      ActiveWorkoutCoordinator.instance.minimizeWorkout(liveSession);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: MainTabShell(
            onLogout: () async {},
            apiClient: api,
            updateService: UpdateService(baseUrl: api.baseUrl),
            store: store,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Home shows live workout instead of completed-today hero.
      expect(
        find.byKey(const ValueKey('persistent_workout_mini_bar')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('home_minimized_workout_card')),
        findsOneWidget,
      );
      expect(find.text('下午加练'), findsOneWidget);
      expect(find.text('力量训练中'), findsOneWidget);
      expect(find.text('当前动作：腿举 · 第 1/1 组'), findsOneWidget);
      expect(find.textContaining('练完了'), findsNothing);
      expect(find.text('重新开练'), findsNothing);

      // Restore the live session directly from Home and complete the final set.
      await tester.tap(find.byKey(const ValueKey('home_restore_live')));
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.byType(SummaryScreen), findsOneWidget);

      // Return to MainTabShell -> Home must refresh and drop stale active session.
      Navigator.of(tester.element(find.byType(SummaryScreen))).pop();
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('persistent_workout_mini_bar')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_minimized_workout_card')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_resume_workout_card')),
        findsNothing,
      );
      expect(find.textContaining('练完了'), findsOneWidget);
      expect(find.text('今日训练已完成'), findsOneWidget);
      expect(find.textContaining('1 个有效组'), findsOneWidget);
      expect(find.text('重新开练'), findsOneWidget);
    },
  );

  testWidgets(
    'restoring and abandoning a workout from MainTabShell mini-bar returns Home to ready state without stale cache',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      final api = offlineApi(store);
      final nowMs = clock.now().millisecondsSinceEpoch;
      final liveSession = makeStrengthSession(
        sessionId: 'abandon_from_shell',
        nowMs: nowMs,
        title: '临时加练',
        sets: 2,
        currentSet: 1,
        completedSets: 0,
        restSeconds: 0,
      );
      await store.saveActiveSession(liveSession);
      ActiveWorkoutCoordinator.instance.minimizeWorkout(liveSession);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: MainTabShell(
            onLogout: () async {},
            apiClient: api,
            updateService: UpdateService(baseUrl: api.baseUrl),
            store: store,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('home_minimized_workout_card')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('home_direct_start')), findsNothing);

      // Restore from bottom bar and abandon.
      await tester.tap(
        find.byKey(const ValueKey('persistent_workout_mini_bar')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('结束'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('放弃训练'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('persistent_workout_mini_bar')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_minimized_workout_card')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('home_resume_workout_card')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('home_direct_start')), findsOneWidget);
    },
  );

  for (final isDue in [false, true]) {
    testWidgets(
      'persisted timer recovery shows paused or awaiting confirmation, due=$isDue',
      (tester) async {
        final store = FitRelayStore();
        final ms = clock.now().millisecondsSinceEpoch;
        await store.saveActiveSession(
          makeCardioSession(
            sessionId: 'cardio-recovery',
            nowMs: isDue ? ms - 1200000 : ms,
            running: isDue,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: HomeScreen(
              environmentService: _DummyEnvironment(),
              store: store,
              apiClient: offlineApi(store),
              autoCheckUpdate: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining(isDue ? '上次训练\n待记录' : '上次训练\n已暂停'),
          findsOneWidget,
        );
        expect(find.textContaining('还在进行中'), findsNothing);
        expect((await store.loadActiveSession())!.completedSets, 0);
      },
    );
  }

  testWidgets(
    'starting another plan keeps persisted progress unless user resumes it',
    (tester) async {
      final store = FitRelayStore();
      final client = offlineApi(store);
      final saved = makeCardioSession(
        sessionId: 'original',
        nowMs: clock.now().millisecondsSinceEpoch,
        running: false,
      );
      await store.saveActiveSession(saved);
      bool? handled;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  handled = await offerExistingWorkout(context, store, client);
                },
                child: const Text('另一门课'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('另一门课'));
      await tester.pumpAndSettle();
      expect(find.text('还有一场训练未结束'), findsOneWidget);
      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
      expect(handled, isTrue);
      expect(find.byType(WorkoutScreen), findsNothing);
      expect((await store.loadActiveSession())!.sessionId, 'original');
      await tester.tap(find.text('另一门课'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续已有训练'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final screen = tester.widget<WorkoutScreen>(find.byType(WorkoutScreen));
      expect(screen.resumeSession!.sessionId, 'original');
      expect(screen.resumeSession!.setTimer!.elapsedMs, 120000);
      expect(screen.resumeSession!.setTimer!.isRunning, isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'offerExistingWorkout rejects stale confirmation after session changed',
    (tester) async {
      final store = FitRelayStore();
      await store.saveActiveSession(
        makeCardioSession(
          sessionId: 'old',
          nowMs: clock.now().millisecondsSinceEpoch,
          running: false,
        ),
      );
      bool? handled;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  handled = await offerExistingWorkout(
                    context,
                    store,
                    offlineApi(store),
                  );
                },
                child: const Text('另一门课'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('另一门课'));
      await tester.pumpAndSettle();
      await store.saveActiveSession(
        makeCardioSession(
          sessionId: 'new',
          nowMs: clock.now().millisecondsSinceEpoch,
          running: false,
        ),
      );
      await tester.tap(find.text('继续已有训练'));
      await tester.pumpAndSettle();
      expect(handled, isTrue);
      expect(find.byType(WorkoutScreen), findsNothing);
      expect((await store.loadActiveSession())!.sessionId, 'new');
    },
  );

  testWidgets(
    'unminimized persisted session keeps normal recovery hero and discard flow',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();
      final nowMs = clock.now().millisecondsSinceEpoch;
      await store.saveActiveSession(
        makeStrengthSession(
          sessionId: 'crash_recovery_session',
          nowMs: nowMs,
          title: '恢复中的力量训练',
          sets: 3,
          currentSet: 2,
          completedSets: 1,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 7, 24),
            environmentService: _DummyEnvironment(),
            store: store,
            apiClient: offlineApi(store),
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('home_resume_workout_card')),
        findsOneWidget,
      );
      expect(find.textContaining('已保存训练进度'), findsOneWidget);
      expect(find.textContaining('还在进行中'), findsOneWidget);
      expect(find.text('力量训练中'), findsOneWidget);
      expect(find.text('恢复中的力量训练'), findsOneWidget);
      expect(find.text('当前动作：腿举 · 第 2/3 组 · 已完成 1 组'), findsOneWidget);
      expect(find.text('继续训练  →'), findsOneWidget);
      expect(find.text('放弃本次进度'), findsOneWidget);
      expect(find.byKey(const ValueKey('home_restore_live')), findsNothing);

      // Discarding clears persisted progress and returns to ready hero.
      await tester.tap(find.text('放弃本次进度'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('放弃'));
      await tester.pumpAndSettle();

      expect(await store.loadActiveSession(), isNull);
      expect(
        find.byKey(const ValueKey('home_resume_workout_card')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('home_direct_start')), findsOneWidget);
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
