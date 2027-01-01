import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/theme/app_theme.dart';

WorkoutExercise _makeExercise({
  required String slug,
  required String name,
  String blockType = 'strength',
  String cue = '动作保持稳定控制',
  double loadKg = 20,
}) => WorkoutExercise(
  itemId: 'item_$slug',
  slug: slug,
  name: name,
  blockType: blockType,
  sets: blockType == 'cardio' ? 1 : defaultStrengthSets,
  repsMin: blockType == 'cardio' ? 15 : defaultStrengthReps,
  repsMax: blockType == 'cardio' ? 15 : defaultStrengthReps,
  targetDurationSeconds: blockType == 'cardio' ? 900 : null,
  restSeconds: blockType == 'cardio' ? 0 : 90,
  loadKg: blockType == 'cardio' ? 0 : loadKg,
  cue: cue,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('resolveExerciseDetailEntry', () {
    test('returns curated catalog entry directly', () {
      final entry = resolveExerciseDetailEntry(
        _makeExercise(slug: 'machine_chest_press', name: '器械推胸'),
      );
      expect(entry.slug, 'machine_chest_press');
      expect(entry.hasLoopAnimation, isTrue);
      expect(entry.instructions, isNotEmpty);
    });

    test(
      'resolves legacy canonical slugs with loop animation and original slug',
      () {
        final cases = <(String slug, String name, ExerciseCategory category)>[
          ('leg_press', '腿举', ExerciseCategory.strength),
          ('lat_pulldown', '高位下拉', ExerciseCategory.strength),
          ('machine_leg_curl', '坐姿腿弯举', ExerciseCategory.strength),
          ('incline_treadmill_walk', '跑步机快走', ExerciseCategory.cardio),
          ('elliptical', '椭圆机', ExerciseCategory.cardio),
        ];

        for (final (slug, name, expectedCategory) in cases) {
          final isCardio = expectedCategory == ExerciseCategory.cardio;
          final entry = resolveExerciseDetailEntry(
            _makeExercise(
              slug: slug,
              name: name,
              blockType: isCardio ? 'cardio' : 'strength',
            ),
          );
          expect(entry.slug, slug, reason: '$slug must keep its own slug');
          expect(
            entry.name,
            name,
            reason: '$slug must keep Chinese display name',
          );
          expect(
            entry.hasLoopAnimation,
            isTrue,
            reason: '$slug should animate',
          );
          expect(entry.instructions, isNotEmpty);
          expect(entry.category, expectedCategory);
        }
      },
    );

    test('synthesizes safe fallback entry for unknown slugs', () {
      final entry = resolveExerciseDetailEntry(
        _makeExercise(
          slug: 'custom_unknown_move',
          name: '自定义训练动作',
          cue: '收紧核心，保持脊柱中立',
        ),
      );
      expect(entry.slug, 'custom_unknown_move');
      expect(entry.name, '自定义训练动作');
      expect(entry.images, hasLength(1));
      expect(entry.hasLoopAnimation, isFalse);
      expect(entry.instructions, isNotEmpty);
      expect(entry.instructions.first, '收紧核心，保持脊柱中立');
    });
  });

  testWidgets(
    'tapping PlanScreen exercise thumbnail opens detail and returns',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PlanScreen(plan: fallbackPlan(60)),
        ),
      );
      await tester.pumpAndSettle();

      final legPressThumb = find.byTooltip('查看腿举动作详情');
      expect(legPressThumb, findsOneWidget);
      await tester.tap(legPressThumb);
      await tester.pumpAndSettle();

      expect(find.byType(ExerciseDetailScreen), findsOneWidget);
      expect(find.text('腿举'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('发力肌群'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('发力肌群'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('动作步骤'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('动作步骤'), findsOneWidget);
      expect(find.text('返回计划'), findsOneWidget);

      await tester.tap(find.text('返回计划'));
      await tester.pumpAndSettle();

      expect(find.byType(ExerciseDetailScreen), findsNothing);
      expect(find.byType(PlanScreen), findsOneWidget);
    },
  );

  testWidgets('tapping PlanScreen exercise menu thumbnail opens detail', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: PlanScreen(plan: fallbackPlan(60)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('调整器械推胸'));
    await tester.pumpAndSettle();

    final sheetThumb = find.byTooltip('查看器械推胸动作详情').last;
    await tester.tap(sheetThumb);
    await tester.pumpAndSettle();

    expect(find.byType(ExerciseDetailScreen), findsOneWidget);
    expect(find.text('器械推胸'), findsOneWidget);
    expect(find.text('返回计划'), findsOneWidget);
  });

  testWidgets(
    'tapping WorkoutScreen thumbnail opens detail and keeps workout active',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: fallbackPlan(60)),
        ),
      );
      await tester.pumpAndSettle();

      final workoutThumb = find.byTooltip('查看腿举动作详情');
      expect(workoutThumb, findsOneWidget);
      await tester.tap(workoutThumb);
      await tester.pumpAndSettle();

      expect(find.byType(ExerciseDetailScreen), findsOneWidget);
      expect(find.text('返回训练'), findsOneWidget);

      await tester.tap(find.text('返回训练'));
      await tester.pumpAndSettle();

      expect(find.byType(ExerciseDetailScreen), findsNothing);
      expect(find.byType(WorkoutScreen), findsOneWidget);
      for (final key in ['workout_queue_0', 'workout_instruction']) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.text('腿举'),
          ),
          findsOneWidget,
        );
      }
      expect(find.byKey(const ValueKey('workout_focus_view')), findsOneWidget);
      expect(find.byKey(const ValueKey('complete_set_button')), findsOneWidget);
    },
  );
}
