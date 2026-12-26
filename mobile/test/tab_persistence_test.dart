import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/interaction_widgets.dart';

class _TrackedTab extends StatefulWidget {
  const _TrackedTab({
    required this.index,
    required this.initCounts,
    required this.disposeCounts,
    required this.focusNodes,
    required this.scrollControllers,
  });

  final int index;
  final Map<int, int> initCounts;
  final Map<int, int> disposeCounts;
  final Map<int, FocusNode> focusNodes;
  final Map<int, ScrollController> scrollControllers;

  @override
  State<_TrackedTab> createState() => _TrackedTabState();
}

class _TrackedTabState extends State<_TrackedTab> {
  int _counter = 0;
  late final FocusNode _focusNode = FocusNode();
  late final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.initCounts[widget.index] =
        (widget.initCounts[widget.index] ?? 0) + 1;
    widget.focusNodes[widget.index] = _focusNode;
    widget.scrollControllers[widget.index] = _scrollController;
  }

  @override
  void dispose() {
    widget.disposeCounts[widget.index] =
        (widget.disposeCounts[widget.index] ?? 0) + 1;
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focusNode,
      child: Column(
        children: [
          TextButton(
            key: ValueKey('inc_${widget.index}'),
            onPressed: () => setState(() => _counter++),
            child: Text('标签 ${widget.index} 计数: $_counter'),
          ),
          Expanded(
            child: ListView.builder(
              key: ValueKey('list_${widget.index}'),
              controller: _scrollController,
              itemCount: 30,
              itemBuilder: (_, i) =>
                  SizedBox(height: 48, child: Text('项目 ${widget.index}-$i')),
            ),
          ),
        ],
      ),
    );
  }
}

void main() {
  testWidgets(
    'CircularRevealTabScaffold preserves state across animated and nonanimated switches and disposes on unmount',
    (tester) async {
      final initCounts = <int, int>{};
      final disposeCounts = <int, int>{};
      final focusNodes = <int, FocusNode>{};
      final scrollControllers = <int, ScrollController>{};
      final controller = CircularRevealTabController();

      Widget buildApp({
        required bool disableAnimations,
        String accountKey = 'acct_1',
        bool mounted = true,
      }) {
        return MaterialApp(
          theme: AppTheme.light,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: disableAnimations),
            child: child!,
          ),
          home: mounted
              ? KeyedSubtree(
                  key: ValueKey(accountKey),
                  child: CircularRevealTabScaffold(
                    controller: controller,
                    tabs: [
                      for (var i = 0; i < 3; i++)
                        CircularRevealTabItem(
                          label: '分页$i',
                          icon: Icons.circle_outlined,
                          activeIcon: Icons.circle,
                          builder: (_) => _TrackedTab(
                            index: i,
                            initCounts: initCounts,
                            disposeCounts: disposeCounts,
                            focusNodes: focusNodes,
                            scrollControllers: scrollControllers,
                          ),
                        ),
                    ],
                  ),
                )
              : const Scaffold(body: SizedBox.shrink()),
        );
      }

      Finder tabSubtree(int index) => find.descendant(
        of: find.byType(CircularRevealTabScaffold),
        matching: find.byKey(ValueKey<int>(index), skipOffstage: false),
        skipOffstage: false,
      );

      T tabWrapper<T extends Widget>(int index) => tester.widget<T>(
        find
            .descendant(
              of: tabSubtree(index),
              matching: find.byType(T, skipOffstage: false),
              skipOffstage: false,
            )
            .first,
      );

      // Initial mount lazily initializes only tab 0.
      await tester.pumpWidget(buildApp(disableAnimations: false));
      await tester.pumpAndSettle();
      expect(initCounts, {0: 1});
      expect(disposeCounts, isEmpty);

      // Mutate counter, scroll offset, and focus in tab 0.
      await tester.tap(find.byKey(const ValueKey('inc_0')));
      await tester.pump();
      expect(find.text('标签 0 计数: 1'), findsOneWidget);
      scrollControllers[0]!.jumpTo(200);
      await tester.pump();
      focusNodes[0]!.requestFocus();
      await tester.pump();
      expect(focusNodes[0]!.hasFocus, isTrue);

      // Animated switch 0 -> 1: only incoming tab fades, outgoing tab loses focus.
      await tester.tap(find.text('分页1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(initCounts, {0: 1, 1: 1});
      expect(disposeCounts, isEmpty);
      expect(focusNodes[0]!.hasFocus, isFalse);
      expect(focusNodes[0]!.canRequestFocus, isFalse);

      final tab0MidFade = tabWrapper<FadeTransition>(0);
      final tab1MidFade = tabWrapper<FadeTransition>(1);
      expect(tab0MidFade.opacity.value, 1.0);
      expect(tab1MidFade.opacity.value, greaterThan(0.0));
      expect(tab1MidFade.opacity.value, lessThan(1.0));

      // Once settled, inactive tab 0 is offstage with tickers/semantics/focus/pointers off.
      await tester.pumpAndSettle();
      expect(tabWrapper<Offstage>(0).offstage, isTrue);
      expect(tabWrapper<TickerMode>(0).enabled, isFalse);
      expect(tabWrapper<ExcludeSemantics>(0).excluding, isTrue);
      expect(tabWrapper<ExcludeFocus>(0).excluding, isTrue);
      expect(tabWrapper<IgnorePointer>(0).ignoring, isTrue);

      // Mutate tab 1, then rapid-switch 1 -> 2 -> 0 mid-animation.
      await tester.tap(find.byKey(const ValueKey('inc_1')));
      await tester.pump();
      expect(find.text('标签 1 计数: 1'), findsOneWidget);

      await tester.tap(find.text('分页2'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(find.text('分页0'));
      await tester.pumpAndSettle();

      expect(initCounts, {0: 1, 1: 1, 2: 1});
      expect(disposeCounts, isEmpty);
      expect(find.text('标签 0 计数: 1'), findsOneWidget);
      expect(scrollControllers[0]!.offset, 200);
      expect(focusNodes[0]!.canRequestFocus, isTrue);

      // Non-animated (reduced motion) switching preserves state without re-init.
      await tester.pumpWidget(buildApp(disableAnimations: true));
      await tester.pump();

      controller.switchTo(1);
      await tester.pump();
      expect(find.text('标签 1 计数: 1'), findsOneWidget);
      expect(tabWrapper<Offstage>(0).offstage, isTrue);

      await tester.tap(find.byKey(const ValueKey('inc_1')));
      await tester.pump();
      expect(find.text('标签 1 计数: 2'), findsOneWidget);

      await tester.tap(find.text('分页0'));
      await tester.pump();
      expect(find.text('标签 0 计数: 1'), findsOneWidget);
      expect(scrollControllers[0]!.offset, 200);
      expect(initCounts, {0: 1, 1: 1, 2: 1});
      expect(disposeCounts, isEmpty);

      // Keyed account reset disposes all visited tabs and recreates tab 0 fresh.
      await tester.pumpWidget(
        buildApp(disableAnimations: true, accountKey: 'acct_2'),
      );
      await tester.pump();
      expect(disposeCounts, {0: 1, 1: 1, 2: 1});
      expect(initCounts, {0: 2, 1: 1, 2: 1});
      expect(find.text('标签 0 计数: 0'), findsOneWidget);

      // Full unmount disposes remaining mounted tab cleanly.
      await tester.pumpWidget(
        buildApp(disableAnimations: true, mounted: false),
      );
      await tester.pump();
      expect(disposeCounts, {0: 2, 1: 1, 2: 1});
    },
  );
}
