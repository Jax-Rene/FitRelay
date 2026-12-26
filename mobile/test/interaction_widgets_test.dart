import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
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

double _contrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final lighter = l1 > l2 ? l1 : l2;
  final darker = l1 > l2 ? l2 : l1;
  return (lighter + 0.05) / (darker + 0.05);
}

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

    testWidgets(
      'uses AA-contrasting foreground on orange surfaces in dark and light themes',
      (tester) async {
        for (final theme in [AppTheme.dark, AppTheme.light]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(24),
                  child: CompletionFeedbackButton(
                    label: '完成动作',
                    onPressed: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final material = tester.widget<Material>(
            find.descendant(
              of: find.byType(CompletionFeedbackButton),
              matching: find.byType(Material),
            ),
          );
          final text = tester.widget<Text>(find.text('完成动作'));
          expect(material.color, isNotNull);
          expect(text.style?.color, isNotNull);
          expect(
            _contrastRatio(material.color!, text.style!.color!),
            greaterThanOrEqualTo(4.5),
          );
        }
      },
    );
  });

  group('2. Linked Check-off in WorkoutScreen', () {
    testWidgets('completing a set advances segmented progress and enters full-screen rest', (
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

      expect(find.text('第 1 组 / 共 3 组'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('complete_set_button')));
      await tester.pumpAndSettle();
      expect(find.text('休息 · 点击任意处跳过'), findsOneWidget);

      await tester.tap(find.text('休息 · 点击任意处跳过'));
      await tester.pumpAndSettle();

      expect(find.text('第 2 组 / 共 3 组'), findsOneWidget);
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

      // HistoryScreen defaults to scannable List view and toggles cleanly into SnapTimelineCards.
      expect(find.text('圣诞推胸'), findsOneWidget);
      await tester.tap(find.text('时间线'));
      await tester.pumpAndSettle();

      expect(find.byType(SnapTimelineCards), findsOneWidget);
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

      // PlanScreen displays Direction B vertical timeline without redundant mode switch.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PlanScreen(plan: fallbackPlan(40)),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('为什么这样排'), findsOneWidget);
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
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.byType(FadeTransition), findsWidgets);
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

  group('7. SlideToStartButton', () {
    testWidgets(
      'meets AA contrast, exposes Semantics enabled/onTap, prevents double fire, and resets after cancel',
      (tester) async {
        var triggers = 0;

        for (final theme in [AppTheme.dark, AppTheme.light]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(20),
                  child: SlideToStartButton(
                    label: '开始训练  →',
                    hint: '滑动或点击开始  →',
                    enabled: true,
                    onTrigger: () => triggers++,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final track = tester.widget<Container>(
            find
                .descendant(
                  of: find.byType(SlideToStartButton),
                  matching: find.byType(Container),
                )
                .first,
          );
          final bg = (track.decoration as BoxDecoration?)?.color;
          final label = tester.widget<Text>(find.text('开始训练  →'));
          expect(bg, isNotNull);
          expect(label.style?.color, isNotNull);
          expect(
            _contrastRatio(bg!, label.style!.color!),
            greaterThanOrEqualTo(4.5),
          );
        }

        // Enabled semantics include button, enabled state, and tap action.
        final enabledNode = tester.getSemantics(
          find.bySemanticsLabel('开始训练  →'),
        );
        expect(
          enabledNode,
          matchesSemantics(
            label: '开始训练  →',
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            hasTapAction: true,
          ),
        );

        // Semantics tap fires once; rapid pointer tap during cooldown does not double fire.
        enabledNode.owner!.performAction(
          enabledNode.id,
          SemanticsAction.tap,
        );
        await tester.pump();
        expect(triggers, 1);

        await tester.tap(find.byType(SlideToStartButton));
        await tester.pump();
        expect(triggers, 1);

        await tester.pump(const Duration(milliseconds: 400));

        // Partial drag followed by cancel resets thumb and label opacity without firing.
        final rect = tester.getRect(find.byType(SlideToStartButton));
        final cancelGesture = await tester.startGesture(
          Offset(rect.left + 24, rect.center.dy),
        );
        await cancelGesture.moveBy(const Offset(30, 0));
        await tester.pump();
        await cancelGesture.moveBy(const Offset(80, 0));
        await tester.pump();
        expect(find.byIcon(Icons.arrow_forward_rounded), findsOneWidget);

        await cancelGesture.cancel();
        await tester.pump();
        expect(find.byIcon(Icons.arrow_forward_rounded), findsNothing);
        final resetOpacity = tester.widget<Opacity>(
          find.descendant(
            of: find.byType(SlideToStartButton),
            matching: find.byType(Opacity),
          ),
        );
        expect(resetOpacity.opacity, 1.0);
        expect(triggers, 1);

        // Full swipe triggers once and prevents immediate double fire on tap.
        final swipeGesture = await tester.startGesture(
          Offset(rect.left + 24, rect.center.dy),
        );
        await swipeGesture.moveBy(const Offset(30, 0));
        await tester.pump();
        await swipeGesture.moveBy(Offset(rect.width * 0.9, 0));
        await tester.pump();
        await swipeGesture.up();
        await tester.pump();
        expect(triggers, 2);

        await tester.tap(find.byType(SlideToStartButton));
        await tester.pump();
        expect(triggers, 2);
        await tester.pump(const Duration(milliseconds: 400));

        // Disabled semantics expose disabled state without tap action and ignore input.
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark,
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(20),
                child: SlideToStartButton(
                  label: '开始训练  →',
                  hint: '滑动或点击开始  →',
                  enabled: false,
                  onTrigger: () => triggers++,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final disabledNode = tester.getSemantics(
          find.bySemanticsLabel('开始训练  →'),
        );
        expect(
          disabledNode,
          matchesSemantics(
            label: '开始训练  →',
            isButton: true,
            hasEnabledState: true,
            isEnabled: false,
            hasTapAction: false,
          ),
        );
        await tester.tap(find.byType(SlideToStartButton));
        await tester.pump();
        expect(triggers, 2);
      },
    );
  });
}
