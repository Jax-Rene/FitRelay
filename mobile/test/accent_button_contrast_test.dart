import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/course_packs/course_packs_screen.dart';
import 'package:suilian_ai/features/home/main_tab_shell.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final entry in <String, ({ThemeData theme, AppPalette palette})>{
    'light': (theme: AppTheme.light, palette: AppPalette.light),
    'dark': (theme: AppTheme.dark, palette: AppPalette.dark),
  }.entries) {
    testWidgets(
      'saved and template start pills keep contrasting text in ${entry.key} theme',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final store = FitRelayStore();
        await store.saveCoursePack(
          buildStarterCoursePacks().first.copyWith(
            id: 'saved',
            isBuiltIn: false,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: entry.value.theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: CoursePacksScreen(store: store),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final buttonFinder = find.widgetWithText(FilledButton, '开练');
        expect(buttonFinder, findsWidgets);
        final button = tester.widget<FilledButton>(buttonFinder.first);
        expect(
          button.style?.backgroundColor?.resolve(<WidgetState>{}),
          entry.value.palette.accent,
        );
        expect(
          button.style?.foregroundColor?.resolve(<WidgetState>{}),
          entry.value.palette.onAccent,
        );

        final template = tester.widget<FilledButton>(buttonFinder.at(1));
        expect(
          template.style?.backgroundColor?.resolve({}),
          entry.value.palette.panelSoft,
        );
        expect(
          template.style?.foregroundColor?.resolve({}),
          entry.value.palette.text,
        );
        for (final finder in [buttonFinder.first, buttonFinder.at(1)]) {
          final style = tester.widget<FilledButton>(finder).style!;
          expect(style.shape?.resolve({}), isA<StadiumBorder>());
          expect(tester.getSize(finder).height, greaterThanOrEqualTo(48));
          expect(
            find.descendant(
              of: finder,
              matching: find.byIcon(Icons.play_arrow_rounded),
            ),
            findsOneWidget,
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'minimized workout mini-bar continue button uses onAccent foreground in ${entry.key} theme',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        addTearDown(ActiveWorkoutCoordinator.instance.resetForTest);

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        const plan = WorkoutPlan(
          id: 'plan_mini_bar',
          title: '全身力量',
          goalSummary: '稳步训练',
          coachMessage: '控制节奏',
          estimatedMinutes: 35,
          source: 'local_fallback',
          exercises: [
            WorkoutExercise(
              itemId: 'item_1',
              slug: 'leg_press',
              name: '腿举',
              sets: 4,
              repsMin: 10,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 60,
              cue: '保持稳定',
            ),
          ],
        );
        ActiveWorkoutCoordinator.instance.minimizeWorkout(
          ActiveWorkoutSession(
            sessionId: 'sess_mini_bar',
            plan: plan,
            startedAtMs: nowMs - 60000,
            currentExerciseIndex: 0,
            perExerciseSetIndex: const {0: 1},
            perExerciseLoadKg: const {0: 60},
            perExerciseReps: const {0: 12},
            perExerciseRestSeconds: const {0: 90},
            completedSetLogs: const [],
            skippedExerciseIndices: const [],
            updatedAtMs: nowMs,
          ),
        );

        final mockHttp = MockClient((_) async => http.Response('{}', 404));
        final store = FitRelayStore();
        await tester.pumpWidget(
          MaterialApp(
            theme: entry.value.theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: MainTabShell(
              onLogout: () async {},
              apiClient: ApiClient(
                client: mockHttp,
                baseUrl: 'https://api.test',
                store: store,
              ),
              updateService: UpdateService(
                client: mockHttp,
                baseUrl: 'https://api.test',
              ),
              store: store,
              autoCheckUpdate: false,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        final miniBar = find.byKey(
          const ValueKey('persistent_workout_mini_bar'),
        );
        expect(miniBar, findsOneWidget);
        final continueTextFinder = find.descendant(
          of: miniBar,
          matching: find.text('继续'),
        );
        expect(continueTextFinder, findsOneWidget);
        final continueText = tester.widget<Text>(continueTextFinder);
        expect(continueText.style?.color, entry.value.palette.onAccent);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }
}
