import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

class _ControlledAdjustApiClient extends ApiClient {
  _ControlledAdjustApiClient({required super.store, required this.completer})
    : super(
        baseUrl: 'https://api.test',
        client: MockClient((_) async => http.Response('{}', 503)),
      );

  final Completer<WorkoutPlan> completer;
  bool requested = false;

  @override
  Future<WorkoutPlan> adjustPlan(
    WorkoutPlan current, {
    required String type,
    int? remainingMinutes,
    String? avoidArea,
    String? targetItemId,
    String? rawText,
    List<String> completedItemIds = const [],
    Set<int> completedExerciseIndices = const {},
  }) {
    requested = true;
    return completer.future;
  }
}

void main() {
  const notifChannel = MethodChannel(
    'ai.suilian.suilian_ai/workout_notification',
  );
  const notifEventChannel = MethodChannel(
    'ai.suilian.suilian_ai/workout_notif_events',
  );
  const soundChannel = MethodChannel('ai.suilian.suilian_ai/rest_timer');

  final completeButton = find.byKey(const ValueKey('complete_set_button'));
  final notifCalls = <String>[];
  final soundCalls = <String>[];

  Future<void> activate(String key) async {
    await AccountPreferences.activateForLogin(
      await SharedPreferences.getInstance(),
      origin: 'https://workout-epoch.test',
      apiKey: key,
    );
  }

  WorkoutPlan makePlan({
    String slug = 'leg_press',
    int sets = 2,
    int restSeconds = 30,
    double loadKg = 60,
    String secondSlug = 'machine_chest_press',
    int secondSets = 2,
  }) => WorkoutPlan.fromJson({
    'title': '测试计划',
    'exercises': [
      <String, dynamic>{
        'exercise_slug': slug,
        'sets': sets,
        'rest_seconds': restSeconds,
        'suggested_load_kg': loadKg,
      },
      <String, dynamic>{
        'exercise_slug': secondSlug,
        'sets': secondSets,
        'rest_seconds': 0,
        'suggested_load_kg': 30,
      },
    ],
  });

  ActiveWorkoutSession makeSession(String id, WorkoutPlan plan) =>
      ActiveWorkoutSession(
        sessionId: id,
        plan: plan,
        startedAtMs: DateTime(2026, 1, 1).millisecondsSinceEpoch,
        currentExerciseIndex: 0,
        perExerciseSetIndex: const {0: 1, 1: 1},
        completedSetsBySlot: const {},
        lastLogIndexBySlot: const {},
        perExerciseLoadKg: const {0: 80, 1: 40},
        perExerciseReps: const {0: 10, 1: 10},
        perExerciseRestSeconds: const {0: 60, 1: 60},
        completedSetLogs: const [],
        skippedExerciseIndices: const [],
        restEndsAtMs: null,
        updatedAtMs: DateTime(2026, 1, 1).millisecondsSinceEpoch,
      );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
    notifCalls.clear();
    soundCalls.clear();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(notifChannel, (call) async {
      notifCalls.add(call.method);
      return null;
    });
    messenger.setMockMethodCallHandler(notifEventChannel, (_) async => null);
    messenger.setMockMethodCallHandler(soundChannel, (call) async {
      soundCalls.add(call.method);
      return null;
    });
    await activate('account-a');
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(notifChannel, null);
    messenger.setMockMethodCallHandler(notifEventChannel, null);
    messenger.setMockMethodCallHandler(soundChannel, null);
    ActiveWorkoutCoordinator.instance.resetForTest();
  });

  Future<void> openWorkout(
    WidgetTester t,
    FitRelayStore store, {
    int sets = 2,
    int restSeconds = 30,
    ApiClient? apiClient,
  }) async {
    await t.binding.setSurfaceSize(const Size(430, 1000));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final navKey = GlobalKey<NavigatorState>();
    final plan = makePlan(sets: sets, restSeconds: restSeconds);
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        navigatorKey: navKey,
        home: const Scaffold(body: Text('home_root')),
      ),
    );
    unawaited(
      navKey.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => WorkoutScreen(
            plan: plan,
            store: store,
            apiClient:
                apiClient ??
                ApiClient(
                  baseUrl: 'https://offline.fitrelay.test',
                  store: store,
                  client: MockClient((_) async => http.Response('{}', 503)),
                ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<ActiveWorkoutSession> switchToAccountB(
    FitRelayStore store, {
    bool withCachedPlan = false,
    bool withMinimized = false,
  }) async {
    await activate('account-b');
    final planB = makePlan(slug: 'lat_pulldown', loadKg: 80, restSeconds: 60);
    final sessionB = makeSession('acct_b_session', planB);
    await store.saveActiveSession(sessionB);
    if (withCachedPlan) {
      await store.saveTodayCachedPlan(planB);
    }
    if (withMinimized) {
      ActiveWorkoutCoordinator.instance.minimizeWorkout(
        sessionB,
        restTotalSeconds: 60,
      );
    }
    notifCalls.clear();
    soundCalls.clear();
    return sessionB;
  }

  Future<void> expectAccountBIntact(
    FitRelayStore store,
    ActiveWorkoutSession sessionB, {
    bool expectCachedPlan = false,
    bool expectMinimized = false,
  }) async {
    final saved = await store.loadActiveSession();
    expect(saved?.sessionId, sessionB.sessionId);
    expect(saved?.plan.exercises.first.slug, 'lat_pulldown');
    expect(saved?.completedSets, 0);
    expect(await store.loadExercisePresets(), isEmpty);
    final prefs = await store.loadExercisePreferences();
    expect(prefs.dislikedSlugs, isEmpty);
    expect(prefs.manualChoiceCounts, isEmpty);
    if (expectCachedPlan) {
      final cached = await store.loadTodayCachedPlan();
      expect(cached?.exercises.first.slug, 'lat_pulldown');
    }
    if (expectMinimized) {
      expect(
        ActiveWorkoutCoordinator.instance.minimizedSession?.sessionId,
        sessionB.sessionId,
      );
      expect(ActiveWorkoutCoordinator.instance.hasLiveWorkout, isTrue);
    }
    expect(notifCalls, isEmpty);
    expect(soundCalls, isEmpty);
    expect(find.byType(SummaryScreen), findsNothing);
  }

  Future<void> dispatchNotifAction(String action) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'ai.suilian.suilian_ai/workout_notif_events',
          const StandardMethodCodec().encodeSuccessEnvelope(action),
          (_) {},
        );
  }

  Future<void> sendAppResumed() async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'flutter/lifecycle',
          const StringCodec().encodeMessage('AppLifecycleState.resumed'),
          (_) {},
        );
  }

  testWidgets(
    'stale direct controls never grab the new epoch or touch the new account',
    (t) async {
      final store = FitRelayStore();
      await openWorkout(t, store);
      final sessionB = await switchToAccountB(
        store,
        withCachedPlan: true,
        withMinimized: true,
      );

      for (final finder in [
        find.byKey(const ValueKey('weight_plus_button')),
        find.byKey(const ValueKey('weight_minus_button')),
        find.byKey(const ValueKey('reps_plus_button')),
        completeButton,
        find.byKey(const ValueKey('workout_minimize_button')),
        find.text('结束'),
        find.text('换动作'),
        find.text('调整'),
        find.text('全部'),
        find.byKey(const ValueKey('workout_weight_display')),
      ]) {
        await t.tap(finder);
        await t.pumpAndSettle();
      }

      expect(find.byType(WorkoutScreen), findsOneWidget);
      expect(find.text('home_root'), findsNothing);
      expect(find.text('60'), findsOneWidget);
      await expectAccountBIntact(
        store,
        sessionB,
        expectCachedPlan: true,
        expectMinimized: true,
      );
    },
  );

  testWidgets(
    'stale timers, lifecycle resume, notification actions, and rest controls do not affect new account',
    (t) async {
      final store = FitRelayStore();
      await openWorkout(t, store, sets: 2, restSeconds: 2);
      await t.tap(completeButton);
      await t.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsOneWidget,
      );

      final sessionB = await switchToAccountB(store, withCachedPlan: true);

      // Advance past the 2s rest timer and simulate app resume.
      for (var i = 0; i < 3; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      await sendAppResumed();
      await t.pump();

      // Dispatch notification actions and tap stale rest controls.
      await dispatchNotifAction('add_15s');
      await dispatchNotifAction('skip_rest');
      await t.pump();
      await t.tap(find.text('＋15 秒'));
      await t.tap(find.text('90s'));
      await t.tap(find.byTooltip('关闭滴答声'));
      await t.tap(find.text('0:02'));
      await t.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('workout_rest_fullscreen')),
        findsOneWidget,
      );
      expect(find.text('0:02'), findsOneWidget);
      expect(await store.loadRestTickSoundEnabled(), isTrue);
      await expectAccountBIntact(store, sessionB, expectCachedPlan: true);
    },
  );

  for (final kind in ['weight', 'reps', 'rest', 'effort']) {
    testWidgets(
      'confirming an already-open $kind sheet after account switch is ignored',
      (t) async {
        final store = FitRelayStore();
        await openWorkout(t, store);

        late Finder confirmFinder;
        if (kind == 'weight') {
          await t.tap(find.byKey(const ValueKey('workout_weight_display')));
          confirmFinder = find.text('40 kg');
        } else if (kind == 'reps') {
          await t.tap(find.text('12'));
          confirmFinder = find.text('15 次');
        } else if (kind == 'rest') {
          await t.tap(find.text('调整'));
          await t.pumpAndSettle();
          await t.tap(find.text('休息 30 秒'));
          confirmFinder = find.text('90 秒');
        } else {
          await t.longPress(completeButton);
          confirmFinder = find.text(SetEffort.good.label);
        }
        await t.pumpAndSettle();
        expect(confirmFinder, findsOneWidget);

        final sessionB = await switchToAccountB(store);
        await t.ensureVisible(confirmFinder);
        await t.tap(confirmFinder);
        await t.pumpAndSettle();

        expect(find.text('60'), findsOneWidget);
        expect(find.text('12'), findsOneWidget);
        await expectAccountBIntact(store, sessionB);
      },
    );
  }

  for (final label in [
    '＋ 加一组（现 2 组）',
    '− 减一组',
    '跳过本动作',
    '这组太重',
    '以后不再推荐「腿举」',
  ]) {
    testWidgets(
      'triggering "$label" from an already-open adjust sheet after switch is ignored',
      (t) async {
        final store = FitRelayStore();
        await openWorkout(t, store);
        await t.tap(find.text('调整'));
        await t.pumpAndSettle();

        final target = find.text(label);
        expect(target, findsOneWidget);
        final sessionB = await switchToAccountB(store);

        await t.ensureVisible(target);
        await t.pumpAndSettle();
        await t.tap(target);
        await t.pumpAndSettle();

        await expectAccountBIntact(store, sessionB);
      },
    );
  }

  testWidgets(
    'selecting from an already-open quick swap sheet after switch is ignored',
    (t) async {
      final store = FitRelayStore();
      await openWorkout(t, store);
      await t.tap(find.text('换动作'));
      await t.pumpAndSettle();
      expect(find.text('换掉「腿举」'), findsOneWidget);

      final candidate = find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(ClipRRect),
          )
          .first;
      final sessionB = await switchToAccountB(store);

      await t.ensureVisible(candidate);
      await t.tap(candidate);
      await t.pumpAndSettle();

      expect(find.text('腿举'), findsOneWidget);
      await expectAccountBIntact(store, sessionB);
    },
  );

  for (final abandon in [true, false]) {
    testWidgets(
      'confirming an already-open ${abandon ? "abandon" : "early finish"} dialog after switch is ignored',
      (t) async {
        final store = FitRelayStore();
        await openWorkout(t, store, sets: 2, restSeconds: 0);
        if (!abandon) {
          await t.tap(completeButton);
          await t.pumpAndSettle();
        }
        await t.tap(find.text('结束'));
        await t.pumpAndSettle();
        final confirm = find.text(abandon ? '放弃训练' : '保存并结束');
        expect(confirm, findsOneWidget);

        final sessionB = await switchToAccountB(
          store,
          withCachedPlan: true,
          withMinimized: true,
        );
        await t.tap(confirm);
        await t.pumpAndSettle();

        expect(find.byType(WorkoutScreen), findsOneWidget);
        expect(find.text('home_root'), findsNothing);
        await expectAccountBIntact(
          store,
          sessionB,
          expectCachedPlan: true,
          expectMinimized: true,
        );
      },
    );
  }

  testWidgets(
    'in-flight live adjustment completing after account switch cannot overwrite new account',
    (t) async {
      final store = FitRelayStore();
      final release = Completer<WorkoutPlan>();
      final apiClient = _ControlledAdjustApiClient(
        store: store,
        completer: release,
      );
      addTearDown(() {
        if (!release.isCompleted) release.complete(makePlan());
      });
      await openWorkout(t, store, apiClient: apiClient);
      await t.tap(find.text('调整'));
      await t.pumpAndSettle();
      await t.tap(find.text('这组太重'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(apiClient.requested, isTrue);
      expect(find.text('正在重排剩余训练…'), findsOneWidget);

      final sessionB = await switchToAccountB(store, withCachedPlan: true);
      release.complete(makePlan(slug: "push_up"));
      await t.pumpAndSettle();

      expect(find.text('正在重排剩余训练…'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      await expectAccountBIntact(store, sessionB, expectCachedPlan: true);
    },
  );

  testWidgets(
    'stale dispose preserves new account coordinator while normal exits still clean up',
    (t) async {
      final store = FitRelayStore();
      await openWorkout(t, store);
      final sessionB = await switchToAccountB(store, withMinimized: true);

      // Disposing Account A's stale workout must not clear Account B's state.
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await expectAccountBIntact(store, sessionB, expectMinimized: true);

      // Normal same-account unmount still clears coordinator and notification.
      await openWorkout(t, store);
      notifCalls.clear();
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      expect(ActiveWorkoutCoordinator.instance.hasLiveWorkout, isFalse);
      expect(notifCalls, contains('stopWorkoutNotification'));

      // Normal same-account abandon still clears session, coordinator, and pops.
      await openWorkout(t, store);
      notifCalls.clear();
      await t.tap(find.text('结束'));
      await t.pumpAndSettle();
      await t.tap(find.text('放弃训练'));
      await t.pumpAndSettle();
      expect(find.text('home_root'), findsOneWidget);
      expect(ActiveWorkoutCoordinator.instance.hasLiveWorkout, isFalse);
      expect(await store.loadActiveSession(), isNull);
      expect(notifCalls, contains('stopWorkoutNotification'));

      // Normal same-account minimize still preserves minimized session and notification.
      await openWorkout(t, store);
      notifCalls.clear();
      await t.tap(find.byKey(const ValueKey('workout_minimize_button')));
      await t.pumpAndSettle();
      expect(find.text('home_root'), findsOneWidget);
      expect(ActiveWorkoutCoordinator.instance.minimizedSession, isNotNull);
      expect(await store.loadActiveSession(), isNotNull);
      expect(notifCalls, isNot(contains('stopWorkoutNotification')));
    },
  );
}
