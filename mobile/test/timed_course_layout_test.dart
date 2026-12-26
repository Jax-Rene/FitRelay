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

  test(
    'formatCoursePackExerciseSummary formats timed holds, cardio, and strength entries',
    () {
      expect(
        formatCoursePackExerciseSummary(
          const WorkoutExercise(
            itemId: 'a',
            slug: 'ex_weighted_front_plank',
            name: '负重平板支撑',
            sets: 4,
            loadKg: 10,
            repsMin: 12,
            repsMax: 12,
            targetDurationSeconds: 30,
            restSeconds: 60,
            cue: '',
          ),
        ),
        '4 组 × 30 秒 · 10 kg',
      );
      expect(
        formatCoursePackExerciseSummary(
          const WorkoutExercise(
            itemId: 'b',
            slug: 'ex_bodyweight_incline_side_plank',
            name: '上斜侧平板支撑',
            sets: 4,
            loadKg: 0,
            repsMin: 12,
            repsMax: 12,
            targetDurationSeconds: 30,
            restSeconds: 60,
            cue: '',
          ),
        ),
        '4 组 × 30 秒',
      );
      expect(
        formatCoursePackExerciseSummary(
          const WorkoutExercise(
            itemId: 'c',
            slug: 'ex_bodyweight_incline_side_plank',
            name: '上斜侧平板支撑',
            sets: 1,
            loadKg: 0,
            repsMin: 12,
            repsMax: 12,
            targetDurationSeconds: 30,
            restSeconds: 60,
            cue: '',
          ),
        ),
        '30 秒',
      );
      expect(
        formatCoursePackExerciseSummary(
          const WorkoutExercise(
            itemId: 'd',
            slug: 'ex_run',
            name: '原地跑步',
            blockType: 'cardio',
            sets: 1,
            loadKg: 10,
            repsMin: 15,
            repsMax: 15,
            targetDurationSeconds: 900,
            restSeconds: 0,
            cue: '',
          ),
        ),
        '15 分钟',
      );
      expect(
        formatCoursePackExerciseSummary(
          const WorkoutExercise(
            itemId: 'e',
            slug: 'ex_run',
            name: '原地跑步',
            blockType: 'cardio',
            sets: 3,
            loadKg: 10,
            repsMin: 2,
            repsMax: 2,
            targetDurationSeconds: 90,
            restSeconds: 30,
            cue: '',
          ),
        ),
        '3 组 × 1 分 30 秒',
      );
      expect(
        formatCoursePackExerciseSummary(
          const WorkoutExercise(
            itemId: 'f',
            slug: 'leg_press',
            name: '腿举',
            sets: 4,
            loadKg: 30,
            repsMin: 12,
            repsMax: 12,
            restSeconds: 90,
            cue: '',
          ),
        ),
        '4 组 × 12 次 · 30 kg',
      );
      expect(
        formatCoursePackExerciseSummary(
          const WorkoutExercise(
            itemId: 'g',
            slug: 'push_up',
            name: '标准俯卧撑',
            sets: 4,
            loadKg: 0,
            repsMin: 10,
            repsMax: 12,
            restSeconds: 75,
            cue: '',
          ),
        ),
        '4 组 × 10–12 次',
      );
    },
  );

  testWidgets('new course sheet instructions cover timed and regular moves', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = FitRelayStore();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: CoursePacksScreen(store: store),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('新建 +'));
    await tester.pumpAndSettle();

    expect(find.text('从动作库添加动作。计时动作按时长记录，其他动作会带入常用重量和组数。'), findsOneWidget);
    expect(find.textContaining('4 组 × 12 次'), findsNothing);
  });
}
