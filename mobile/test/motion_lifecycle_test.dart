import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/interaction_widgets.dart';
import 'package:suilian_ai/widgets/motion_widgets.dart';

void main() {
  Future<void> pushAndPopImmediately(
    WidgetTester tester, {
    required Widget page,
    required List<Finder> mountedFinders,
    bool disableAnimations = true,
  }) async {
    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        navigatorKey: navigatorKey,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: disableAnimations),
          child: child!,
        ),
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    );

    unawaited(
      navigatorKey.currentState!.push<void>(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (context, animation, secondaryAnimation) =>
              Scaffold(body: page),
        ),
      ),
    );
    await tester.pump();
    for (final finder in mountedFinders) {
      expect(finder, findsAtLeastNWidgets(1));
    }
    expect(tester.takeException(), isNull);

    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pumpAndSettle();
    for (final finder in mountedFinders) {
      expect(finder, findsNothing);
    }
    expect(tester.takeException(), isNull);
  }

  testWidgets(
    'CompletionSparkBurst and ErrorShake dispose cleanly with disabled animations',
    (tester) async {
      await pushAndPopImmediately(
        tester,
        mountedFinders: [
          find.byType(CompletionSparkBurst),
          find.byType(CompletionFeedbackButton),
          find.byType(ErrorShake),
        ],
        page: const Column(
          children: [
            CompletionFeedbackButton(label: '记录', onPressed: null),
            CompletionSparkBurst(
              playOnMount: true,
              color: Colors.orange,
              secondaryColor: Colors.amber,
              child: Text('完成庆祝'),
            ),
            ErrorShake(shakeCount: 0, child: Text('输入校验')),
          ],
        ),
      );
    },
  );

  testWidgets(
    'StackedCardDeck and SnapTimelineCards dispose cleanly when empty or single-item with disabled animations',
    (tester) async {
      await pushAndPopImmediately(
        tester,
        mountedFinders: [
          find.byType(StackedCardDeck),
          find.byType(SnapTimelineCards),
        ],
        page: Column(
          children: [
            StackedCardDeck(
              itemCount: 0,
              itemBuilder: (context, index, expanded) =>
                  const SizedBox.shrink(),
            ),
            StackedCardDeck(
              itemCount: 1,
              itemBuilder: (context, index, expanded) => const Text('单张卡片'),
            ),
            SizedBox(
              height: 220,
              child: SnapTimelineCards(
                itemCount: 0,
                cardBuilder: (context, index, isCentered) =>
                    const SizedBox.shrink(),
                nodePrimaryLabel: (index) => '$index',
              ),
            ),
          ],
        ),
      );
    },
  );

  testWidgets('CompletionSparkBurst and ErrorShake animate on normal trigger', (
    tester,
  ) async {
    var triggerKey = 0;
    var shakeCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: false),
          child: child!,
        ),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CompletionSparkBurst(
                    triggerKey: triggerKey,
                    color: Colors.orange,
                    secondaryColor: Colors.amber,
                    child: const Text('完成'),
                  ),
                  ErrorShake(shakeCount: shakeCount, child: const Text('校验')),
                  TextButton(
                    onPressed: () => setState(() {
                      triggerKey++;
                      shakeCount++;
                    }),
                    child: const Text('触发'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final burstPaint = find.descendant(
      of: find.byType(CompletionSparkBurst),
      matching: find.byType(CustomPaint),
    );
    expect(burstPaint, findsNothing);
    final restShakeX = tester.getTopLeft(find.text('校验')).dx;

    await tester.tap(find.text('触发'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));

    expect(burstPaint, findsOneWidget);
    expect(
      tester.getTopLeft(find.text('校验')).dx,
      isNot(closeTo(restShakeX, 0.1)),
    );

    await tester.pumpAndSettle();
    expect(burstPaint, findsNothing);
    expect(tester.getTopLeft(find.text('校验')).dx, closeTo(restShakeX, 0.01));
    expect(tester.takeException(), isNull);
  });
}
