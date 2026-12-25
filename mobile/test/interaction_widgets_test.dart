import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/history/history_screen.dart';
import 'package:suilian_ai/features/home/main_tab_shell.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/interaction_widgets.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('1. CompletionFeedbackButton', () {
    testWidgets('morphs, checks, bursts, validates, and settles cleanly', (
      tester,
    ) async {
      var calls = 0;
      var valid = false;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              child: CompletionFeedbackButton(
                label: '完成动作',
                onValidate: () => valid,
                onPressed: () => calls++,
                resetAfterComplete: true,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('完成动作'));
      await tester.pumpAndSettle();
      expect(calls, 0);

      valid = true;
      await tester.tap(find.text('完成动作'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls, 1);

      await tester.pumpAndSettle();
      expect(find.text('完成动作'), findsOneWidget);
    });

    testWidgets('supports hold mode with delayed callback and reduced motion', (
      tester,
    ) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              child: CompletionFeedbackButton(
                label: '保存',
                resetAfterComplete: false,
                delayCallbackUntilComplete: true,
                duration: const Duration(milliseconds: 400),
                onPressed: () => calls++,
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('保存'));
      await tester.pump(const Duration(milliseconds: 150));
      expect(calls, 0);

      await tester.pumpAndSettle();
      expect(calls, 1);

      // Reduced motion calls immediately.
      var rmCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: CompletionFeedbackButton(
                label: '立即完成',
                delayCallbackUntilComplete: true,
                onPressed: () => rmCalls++,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('立即完成'));
      await tester.pump();
      expect(rmCalls, 1);
    });
  });

  group('2. Linked Check-off in WorkoutScreen', () {
    testWidgets('checking set pill updates ring percent, count, and header tint', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: WorkoutScreen(plan: fallbackPlan(40)),
        ),
      );
      await tester.pumpAndSettle();

      Color headerColor() {
        final container = tester.widget<AnimatedContainer>(
          find.descendant(
            of: find.byKey(const ValueKey('workout_linked_header')),
            matching: find.byType(AnimatedContainer),
          ),
        );
        return (container.decoration as BoxDecoration).color!;
      }

      final initialColor = headerColor();
      expect(find.text('0%'), findsOneWidget);
      expect(find.text('第 1 组，共 3 组'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('check_set_pill_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('跳过休息'));
      await tester.pumpAndSettle();

      expect(find.text('第 2 组，共 3 组'), findsOneWidget);
      expect(find.text('0%'), findsNothing);
      expect(headerColor(), isNot(equals(initialColor)));
    });
  });

  group('3. StackedCardDeck', () {
    testWidgets('expands sequentially on tap and folds back neatly', (
      tester,
    ) async {
      bool? lastExpanded;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(20),
              child: StackedCardDeck(
                itemCount: 3,
                collapsedCardHeight: 70,
                expandedItemSpacing: 8,
                stackPeekOffset: 8,
                collapsedHint: '展开叠卡',
                expandedHint: '收起叠卡',
                onExpandedChanged: (v) => lastExpanded = v,
                itemBuilder: (context, index, expanded) => Card(
                  child: Center(child: Text('卡片 $index')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialHeight = tester.getSize(find.byType(Stack).first).height;
      expect(find.text('共 3 项 · 展开叠卡'), findsOneWidget);

      await tester.tap(find.text('共 3 项 · 展开叠卡'));
      await tester.pumpAndSettle();
      expect(lastExpanded, isTrue);
      expect(find.text('收起叠卡'), findsOneWidget);
      final expandedHeight = tester.getSize(find.byType(Stack).first).height;
      expect(expandedHeight, greaterThan(initialHeight));

      await tester.tap(find.text('收起叠卡'));
      await tester.pumpAndSettle();
      expect(lastExpanded, isFalse);
      expect(tester.getSize(find.byType(Stack).first).height, closeTo(initialHeight, 0.5));
    });
  });

  group('4. SnapTimelineCards', () {
    testWidgets('snaps vertically in HistoryScreen and toggles in PlanScreen', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final records = [
        WorkoutRecord(
          id: 'r1',
          completedAt: DateTime(2026, 12, 24, 18),
          durationSeconds: 1800,
          completedSets: 9,
          completedSetsByExercise: const {'machine_chest_press': 3},
          planTitle: '圣诞推胸',
        ),
        WorkoutRecord(
          id: 'r2',
          completedAt: DateTime(2026, 12, 22, 18),
          durationSeconds: 2100,
          completedSets: 12,
          completedSetsByExercise: const {'lat_pulldown': 4},
          planTitle: '背部强化',
        ),
        WorkoutRecord(
          id: 'r3',
          completedAt: DateTime(2026, 12, 20, 18),
          durationSeconds: 1500,
          completedSets: 8,
          completedSetsByExercise: const {'leg_press': 4},
          planTitle: '腿部训练',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HistoryScreen(records: records),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(SnapTimelineCards), findsOneWidget);
      expect(find.text('圣诞推胸'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);

      await tester.drag(
        find.descendant(
          of: find.byType(SnapTimelineCards),
          matching: find.byType(PageView),
        ),
        const Offset(0, -220),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('2'), findsOneWidget);

      // PlanScreen toggle into 节奏卡 mode.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PlanScreen(plan: fallbackPlan(40)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('节奏卡'));
      await tester.pumpAndSettle();
      expect(find.byType(SnapTimelineCards), findsOneWidget);
      expect(find.text('列表'), findsOneWidget);
    });
  });

  group('5. InertiaWheelPicker', () {
    testWidgets('drags with inertia, rubber-bands at bounds, and responds to taps', (
      tester,
    ) async {
      var selected = 40;
      const values = [15, 20, 25, 30, 35, 40, 45, 50, 60];

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: StatefulBuilder(
                  builder: (context, setState) => InertiaWheelPicker(
                    values: values,
                    selectedValue: selected,
                    unitLabel: '分钟',
                    itemExtent: 58,
                    onChanged: (v) => setState(() => selected = v),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Flick left to advance forward in values.
      await tester.fling(
        find.byType(InertiaWheelPicker),
        const Offset(-160, 0),
        900,
      );
      await tester.pumpAndSettle();
      expect(selected, greaterThan(40));

      // Strong fling right past min boundary rubber-bands back cleanly to min.
      await tester.fling(
        find.byType(InertiaWheelPicker),
        const Offset(600, 0),
        2200,
      );
      await tester.pumpAndSettle();
      expect(selected, values.first);

      // Tapping right side steps forward.
      final box = tester.getRect(find.byType(InertiaWheelPicker));
      await tester.tapAt(Offset(box.right - 30, box.center.dy));
      await tester.pumpAndSettle();
      expect(selected, greaterThan(values.first));
    });
  });

  group('6. CircularRevealTabScaffold & MainTabShell', () {
    testWidgets('switches tabs with circular reveal and fits 375x667 @ 1.2x in light & dark', (
      tester,
    ) async {
      final store = FitRelayStore();
      final api = ApiClient(store: store);
      final update = UpdateService(baseUrl: api.baseUrl);
      await tester.binding.setSurfaceSize(const Size(375, 667));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final theme in [AppTheme.light, AppTheme.dark]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(1.2),
              ),
              child: child!,
            ),
            home: MainTabShell(
              onLogout: () async {},
              apiClient: api,
              updateService: update,
              store: store,
              autoCheckUpdate: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('今天'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('课程'));
        await tester.pump(const Duration(milliseconds: 140));
        expect(find.byType(ClipPath), findsWidgets);
        await tester.pumpAndSettle();
        expect(find.text('课程包'), findsWidgets);
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('记录'));
        await tester.pumpAndSettle();
        expect(find.text('训练历史'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.tap(find.text('我的'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    });
  });
}
