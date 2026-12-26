import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  Future<void> activate(String key) async {
    await AccountPreferences.activateForLogin(
      await SharedPreferences.getInstance(),
      origin: 'https://exercise.test',
      apiKey: key,
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await activate('account-a');
  });

  Future<void> prepare(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }

  for (final remove in [true, false]) {
    testWidgets(
      'opening a plan dialog before switching accounts cannot commit ${remove ? "a removal" : "an adjustment"}',
      (tester) async {
        await prepare(tester);
        final store = FitRelayStore();
        final plan = WorkoutPlan.fromJson({
          'exercises': [
            <String, dynamic>{'exercise_slug': 'leg_press', 'sets': 2},
            <String, dynamic>{
              'exercise_slug': 'machine_chest_press',
              'sets': 2,
            },
          ],
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: PlanScreen(plan: plan, store: store),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('腿举'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(remove ? '从计划中移除' : '调整重量或组数'));
        await tester.pumpAndSettle();
        final save = find.text(remove ? '确认移除' : '保存调整');
        expect(save, findsOneWidget);
        await activate('account-b');
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(find.text('腿举'), findsOneWidget);
        expect(await store.loadTodayCachedPlan(), isNull);
        expect(await store.loadExercisePresets(), isEmpty);
      },
    );
  }

  for (final detail in [true, false]) {
    testWidgets(
      'switching accounts invalidates an open exercise ${detail ? "detail" : "picker"}',
      (tester) async {
        await prepare(tester);
        final key = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            navigatorKey: key,
            home: const SizedBox.shrink(),
          ),
        );
        final result = key.currentState!.push<ExerciseCatalogEntry>(
          MaterialPageRoute(
            builder: (_) => const ExerciseLibraryScreen(
              initialMuscle: '胸部',
              selectionMode: true,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilterChip, '哑铃'));
        await tester.pumpAndSettle();
        final row = find.text('哑铃卧推');
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        if (detail) {
          await tester.tap(row);
          await tester.pumpAndSettle();
          expect(find.byType(ExerciseDetailScreen), findsOneWidget);
        }
        await activate('account-b');
        if (detail) {
          await tester.tap(find.text('添加这个动作'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byTooltip('选择 哑铃卧推'));
        await tester.pumpAndSettle();
        expect(find.byType(ExerciseLibraryScreen), findsOneWidget);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.byType(ExerciseDetailScreen), findsNothing);
        key.currentState!.pop();
        await tester.pumpAndSettle();
        expect(await result, isNull);
      },
    );
  }
}
