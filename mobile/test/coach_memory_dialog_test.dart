import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suilian_ai/features/account/account_screen.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/brand_mark.dart';
import 'package:suilian_ai/widgets/editorial_widgets.dart';

void main() {
  Widget host(
    ThemeData theme,
    Widget child, {
    double scale = 1.8,
    double inset = 310,
  }) => MaterialApp(
    theme: theme,
    builder: (context, nav) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(scale),
        viewInsets: EdgeInsets.only(bottom: inset),
      ),
      child: nav!,
    ),
    home: Scaffold(body: child),
  );

  void setPhoneSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  void narrowPhone(WidgetTester tester) =>
      setPhoneSize(tester, const Size(320, 625));

  testWidgets('add dialog keeps type and input unclipped at 320dp 180%', (
    tester,
  ) async {
    narrowPhone(tester);

    CoachMemory? saved;
    await tester.pumpWidget(
      host(
        AppTheme.dark,
        Builder(
          builder: (ctx) => TextButton(
            onPressed: () async => saved = await showCoachMemoryDialog(ctx),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    final cancel = find.widgetWithText(TextButton, '取消');
    final save = find.widgetWithText(FilledButton, '保存');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);

    final cancelRect = tester.getRect(cancel);
    final saveRect = tester.getRect(save);
    expect(cancelRect.right, lessThanOrEqualTo(saveRect.left));
    expect((cancelRect.height - saveRect.height).abs(), lessThanOrEqualTo(0.5));
    expect(cancelRect.height, greaterThanOrEqualTo(48));
    expect(saveRect.bottom, lessThanOrEqualTo(315));

    // Constrained height switches to compact single-row type selector so both
    // the active type and the input fit without auto-scrolling or clipping.
    expect(find.byType(ChoiceChip), findsNothing);
    final selector = find.byKey(const ValueKey('coach_memory_type_selector'));
    expect(selector, findsOneWidget);

    final scrollFinder = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(SingleChildScrollView),
    );
    final scrollRect = tester.getRect(scrollFinder);
    final scrollable = Scrollable.of(tester.element(selector));
    expect(scrollable.position.pixels, 0);

    final selectorRect = tester.getRect(selector);
    final fieldRect = tester.getRect(find.byType(TextField));
    expect(selectorRect.height, greaterThanOrEqualTo(48));
    expect(selectorRect.top, greaterThanOrEqualTo(scrollRect.top));
    expect(selectorRect.bottom, lessThanOrEqualTo(scrollRect.bottom));
    expect(fieldRect.top, greaterThanOrEqualTo(selectorRect.bottom));
    expect(fieldRect.bottom, lessThanOrEqualTo(scrollRect.bottom));
    expect(fieldRect.top, lessThan(saveRect.top));

    final initialSemantics = tester.getSemantics(selector);
    expect(initialSemantics.label, contains('记忆类型'));
    expect(initialSemantics.value, MemoryType.preference.label);

    await tester.tap(selector);
    await tester.pumpAndSettle();
    final commItem = find.widgetWithText(
      PopupMenuItem<MemoryType>,
      MemoryType.communication.label,
    );
    expect(commItem, findsOneWidget);
    expect(tester.getRect(commItem).bottom, lessThanOrEqualTo(315));
    await tester.tap(commItem);
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: selector,
        matching: find.text(MemoryType.communication.label),
      ),
      findsOneWidget,
    );
    expect(tester.getSemantics(selector).value, MemoryType.communication.label);

    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(tester.widget<FilledButton>(save).onPressed, isNull);

    await tester.enterText(find.byType(TextField), '回答尽量简短');
    await tester.pump();
    expect(scrollable.position.pixels, 0);
    expect(tester.getRect(selector).top, greaterThanOrEqualTo(scrollRect.top));
    expect(
      tester.getRect(find.byType(TextField)).bottom,
      lessThanOrEqualTo(scrollRect.bottom),
    );
    expect(tester.widget<FilledButton>(save).onPressed, isNotNull);

    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(saved?.type, MemoryType.communication);
    expect(saved?.content, '回答尽量简短');
  });

  testWidgets(
    'compact menu keeps selected type after keyboard dismiss switches to wrap',
    (tester) async {
      narrowPhone(tester);
      CoachMemory? saved;
      Widget buildApp(double inset) => host(
        AppTheme.dark,
        Builder(
          builder: (ctx) => TextButton(
            onPressed: () async => saved = await showCoachMemoryDialog(ctx),
            child: const Text('打开'),
          ),
        ),
        inset: inset,
      );

      await tester.pumpWidget(buildApp(310));
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      final selector = find.byKey(const ValueKey('coach_memory_type_selector'));
      expect(selector, findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(
        tester.widget<PopupMenuButton<MemoryType>>(selector).requestFocus,
        isFalse,
      );

      await tester.enterText(find.byType(TextField), 'QAstyle');
      await tester.pump();

      await tester.tap(selector);
      await tester.pumpAndSettle();

      final commItem = find.widgetWithText(
        PopupMenuItem<MemoryType>,
        MemoryType.communication.label,
      );
      expect(commItem, findsOneWidget);

      // Simulate keyboard dismissal while the menu is open so the dialog
      // switches to the normal Wrap layout and unmounts PopupMenuButtonState.
      await tester.pumpWidget(buildApp(0));
      await tester.pumpAndSettle();

      expect(selector, findsNothing);
      expect(find.byType(ChoiceChip), findsNWidgets(MemoryType.values.length));
      expect(commItem, findsOneWidget);

      await tester.tap(commItem);
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<ChoiceChip>(
              find.widgetWithText(ChoiceChip, MemoryType.communication.label),
            )
            .selected,
        isTrue,
      );

      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await tester.pumpAndSettle();

      expect(saved?.type, MemoryType.communication);
      expect(saved?.content, 'QAstyle');
    },
  );

  testWidgets('add dialog scrolls naturally in a very short window', (
    tester,
  ) async {
    setPhoneSize(tester, const Size(320, 520));
    CoachMemory? saved;
    await tester.pumpWidget(
      host(
        AppTheme.dark,
        Builder(
          builder: (ctx) => TextButton(
            onPressed: () async => saved = await showCoachMemoryDialog(ctx),
            child: const Text('打开'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final selector = find.byKey(const ValueKey('coach_memory_type_selector'));
    expect(selector, findsOneWidget);

    final scrollable = Scrollable.of(tester.element(selector));
    expect(scrollable.position.maxScrollExtent, greaterThan(0));

    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField), '出差仅哑铃');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '保存'));
    await tester.pumpAndSettle();
    expect(saved?.content, '出差仅哑铃');
  });

  testWidgets(
    'edit dialog keeps 5-chip wrap at normal height and preserves id',
    (tester) async {
      const existing = CoachMemory(
        id: 'mem_42',
        type: MemoryType.constraint,
        content: '膝盖旧伤',
        source: 'user',
        confidence: 0.9,
        status: 'confirmed',
        createdAtMs: 1000,
        updatedAtMs: 1000,
      );
      CoachMemory? result = existing;
      await tester.pumpWidget(
        host(
          AppTheme.light,
          Builder(
            builder: (ctx) => TextButton(
              onPressed: () async =>
                  result = await showCoachMemoryDialog(ctx, existing: existing),
              child: const Text('编辑'),
            ),
          ),
          scale: 1.0,
          inset: 0,
        ),
      );

      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      expect(find.byType(ChoiceChip), findsNWidgets(MemoryType.values.length));
      expect(
        find.byKey(const ValueKey('coach_memory_type_selector')),
        findsNothing,
      );
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '保存'))
            .onPressed,
        isNull,
      );
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(result, isNull);

      await tester.tap(find.text('编辑'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ChoiceChip, MemoryType.habit.label));
      await tester.enterText(find.byType(TextField), '优先早起训练');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, '保存'));
      await tester.pumpAndSettle();
      expect(result?.id, 'mem_42');
      expect(result?.createdAtMs, 1000);
      expect(result?.type, MemoryType.habit);
      expect(result?.content, '优先早起训练');
    },
  );

  testWidgets(
    'AccountProfileHeader keeps title and edit on one line at 320dp 180%',
    (tester) async {
      narrowPhone(tester);
      var tapped = false;
      const subtitle = '男 · 175 cm · 70 kg · 练过一阵';
      await tester.pumpWidget(
        host(
          AppTheme.dark,
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: AccountProfileHeader(
              subtitle: subtitle,
              onEdit: () => tapped = true,
            ),
          ),
          inset: 0,
        ),
      );
      await tester.pump(const Duration(seconds: 1));

      expect(find.byType(BrandMark), findsOneWidget);
      expect(
        find.image(const AssetImage('assets/branding/fitrelay.png')),
        findsOneWidget,
      );
      final brandRect = tester.getRect(
        find.byKey(const ValueKey('account_app_icon')),
      );
      final titleRect = tester.getRect(find.text('我的训练档案'));
      final editFinder = find.widgetWithText(TextButton, '编辑');
      final editRect = tester.getRect(editFinder);
      final detail = find.textContaining('练过一阵');
      final subtitleRect = tester.getRect(detail);
      final lines = tester.widget<Text>(detail).data!;
      expect(lines, contains('\n'));
      expect(lines.replaceAll('\n', ' · '), subtitle);

      // Single-line 15px * 1.8 title is ~27-38dp tall; wrapping would exceed 50dp.
      expect(titleRect.height, lessThan(50));
      expect(brandRect.right, lessThanOrEqualTo(titleRect.left));
      expect(titleRect.right, lessThanOrEqualTo(editRect.left));
      expect(editRect.height, greaterThanOrEqualTo(48));
      expect(subtitleRect.top, greaterThanOrEqualTo(titleRect.bottom));
      expect((subtitleRect.left - brandRect.left).abs(), lessThanOrEqualTo(1));

      await tester.tap(editFinder);
      await tester.pump();
      expect(tapped, isTrue);
    },
  );

  testWidgets('AccountProfileHeader keeps regular layout at normal width', (
    tester,
  ) async {
    setPhoneSize(tester, const Size(390, 844));
    const subtitle = '男 · 175 cm · 70 kg';
    await tester.pumpWidget(
      host(
        AppTheme.dark,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: AccountProfileHeader(subtitle: subtitle, onEdit: () {}),
        ),
        scale: 1.0,
        inset: 0,
      ),
    );
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(BrandMark), findsOneWidget);
    expect(
      find.image(const AssetImage('assets/branding/fitrelay.png')),
      findsOneWidget,
    );
    final brandRect = tester.getRect(
      find.byKey(const ValueKey('account_app_icon')),
    );
    final titleRect = tester.getRect(find.text('我的训练档案'));
    final subtitleRect = tester.getRect(find.text(subtitle));

    expect(brandRect.size, const Size(42, 42));
    expect(titleRect.left, greaterThan(brandRect.right));
    expect((subtitleRect.left - titleRect.left).abs(), lessThanOrEqualTo(1));
  });

  testWidgets('EditorialSectionHeader avoids truncation at 320dp 180%', (
    tester,
  ) async {
    narrowPhone(tester);
    await tester.pumpWidget(
      host(
        AppTheme.dark,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            children: [
              EditorialSectionHeader(
                title: '教练记忆',
                trailing: TextButton(
                  onPressed: () {},
                  child: const Text('添加 +'),
                ),
              ),
              EditorialSectionHeader(
                title: '健康数据同步',
                meta: '共 5 项',
                trailing: TextButton(onPressed: () {}, child: const Text('管理')),
              ),
            ],
          ),
        ),
        inset: 0,
      ),
    );
    expect(tester.widget<Text>(find.text('教练记忆')).overflow, isNull);
    expect(
      tester.getRect(find.text('教练记忆')).right,
      lessThanOrEqualTo(tester.getRect(find.text('添加 +')).left),
    );
    expect(find.text('共 5 项'), findsOneWidget);
  });
}
