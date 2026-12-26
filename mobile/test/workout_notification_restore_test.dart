import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/main_tab_shell.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';

class _RoutePushCounter extends NavigatorObserver {
  int pushCount = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    pushCount++;
  }
}

void main() {
  const notifEventsChannelName = 'ai.suilian.suilian_ai/workout_notif_events';
  const notifEventsChannel = MethodChannel(notifEventsChannelName);
  const notifMethodChannel = MethodChannel(
    'ai.suilian.suilian_ai/workout_notification',
  );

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

  void mockNotificationChannels(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      notifEventsChannel,
      (call) async => null,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      notifMethodChannel,
      (call) async => null,
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        notifEventsChannel,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        notifMethodChannel,
        null,
      );
    });
  }

  Future<void> emitNotifAction(WidgetTester tester, String action) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      notifEventsChannelName,
      const StandardMethodCodec().encodeSuccessEnvelope(action),
      null,
    );
  }

  ActiveWorkoutSession makeMultiExerciseSession({
    required String sessionId,
    required int nowMs,
    int? restEndsAtMs,
  }) => ActiveWorkoutSession(
    sessionId: sessionId,
    plan: const WorkoutPlan(
      id: 'plan_upper_lower',
      title: '上肢力量训练',
      goalSummary: '胸背强化',
      coachMessage: '',
      estimatedMinutes: 35,
      source: 'local_fallback',
      exercises: [
        WorkoutExercise(
          itemId: 'ex_1',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 2,
          repsMin: 10,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        ),
        WorkoutExercise(
          itemId: 'ex_2',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 3,
          repsMin: 10,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 45,
          cue: '',
        ),
      ],
    ),
    startedAtMs: nowMs - 300000,
    currentExerciseIndex: 1,
    perExerciseSetIndex: const {0: 3, 1: 2},
    completedSetsBySlot: const {0: 2, 1: 1},
    perExerciseLoadKg: const {0: 40, 1: 45},
    perExerciseReps: const {0: 12, 1: 10},
    perExerciseRestSeconds: const {0: 90, 1: 90},
    completedSetLogs: [
      CompletedSetLog(
        exerciseSlug: 'machine_chest_press',
        exerciseName: '器械推胸',
        setIndex: 1,
        loadKg: 40,
        reps: 12,
        completedAtMs: nowMs - 240000,
      ),
      CompletedSetLog(
        exerciseSlug: 'machine_chest_press',
        exerciseName: '器械推胸',
        setIndex: 2,
        loadKg: 40,
        reps: 12,
        completedAtMs: nowMs - 150000,
      ),
      CompletedSetLog(
        exerciseSlug: 'lat_pulldown',
        exerciseName: '高位下拉',
        setIndex: 1,
        loadKg: 45,
        reps: 10,
        completedAtMs: nowMs - 60000,
      ),
    ],
    skippedExerciseIndices: const [],
    restEndsAtMs: restEndsAtMs,
    updatedAtMs: nowMs,
  );

  testWidgets(
    'open_workout from Courses tab restores same live workout, stays full screen on repeat, and mini-bar shows 累计 N 组',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      mockNotificationChannels(tester);

      final store = FitRelayStore();
      final api = offlineApi(store);
      final observer = _RoutePushCounter();
      final nowMs = clock.now().millisecondsSinceEpoch;
      final session = makeMultiExerciseSession(
        sessionId: 'warm_restore_courses',
        nowMs: nowMs,
      );
      ActiveWorkoutCoordinator.instance.minimizeWorkout(session);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          navigatorObservers: [observer],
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

      // Mini-bar displays cumulative sets across exercises as 累计 N 组.
      final miniBar = find.byKey(const ValueKey('persistent_workout_mini_bar'));
      expect(miniBar, findsOneWidget);
      expect(
        find.descendant(of: miniBar, matching: find.textContaining('累计 3 组')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: miniBar, matching: find.textContaining('已完成')),
        findsNothing,
      );

      // Switch to Courses tab, matching the QA scenario where app went to background on Courses.
      await tester.tap(find.byIcon(Icons.layers_outlined).last);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.layers_rounded), findsAtLeastNWidgets(1));
      expect(find.byType(WorkoutScreen), findsNothing);

      final pushesBeforeRestore = observer.pushCount;

      // Simulate tapping the ongoing or completion notification in warm app state.
      await emitNotifAction(tester, 'open_workout');
      await tester.pumpAndSettle();

      expect(observer.pushCount, pushesBeforeRestore + 1);
      expect(find.byType(WorkoutScreen), findsOneWidget);
      final workout = tester.widget<WorkoutScreen>(find.byType(WorkoutScreen));
      expect(workout.resumeSession?.sessionId, 'warm_restore_courses');
      expect(find.text('第 2 组 / 共 3 组'), findsOneWidget);
      expect(ActiveWorkoutCoordinator.instance.isWorkoutScreenOpen, isTrue);
      expect(ActiveWorkoutCoordinator.instance.minimizedSession, isNull);
      expect(await WorkoutHistoryStore().load(), isEmpty);

      // Tapping notification again while already full screen stays there with no duplicate route.
      await emitNotifAction(tester, 'open_workout');
      await tester.pumpAndSettle();
      expect(observer.pushCount, pushesBeforeRestore + 1);
      expect(find.byType(WorkoutScreen), findsOneWidget);
    },
  );

  testWidgets(
    'duplicate open_workout and concurrent mini-bar tap push only one WorkoutScreen',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      mockNotificationChannels(tester);

      final store = FitRelayStore();
      final api = offlineApi(store);
      final observer = _RoutePushCounter();
      final nowMs = clock.now().millisecondsSinceEpoch;
      final session = makeMultiExerciseSession(
        sessionId: 'double_tap_guard',
        nowMs: nowMs,
      );
      ActiveWorkoutCoordinator.instance.minimizeWorkout(session);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          navigatorObservers: [observer],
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

      final pushesBefore = observer.pushCount;

      // Double open_workout event + mini-bar tap before navigation settles.
      // Capture the real tap handler before the first push covers the bar.
      final onRestore = tester
          .widget<InkWell>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('persistent_workout_mini_bar')),
                  matching: find.byType(InkWell),
                )
                .first,
          )
          .onTap!;
      await emitNotifAction(tester, 'open_workout');
      await emitNotifAction(tester, 'open_workout');
      onRestore();
      await tester.pumpAndSettle();

      expect(observer.pushCount, pushesBefore + 1);
      expect(find.byType(WorkoutScreen), findsOneWidget);
    },
  );

  testWidgets(
    'open_workout does not push WorkoutScreen while a modal dialog covers MainTabShell',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      mockNotificationChannels(tester);

      final store = FitRelayStore();
      final api = offlineApi(store);
      final nowMs = clock.now().millisecondsSinceEpoch;
      final session = makeMultiExerciseSession(
        sessionId: 'modal_guard_sess',
        nowMs: nowMs,
      );
      ActiveWorkoutCoordinator.instance.minimizeWorkout(session);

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

      // Show a modal dialog above MainTabShell so the shell route is not current.
      final shellContext = tester.element(find.byType(MainTabShell));
      showDialog<void>(
        context: shellContext,
        builder: (_) => const AlertDialog(title: Text('确认弹窗')),
      );
      await tester.pumpAndSettle();
      expect(find.text('确认弹窗'), findsOneWidget);

      await emitNotifAction(tester, 'open_workout');
      await tester.pumpAndSettle();

      expect(find.byType(WorkoutScreen), findsNothing);
      expect(find.text('确认弹窗'), findsOneWidget);
      expect(
        ActiveWorkoutCoordinator.instance.minimizedSession?.sessionId,
        'modal_guard_sess',
      );

      // Once modal closes, open_workout restores the minimized session normally.
      Navigator.of(shellContext).pop();
      await tester.pumpAndSettle();

      await emitNotifAction(tester, 'open_workout');
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsOneWidget);
    },
  );

  testWidgets(
    'open_workout ignores disk-only session and mismatched account minimized session',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      mockNotificationChannels(tester);

      const origin = 'https://notif-restore-isolation.test';
      final prefs = await SharedPreferences.getInstance();
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'NOTIF-RESTORE-ACCOUNT-A',
      );

      final store = FitRelayStore();
      final api = offlineApi(store);
      final nowMs = clock.now().millisecondsSinceEpoch;
      final sessionA = makeMultiExerciseSession(
        sessionId: 'acct_a_disk_and_live',
        nowMs: nowMs,
      );
      // Save only to disk (not minimized in coordinator).
      await store.saveActiveSession(sessionA);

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

      // Must not load from disk or auto-start on open_workout.
      await emitNotifAction(tester, 'open_workout');
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);

      // Minimize Account A's session, then switch to Account B.
      ActiveWorkoutCoordinator.instance.minimizeWorkout(sessionA);
      await AccountPreferences.activateForLogin(
        prefs,
        origin: origin,
        apiKey: 'NOTIF-RESTORE-ACCOUNT-B',
      );
      store.handleAccountSwitch();
      await tester.pumpAndSettle();

      await emitNotifAction(tester, 'open_workout');
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(await WorkoutHistoryStore().load(), isEmpty);
    },
  );

  testWidgets(
    'minimized add_15s and skip_rest notification actions stay functional without navigating, and dispose cleans up listeners',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      mockNotificationChannels(tester);

      final store = FitRelayStore();
      final api = offlineApi(store);
      final nowMs = clock.now().millisecondsSinceEpoch;
      final initialRestEnd = nowMs + 45000;
      final session = makeMultiExerciseSession(
        sessionId: 'rest_controls_minimized',
        nowMs: nowMs,
        restEndsAtMs: initialRestEnd,
      );
      ActiveWorkoutCoordinator.instance.minimizeWorkout(
        session,
        restTotalSeconds: 90,
      );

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

      // +15s extends minimized rest timer without pushing WorkoutScreen.
      await emitNotifAction(tester, 'add_15s');
      await tester.pump();
      expect(find.byType(WorkoutScreen), findsNothing);
      final extendedEnd =
          ActiveWorkoutCoordinator.instance.minimizedSession?.restEndsAtMs;
      expect(extendedEnd, isNotNull);
      expect(extendedEnd!, greaterThan(initialRestEnd + 10000));

      // Skip rest clears restEndsAtMs without pushing WorkoutScreen.
      await emitNotifAction(tester, 'skip_rest');
      await tester.pump();
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(
        ActiveWorkoutCoordinator.instance.minimizedSession?.restEndsAtMs,
        isNull,
      );

      // Disposing MainTabShell cancels its notification listener safely.
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpAndSettle();

      await emitNotifAction(tester, 'open_workout');
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        ActiveWorkoutCoordinator.instance.minimizedSession?.sessionId,
        'rest_controls_minimized',
      );
    },
  );
}
