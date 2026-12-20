import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/brand_mark.dart';
import 'package:suilian_ai/widgets/motion_widgets.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('motion primitives settle cleanly and respect reduced motion', (
    tester,
  ) async {
    var shakeCount = 0;
    var burstKey = 0;
    var countTarget = 12;
    var valueText = '40';

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Column(
              children: [
                const StaggeredEntrance(
                  index: 3,
                  child: BrandMark(size: 44, animateEntrance: true),
                ),
                ErrorShake(
                  shakeCount: shakeCount,
                  child: AnimatedValueText(valueText),
                ),
                CompletionSparkBurst(
                  triggerKey: burstKey,
                  playOnMount: true,
                  color: AppColors.sage,
                  secondaryColor: AppColors.accent,
                  child: const Text('完成'),
                ),
                AnimatedCountUp(target: countTarget, suffix: ' 组'),
                TextButton(
                  onPressed: () => setState(() {
                    shakeCount++;
                    burstKey++;
                    countTarget = 18;
                    valueText = '45';
                  }),
                  child: const Text('触发'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('12 组'), findsOneWidget);
    expect(find.text('40'), findsOneWidget);

    await tester.tap(find.text('触发'));
    await tester.pumpAndSettle();
    expect(find.text('18 组'), findsOneWidget);
    expect(find.text('45'), findsOneWidget);
  });

  testWidgets('disableAnimations renders final states immediately', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: Column(
              children: [
                StaggeredEntrance(
                  index: 5,
                  child: Text('即时可见'),
                ),
                AnimatedCountUp(target: 24, suffix: ' 次'),
                AnimatedValueText('60 秒'),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    expect(find.text('即时可见'), findsOneWidget);
    expect(find.text('24 次'), findsOneWidget);
    expect(find.text('60 秒'), findsOneWidget);
  });

  testWidgets('TactilePress forwards taps cleanly to child FilledButton', (
    tester,
  ) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: TactilePress(
            haptic: true,
            child: FilledButton(
              onPressed: () => tapped++,
              child: const Text('开始'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('开始'));
    await tester.pumpAndSettle();
    expect(tapped, 1);
  });

  testWidgets('PlanScreen and fresh SummaryScreen settle cleanly', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: PlanScreen(plan: fallbackPlan(40)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('开始训练  →'), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: const SummaryScreen(
          completedSets: 9,
          durationSeconds: 1800,
          completedSetsByExercise: {'leg_press': 3, 'lat_pulldown': 3},
          saveRecord: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('今天完成了'), findsOneWidget);
    expect(find.text('9'), findsOneWidget);
  });
}
