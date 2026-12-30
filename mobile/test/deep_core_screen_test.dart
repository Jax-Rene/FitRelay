import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
    addTearDown(ActiveWorkoutCoordinator.instance.resetForTest);
  });

  for (final live in [false, true]) {
    testWidgets('mat swap ignores previous strength loads (live: $live)', (
      t,
    ) async {
      final store = FitRelayStore();
      await store.saveExercisePreset(slug: 'ex_dead_bug', loadKg: 10, sets: 5);
      final plan = WorkoutPlan.fromJson({
        'exercises': [
          {
            'item_id': 'pelvis',
            'exercise_slug': 'ex_pelvic_tilt',
            'block_type': 'core',
            'sets': 2,
            'target_duration_seconds': 45,
          },
        ],
      }).copyWith(trainingStyle: TrainingStyle.matPilates);
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: live
              ? WorkoutScreen(plan: plan, store: store)
              : PlanScreen(plan: plan, store: store),
        ),
      );
      await t.pumpAndSettle();
      if (!live) {
        await t.tap(find.byIcon(Icons.more_horiz_rounded));
        await t.pumpAndSettle();
      }
      await t.tap(find.text(live ? '换动作' : '替换动作'));
      await t.pumpAndSettle();
      await t.tap(find.text('死虫式'));
      await t.pumpAndSettle();
      final updated = live
          ? (await store.loadActiveSession())!.plan
          : (await store.loadTodayCachedPlan())!;
      final swapped = updated.exercises.single;
      expect(swapped.slug, 'ex_dead_bug');
      expect(swapped.itemId, 'pelvis');
      expect(swapped.sets, 2);
      expect(swapped.targetDurationSeconds, 45);
      expect(swapped.loadKg, 0);
      expect(find.text(swapped.cue), findsOneWidget);
    });
  }

  testWidgets('Pilates cues and constraints survive a live change and resume', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final store = FitRelayStore();
    final api = ApiClient(
      store: store,
      baseUrl: 'https://offline.fitrelay.test',
      client: MockClient((_) async => http.Response('{}', 503)),
    );
    final initial = WorkoutPlan.fromJson({
      'title': '全身训练',
      'exercises': [
        {'exercise_slug': 'leg_press', 'sets': 3, 'suggested_load_kg': 30},
      ],
    });

    Future<void> show(Widget screen) async {
      await t.pumpWidget(MaterialApp(theme: AppTheme.light, home: screen));
      await t.pumpAndSettle();
    }

    Future<void> tap(String text) async {
      final target = find.text(text);
      await t.ensureVisible(target);
      await t.tap(target);
      await t.pumpAndSettle();
    }

    await show(WorkoutScreen(plan: initial, store: store, apiClient: api));
    await tap('调整');
    await t.enterText(find.byType(TextField), '改练普拉提深层核心，今天不练腿');
    await t.pump();
    await tap('重排剩余训练');
    final updated = (await store.loadActiveSession())!.plan;
    expect(updated.trainingStyle, TrainingStyle.matPilates);
    expect(updated.sessionAvoidedFocus, contains('legs'));
    final cue = updated.exercises.first.cue;
    expect(cue, isNotEmpty);
    expect(find.text(cue), findsOneWidget);
    expect(find.byKey(const ValueKey('set_timer_toggle')), findsOneWidget);

    await tap('调整');
    await tap('只剩 15 分钟');
    final saved = (await store.loadActiveSession())!;
    expect(saved.plan.trainingStyle, TrainingStyle.matPilates);
    expect(saved.plan.sessionAvoidedFocus, contains('legs'));
    expect(saved.plan.sessionMaxMinutes, 15);
    final first = saved.plan.exercises.first;
    expect(first.loadKg, 0);
    await show(PlanScreen(plan: saved.plan, store: store, apiClient: api));
    expect(find.text(first.cue), findsOneWidget);
    await show(
      WorkoutScreen(
        plan: initial,
        store: store,
        resumeSession: saved,
        apiClient: api,
      ),
    );
    expect(find.text(first.cue), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
