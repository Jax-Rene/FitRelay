import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/local_store.dart';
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
    ActiveWorkoutSession? resume,
    bool repeat = false,
  }) async {
    await t.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final plan = WorkoutPlan.fromJson({
      'exercises': [
        <String, dynamic>{
          'exercise_slug': 'leg_press',
          'sets': 1,
          'rest_seconds': 0,
          'suggested_load_kg': load,
        },
        <String, dynamic>{
          'exercise_slug': repeat ? 'leg_press' : 'machine_chest_press',
          'sets': 1,
          'rest_seconds': 0,
          'suggested_load_kg': next,
        },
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
}
