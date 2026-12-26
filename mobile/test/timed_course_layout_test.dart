import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/course_packs/course_packs_screen.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  for (final scale in [1.0, 1.6, 2.0]) {
    testWidgets(
      'mixed course keeps full duration and previous uses at 320dp ${scale}x',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        await tester.binding.setSurfaceSize(const Size(320, 880));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final store = FitRelayStore();
        await store.saveCoursePack(
          const WorkoutCoursePack(
            id: 'mixed',
            name: '下班快练',
            createdAtMs: 1234,
            updatedAtMs: 1234,
            usageCount: 12,
            exercises: [
              WorkoutExercise(
                itemId: 'a',
                slug: 'leg_press',
                name: '腿举',
                sets: 4,
                loadKg: 30,
                repsMin: 10,
                repsMax: 12,
                restSeconds: 60,
                cue: '',
              ),
              WorkoutExercise(
                itemId: 'b',
                slug: 'ex_run',
                name: '跑步',
                sets: 1,
                loadKg: 0,
                repsMin: 2,
                repsMax: 2,
                restSeconds: 0,
                cue: '',
                blockType: 'cardio',
                targetDurationSeconds: 90,
              ),
            ],
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: CoursePacksScreen(store: store),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('已练 12 次'), findsOneWidget);
        expect(find.text('有氧 1 分 30 秒'), findsOneWidget);
        final button = find.widgetWithText(FilledButton, '开练').first;
        await tester.ensureVisible(button);
        expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
      },
    );
  }
}
