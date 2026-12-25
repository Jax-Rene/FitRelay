import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
  });

  testWidgets(
    'collapsing B4 full-screen rest preserves ticking countdown in bottom bar',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: WorkoutScreen(plan: fallbackPlan(40)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      expect(find.text('1:30'), findsOneWidget);

      // Collapse full-screen rest instead of discarding it.
      await tester.tap(find.byKey(const ValueKey('rest_collapse_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('collapsed_rest_bar')), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      expect(find.textContaining('1:25'), findsOneWidget);

      // Tapping collapsed bar restores full-screen rest seamlessly.
      await tester.tap(find.byKey(const ValueKey('collapsed_rest_bar')));
      await tester.pumpAndSettle();
      expect(find.text('休息 · 点击任意处跳过'), findsOneWidget);
    },
  );

  testWidgets(
    'minimizing workout keeps active session and active rest in coordinator',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FitRelayStore();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) =>
                          WorkoutScreen(plan: fallbackPlan(40), store: store),
                    ),
                  ),
                  child: const Text('进入训练'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('进入训练'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();

      // Collapse rest then minimize workout via top-left button.
      await tester.tap(find.byKey(const ValueKey('rest_collapse_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workout_minimize_button')));
      await tester.pumpAndSettle();

      expect(find.byType(WorkoutScreen), findsNothing);
      expect(ActiveWorkoutCoordinator.instance.minimizedSession, isNotNull);
      expect(
        ActiveWorkoutCoordinator.instance.minimizedSession!.completedSets,
        1,
      );
      expect(
        ActiveWorkoutCoordinator.instance.minimizedSession!.restEndsAtMs,
        isNotNull,
      );
    },
  );

  testWidgets(
    'early end requires confirmation when unfinished sets remain',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: WorkoutScreen(plan: fallbackPlan(40)),
        ),
      );
      await tester.pumpAndSettle();

      // Complete 1 set then skip rest so sets remain unfinished.
      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pump();
      await tester.tap(find.text('休息 · 点击任意处跳过'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('结束'));
      await tester.pumpAndSettle();

      expect(find.text('提前结束训练？'), findsOneWidget);
      expect(find.textContaining('已完成 1 组'), findsOneWidget);

      await tester.tap(find.text('继续训练'));
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsOneWidget);
    },
  );

  testWidgets(
    'tapping weight opens direct numeric input sheet and updates load in 2 taps',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: WorkoutScreen(plan: fallbackPlan(40)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('workout_weight_display')));
      await tester.pumpAndSettle();

      expect(find.text('设置重量（kg）'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('direct_weight_input')),
        '42.5',
      );
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();

      expect(find.text('42.5'), findsOneWidget);
    },
  );

  testWidgets(
    'PlanScreen auto-caches today plan and HomeScreen offers instant reopen',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FitRelayStore();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: PlanScreen(plan: fallbackPlan(40), store: store),
        ),
      );
      await tester.pumpAndSettle();

      final cached = await store.loadTodayCachedPlan();
      expect(cached, isNotNull);
      expect(cached!.title, fallbackPlan(40).title);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: HomeScreen(
            date: DateTime.now(),
            environmentService: _StubEnv(),
            autoCheckUpdate: false,
            store: store,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('cached_today_plan_banner')),
        findsOneWidget,
      );
    },
  );

  test('pickQuickSwapCandidates returns 3 same-muscle safe alternatives', () {
    const current = WorkoutExercise(
      itemId: 'i1',
      slug: 'machine_chest_press',
      name: '器械推胸',
      sets: 4,
      repsMin: 12,
      repsMax: 12,
      restSeconds: 90,
      loadKg: 30,
      cue: '',
    );
    final candidates = const LocalWorkoutPlanner().pickQuickSwapCandidates(
      current: current,
      excludeSlugs: const {'machine_chest_press'},
      frequentSlugs: const {'dumbbell_bench_press'},
      constraints: const {},
      limit: 3,
    );
    expect(candidates, hasLength(3));
    expect(candidates.first.entry.slug, 'dumbbell_bench_press');
    expect(candidates.every((c) => c.entry.muscle == '胸部'), isTrue);
  });

  test('exerciseDisplayName localizes common catalog exercises to Chinese', () {
    expect(
      exerciseDisplayName('machine_chest_press', fallbackName: 'Machine Press'),
      '器械推胸',
    );
    expect(
      exerciseDisplayName('barbell_curl', fallbackName: 'Barbell Curl'),
      '杠铃弯举',
    );
  });
}

class _StubEnv implements EnvironmentService {
  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async => EnvironmentSnapshot(
    locationLabel: '上海市',
    weatherLabel: '晴 24°',
    humidity: 50,
    updatedAt: DateTime.now(),
  );
}
