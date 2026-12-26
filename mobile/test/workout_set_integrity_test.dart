import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/live_adjustment.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
  });
  final button = find.byKey(const ValueKey('complete_set_button'));
  Future<void> open(
    WidgetTester t,
    FitRelayStore store, {
    int load = 60,
    int next = 30,
    int firstSets = 1,
    bool finishWithCardio = false,
    ActiveWorkoutSession? resume,
    bool repeat = false,
  }) async {
    await t.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final plan = WorkoutPlan.fromJson({
      'exercises': [
        <String, dynamic>{
          'exercise_slug': 'leg_press',
          'sets': firstSets,
          'rest_seconds': 0,
          'suggested_load_kg': load,
        },
        <String, dynamic>{
          'exercise_slug': repeat ? 'leg_press' : 'machine_chest_press',
          'sets': 1,
          'rest_seconds': 0,
          'suggested_load_kg': next,
        },
        if (finishWithCardio)
          <String, dynamic>{
            'exercise_slug': 'incline_treadmill_walk',
            'name': '跑步机快走',
            'block_type': 'cardio',
            'target_duration_seconds': 900,
          }
        else
          <String, dynamic>{
            'exercise_slug': 'lat_pulldown',
            'sets': 2,
            'rest_seconds': 0,
            'suggested_load_kg': 19,
          },
      ],
    });
    await t.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: WorkoutScreen(
          plan: resume?.plan ?? plan,
          store: store,
          resumeSession: resume,
          apiClient: ApiClient(
            baseUrl: 'https://offline.fitrelay.test',
            store: store,
            client: MockClient((_) async => http.Response('{}', 503)),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  for (final weights in [
    [60, 30],
    [10, 0],
    [0, 70],
  ]) {
    testWidgets(
      'weight belongs to logged set ${weights.first} to ${weights.last}',
      (t) async {
        final store = FitRelayStore();
        await open(t, store, load: weights.first, next: weights.last);
        await t.tap(button);
        await t.pumpAndSettle();
        final saved = (await store.loadActiveSession())!;
        expect(saved.completedSetLogs.single.loadKg, weights.first);
        final presets = await store.loadExercisePresets();
        expect(
          presets['leg_press']?.loadKg,
          weights.first > 0 ? weights.first : null,
        );
        expect(presets['machine_chest_press'], isNull);
      },
    );
  }
  testWidgets('resume same-slug slots with explicit extra set', (t) async {
    final store = FitRelayStore();
    await open(t, store, repeat: true);
    await t.tap(button);
    await t.pumpAndSettle();
    final initial = (await store.loadActiveSession())!;
    expect(initial.completedSetsBySlot?[0], 1);
    expect(initial.currentExerciseIndex, 1);
    final reopened = initial.copyWith(currentExerciseIndex: 0);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await open(t, store, resume: reopened);
    await t.tap(find.text('调整'));
    await t.pumpAndSettle();
    await t.tap(find.text('＋ 加一组（现 1 组）'));
    await t.pumpAndSettle();
    expect(find.text('第 2 组 / 共 2 组'), findsOneWidget);
    await t.tap(button);
    await t.pumpAndSettle();
    final updated = (await store.loadActiveSession())!;
    expect(updated.completedSetLogs.map((e) => e.setIndex), [1, 2]);
    expect(updated.completedSetLogs.map((e) => e.loadKg), [60, 60]);
    expect(updated.currentExerciseIndex, 1);
    expect(updated.completedSetsBySlot?[0], 2);
    expect(updated.completedSetsBySlot?[1] ?? 0, 0);
  });
  testWidgets(
    'two physical taps on one confirmation should not complete the next exercise',
    (t) async {
      final store = FitRelayStore();
      await open(t, store);
      await t.tap(button);
      await t.pump(const Duration(milliseconds: 90));
      await t.tap(button);
      await t.pumpAndSettle();
      final saved = (await store.loadActiveSession())!;
      expect(saved.completedSets, 1);
      expect(saved.currentExerciseIndex, 1);
    },
  );

  testWidgets('an idle screen still rejects a 40 ms double tap', (t) async {
    final store = FitRelayStore();
    await open(t, store);
    // Time passes without a frame until the first tap schedules one.
    await t.pump(const Duration(milliseconds: 500));
    await t.tap(button);
    await t.pump(const Duration(milliseconds: 40));
    await t.tap(button);
    await t.pumpAndSettle();
    final saved = (await store.loadActiveSession())!;
    expect(saved.completedSets, 1);
    expect(saved.currentExerciseIndex, 1);
  });

  testWidgets(
    'rapid second tap while leaving a completed set never logs a different exercise',
    (t) async {
      final store = FitRelayStore();
      await open(t, store);
      await t.tap(button);
      await t.pumpAndSettle();
      await t.tap(find.text('全部'));
      await t.pumpAndSettle();
      await t.tap(find.text('腿举'));
      await t.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('workout_completed_summary')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('workout_weight_display')),
        findsNothing,
      );
      expect(find.text('最后一组'), findsOneWidget);
      expect(find.text('60 kg × 12 次', findRichText: true), findsOneWidget);
      expect(find.text('已完成 · 继续训练'), findsOneWidget);
      await t.tap(button);
      await t.pump(const Duration(milliseconds: 90));
      await t.tap(button);
      await t.pumpAndSettle();
      final saved = (await store.loadActiveSession())!;
      expect(saved.completedSets, 1);
      expect(saved.currentExerciseIndex, 1);
      await t.pump(const Duration(milliseconds: 500));
      await t.tap(button);
      await t.pumpAndSettle();
      expect((await store.loadActiveSession())?.completedSets, 2);
    },
  );

  testWidgets('reduce to completed count keeps the saved set and advances', (
    t,
  ) async {
    final store = FitRelayStore();
    await open(t, store, firstSets: 2);
    await t.tap(button);
    await t.pumpAndSettle();
    await t.tap(find.text('调整'));
    await t.pumpAndSettle();
    await t.tap(find.text('− 减一组'));
    await t.pumpAndSettle();
    final saved = (await store.loadActiveSession())!;
    expect(saved.completedSets, 1);
    expect(saved.currentExerciseIndex, 1);
    expect(saved.plan.exercises.first.sets, 1);
    expect(saved.restEndsAtMs, isNull);
    expect((await store.loadExercisePresets())['leg_press']?.sets, 1);
    await t.tap(find.text('全部'));
    await t.pumpAndSettle();
    await t.tap(find.text('腿举'));
    await t.pumpAndSettle();
    await t.tap(find.text('调整'));
    await t.pumpAndSettle();
    expect(find.text('− 减一组'), findsNothing);
  });

  testWidgets(
    'a discarded next set cannot change a completed result after resume',
    (t) async {
      final store = FitRelayStore();
      await open(t, store, firstSets: 2, repeat: true);
      await t.tap(button);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('weight_plus_button')));
      await t.tap(find.byKey(const ValueKey('reps_plus_button')));
      await t.pumpAndSettle();
      await t.tap(find.text('全部'));
      await t.pumpAndSettle();
      await t.tap(find.text('已完成 0 / 1 组 · 30 kg'));
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
      final before = (await store.loadActiveSession())!;
      expect(before.completedSetLogs.map((s) => s.loadKg), [60, 30]);
      expect(before.lastLogIndexBySlot, {0: 0, 1: 1});
      expect(before.perExerciseReps[0], 13);
      expect(before.perExerciseLoadKg[0], greaterThan(60));
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await open(t, store, resume: before.copyWith(currentExerciseIndex: 0));
      await t.tap(find.text('调整'));
      await t.pumpAndSettle();
      await t.tap(find.text('− 减一组'));
      await t.pumpAndSettle();
      final after = (await store.loadActiveSession())!;
      expect(after.perExerciseLoadKg[0], 60);
      expect(after.perExerciseReps[0], 12);
      expect(after.perExerciseLoadKg[1], 30);
      expect(after.completedSets, 2);
      await t.tap(find.text('全部'));
      await t.pumpAndSettle();
      await t.tap(find.text('已完成 1 / 1 组 · 60 kg'));
      await t.pumpAndSettle();
      expect(find.text('60 kg × 12 次', findRichText: true), findsOneWidget);
      await t.tap(find.text('调整'));
      await t.pumpAndSettle();
      expect(find.textContaining('休息 '), findsNothing);
    },
  );

  testWidgets(
    'zero load and cardio show completed metrics without editing controls',
    (t) async {
      final store = FitRelayStore();
      await open(t, store, load: 0, finishWithCardio: true);
      await t.tap(button);
      await t.pumpAndSettle();
      await t.tap(find.text('全部'));
      await t.pumpAndSettle();
      await t.tap(find.text('腿举'));
      await t.pumpAndSettle();
      expect(find.text('12 次', findRichText: true), findsOneWidget);
      expect(find.byKey(const ValueKey('weight_plus_button')), findsNothing);
      await t.tap(find.text('全部'));
      await t.pumpAndSettle();
      await t.tap(find.text('跑步机快走'));
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
      await t.tap(find.text('全部'));
      await t.pumpAndSettle();
      await t.tap(find.text('跑步机快走'));
      await t.pumpAndSettle();
      expect(find.text('已完成时长'), findsOneWidget);
      expect(find.text('15 分钟', findRichText: true), findsOneWidget);
      expect(find.byKey(const ValueKey('reps_plus_button')), findsNothing);
      expect(find.textContaining('需要加练'), findsNothing);
    },
  );

  testWidgets('eight completed sets never offer a ninth', (t) async {
    final store = FitRelayStore();
    await open(t, store, firstSets: 8);
    for (var i = 0; i < 8; i++) {
      await t.tap(button);
      await t.pump(const Duration(milliseconds: 500));
      await t.pumpAndSettle();
    }
    expect((await store.loadActiveSession())?.completedSets, 8);
    await t.tap(find.text('全部'));
    await t.pumpAndSettle();
    await t.tap(find.text('腿举'));
    await t.pumpAndSettle();
    await t.tap(find.text('调整'));
    await t.pumpAndSettle();
    expect(find.textContaining('已达 8 组上限'), findsOneWidget);
    expect(find.textContaining('加一组'), findsNothing);
    expect(find.text('− 减一组'), findsNothing);
  });

  testWidgets(
    'summary and course pack preserve duplicate loads and edited cardio minutes',
    (t) async {
      final store = FitRelayStore();
      await open(t, store, repeat: true, finishWithCardio: true);
      for (var i = 0; i < 2; i++) {
        await t.tap(button);
        await t.pump(const Duration(milliseconds: 500));
        await t.pumpAndSettle();
      }
      await t.tap(find.byKey(const ValueKey('reps_plus_button')));
      await t.pumpAndSettle();
      await t.tap(button);
      await t.pumpAndSettle();
      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.completedSets, 3);
      expect(summary.cardioMinutes, 16);
      expect(summary.setLogs.map((row) => row.loadKg), [60, 30, 0]);
      expect(summary.performedExercises.map((ex) => ex.loadKg), [60, 30, 0]);
      expect(summary.performedExercises.last.cardioMinutes, 16);
    },
  );

  testWidgets(
    'finishing early omits the unperformed second occurrence of a move',
    (t) async {
      final store = FitRelayStore();
      await open(t, store, repeat: true);
      await t.tap(button);
      await t.pumpAndSettle();
      await t.tap(find.text('结束'));
      await t.pumpAndSettle();
      await t.tap(find.text('保存并结束'));
      await t.pumpAndSettle();
      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.performedExercises.single.loadKg, 60);
      expect(summary.completedSets, 1);
      expect(summary.endedEarly, isTrue);
    },
  );

  test('a live reorder keeps per-slot results for duplicate moves', () {
    WorkoutExercise leg(String id, int sets) => WorkoutExercise.fromJson({
      'exercise_slug': 'leg_press',
      'item_id': id,
      'sets': sets,
    });
    final a = leg('first', 2);
    final b = leg('second', 1);
    final c = leg('third', 3);
    final updated = reconcileLiveAdjustment(
      sentExercises: [a, b, c],
      adjustedExercises: [b, a, c],
      oldExerciseIndex: 0,
      oldCompletedIndices: {1},
      oldCompletedSetsBySlot: {0: 1, 1: 1},
      oldLastLogIndexBySlot: {0: 0, 1: 1},
      oldSetIndexByExercise: {0: 2, 1: 1},
      oldLoadByExercise: {0: 65, 1: 30},
      oldRepsByExercise: {},
      oldRestByExercise: {},
      oldSkippedIndices: {},
    );
    expect(updated.lastLogIndexBySlot, {0: 1, 1: 0});
    expect(updated.completedSetsBySlot, {0: 1, 1: 1});
    expect(updated.exerciseIndex, 1);
  });

  testWidgets('a legacy single move restores its last actual metrics', (
    t,
  ) async {
    final store = FitRelayStore();
    await open(t, store);
    await t.tap(button);
    await t.pumpAndSettle();
    final data = (await store.loadActiveSession())!.toJson()
      ..remove('last_log_index_by_slot');
    final legacy = ActiveWorkoutSession.fromJson(data).copyWith(
      currentExerciseIndex: 0,
      perExerciseLoadKg: {0: 65},
      perExerciseReps: {0: 13},
    );
    expect(legacy.lastLogIndexBySlot, isNull);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpAndSettle();
    await open(t, store, resume: legacy);
    expect(find.text('60 kg × 12 次', findRichText: true), findsOneWidget);
  });

  testWidgets('early finish keeps a partial move rather than its draft load', (
    t,
  ) async {
    final store = FitRelayStore();
    await open(t, store, firstSets: 2, repeat: true);
    await t.tap(button);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('weight_plus_button')));
    await t.pumpAndSettle();
    await t.tap(find.text('结束'));
    await t.pumpAndSettle();
    await t.tap(find.text('保存并结束'));
    await t.pumpAndSettle();
    final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
    expect(summary.performedExercises.single.loadKg, 60);
    expect(summary.completedSets, 1);
    expect((await store.loadExercisePresets())['leg_press']?.loadKg, 60);
  });

  testWidgets(
    'early finish after replacing a partial duplicate move omits unperformed slots',
    (t) async {
      final store = FitRelayStore();
      await open(t, store, firstSets: 2, repeat: true, load: 60, next: 30);
      await t.tap(button);
      await t.pumpAndSettle();
      final before = (await store.loadActiveSession())!;
      expect(before.completedSetsBySlot, {0: 1});
      expect(before.completedSetLogs.single.loadKg, 60);

      // Simulate replacing slot 0 after 1 completed set, leaving the duplicate
      // second slot unperformed and _completedSetsBySlot empty.
      final replacement = WorkoutExercise.fromJson({
        'item_id': before.plan.exercises.first.itemId,
        'exercise_slug': 'machine_leg_curl',
        'sets': 2,
        'rest_seconds': 0,
        'suggested_load_kg': 25,
      });
      final replaced = before.copyWith(
        plan: before.plan.copyWith(
          exercises: [replacement, ...before.plan.exercises.skip(1)],
        ),
        currentExerciseIndex: 0,
        perExerciseSetIndex: {...before.perExerciseSetIndex, 0: 1},
        completedSetsBySlot: const {},
        lastLogIndexBySlot: const {},
        perExerciseLoadKg: {...before.perExerciseLoadKg, 0: 25},
        perExerciseReps: {
          ...before.perExerciseReps,
          0: replacement.initialReps,
        },
        perExerciseRestSeconds: {...before.perExerciseRestSeconds, 0: 0},
        skippedExerciseIndices: const [],
      );
      await store.saveActiveSession(replaced);
      final resumed = (await store.loadActiveSession())!;
      expect(resumed.completedSetsBySlot, isEmpty);

      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      await open(t, store, resume: resumed);
      await t.tap(find.text('结束'));
      await t.pumpAndSettle();
      await t.tap(find.text('保存并结束'));
      await t.pumpAndSettle();

      final summary = t.widget<SummaryScreen>(find.byType(SummaryScreen));
      expect(summary.endedEarly, isTrue);
      expect(summary.completedSets, 1);
      expect(summary.completedSetsByExercise, {'leg_press': 1});
      expect(summary.setLogs.single.exerciseSlug, 'leg_press');
      expect(summary.setLogs.single.loadKg, 60);
      expect(summary.performedExercises, isEmpty);

      final derived = deriveExercisesForCoursePack(
        performedExercises: summary.performedExercises,
        setLogs: summary.setLogs,
        completedSetsByExercise: summary.completedSetsByExercise,
      );
      expect(derived.length, 1);
      expect(derived.single.slug, 'leg_press');
      expect(derived.single.loadKg, 60);
    },
  );

  testWidgets(
    'draft load discarded by reducing sets or finishing early does not overwrite preset',
    (t) async {
      final store = FitRelayStore();
      await open(t, store, firstSets: 2, load: 60, next: 30);
      await t.tap(button);
      await t.pumpAndSettle();
      expect((await store.loadExercisePresets())['leg_press']?.loadKg, 60);

      await t.tap(find.byKey(const ValueKey('weight_plus_button')));
      await t.pumpAndSettle();
      expect((await store.loadActiveSession())!.perExerciseLoadKg[0], 65);
      expect((await store.loadExercisePresets())['leg_press']?.loadKg, 60);

      await t.tap(find.text('调整'));
      await t.pumpAndSettle();
      await t.tap(find.text('− 减一组'));
      await t.pumpAndSettle();
      final afterReduce = await store.loadExercisePresets();
      expect(afterReduce['leg_press']?.loadKg, 60);
      expect(afterReduce['leg_press']?.sets, 1);

      // Edit draft load on the next unperformed exercise, then finish early.
      await t.tap(find.byKey(const ValueKey('weight_plus_button')));
      await t.pumpAndSettle();
      expect((await store.loadActiveSession())!.perExerciseLoadKg[1], 35);
      await t.tap(find.text('结束'));
      await t.pumpAndSettle();
      await t.tap(find.text('保存并结束'));
      await t.pumpAndSettle();

      final finalPresets = await store.loadExercisePresets();
      expect(finalPresets['leg_press']?.loadKg, 60);
      expect(finalPresets['machine_chest_press'], isNull);
    },
  );

  testWidgets('completed cardio adjust sheet omits skip and duration edits', (
    t,
  ) async {
    final store = FitRelayStore();
    await open(t, store, finishWithCardio: true);
    await t.tap(find.text('全部'));
    await t.pumpAndSettle();
    await t.tap(find.text('跑步机快走'));
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();

    await t.tap(find.text('全部'));
    await t.pumpAndSettle();
    await t.tap(find.text('跑步机快走'));
    await t.pumpAndSettle();
    await t.tap(find.text('调整'));
    await t.pumpAndSettle();

    expect(find.text('本项有氧已完成（15 分钟）'), findsOneWidget);
    expect(find.text('时长 15 分钟'), findsNothing);
    expect(find.text('跳过本动作'), findsNothing);
  });

  testWidgets('an incomplete eight-set exercise never offers a ninth set', (
    t,
  ) async {
    final store = FitRelayStore();
    await open(t, store, firstSets: 7);
    await t.tap(find.text('调整'));
    await t.pumpAndSettle();
    await t.tap(find.text('＋ 加一组（现 7 组）'));
    await t.pumpAndSettle();
    expect(find.text('第 1 组 / 共 8 组'), findsOneWidget);

    await t.tap(find.text('调整'));
    await t.pumpAndSettle();
    expect(find.textContaining('加一组'), findsNothing);
    expect(find.text('− 减一组'), findsOneWidget);

    Navigator.of(t.element(find.text('调整训练'))).pop();
    await t.pumpAndSettle();
    await t.tap(button);
    await t.pumpAndSettle();
    expect(find.text('第 2 组 / 共 8 组'), findsOneWidget);

    await t.tap(find.text('调整'));
    await t.pumpAndSettle();
    expect(find.textContaining('加一组'), findsNothing);
    expect(find.text('− 减一组'), findsOneWidget);
    expect((await store.loadActiveSession())!.plan.exercises.first.sets, 8);
  });
}
