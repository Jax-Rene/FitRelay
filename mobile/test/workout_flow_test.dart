import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('reducing a set decrements target sets without completing a set', (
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
    expect(find.text('第 1 组，共 3 组'), findsOneWidget);

    await tester.ensureVisible(find.text('调整本动作'));
    await tester.tap(find.text('调整本动作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('减少一组'));
    await tester.pumpAndSettle();

    expect(find.text('第 1 组，共 2 组'), findsOneWidget);
    final saved = await FitRelayStore().loadActiveSession();
    expect(saved?.completedSets, 0);
  });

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

    expect(find.text('继续未完成训练'), findsOneWidget);
    expect(find.textContaining('已完成 1 组'), findsOneWidget);
    expect(find.text('继续训练  →'), findsOneWidget);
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
    // Complete 1 set of exercise 1 (leg_press), dismiss rest sheet.
    await tester.ensureVisible(find.text('完成本组'));
    await tester.tap(find.text('完成本组'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('跳过休息'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 组，共 3 组'), findsOneWidget);

    // Switch to exercise 2 and back to exercise 1.
    await tester.tap(find.text('全部动作 ≡'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('器械推胸'));
    await tester.pumpAndSettle();
    expect(find.text('第 1 组，共 3 组'), findsOneWidget);

    await tester.tap(find.text('全部动作 ≡'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('腿举'));
    await tester.pumpAndSettle();
    expect(find.text('第 2 组，共 3 组'), findsOneWidget);
  });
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
