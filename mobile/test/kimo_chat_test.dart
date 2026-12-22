import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/coach_companion.dart';
import 'package:suilian_ai/widgets/kimo_floating_chat.dart';

ApiClient _offlineApiClient(FitRelayStore store) {
  final mock = MockClient((_) async => http.Response('offline', 503));
  return ApiClient(
    client: mock,
    baseUrl: 'http://127.0.0.1:9',
    store: store,
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('Cute cartoon Kimo renders all moods in light and dark themes', (
    tester,
  ) async {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Wrap(
              spacing: 8,
              children: CoachMood.values
                  .map((m) => CoachCompanionAvatar(mood: m, size: 56))
                  .toList(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byType(CoachCompanionAvatar),
        findsNWidgets(CoachMood.values.length),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('KimoFloatingOverlay hides when not visible, drags, opens and restores', (
    tester,
  ) async {
    final navKey = GlobalKey<NavigatorState>();
    final store = FitRelayStore();
    final api = _offlineApiClient(store);
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // Hidden when visible: false
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        theme: AppTheme.light,
        builder: (context, child) => KimoFloatingOverlay(
          visible: false,
          navigatorKey: navKey,
          store: store,
          apiClient: api,
          child: child!,
        ),
        home: const Scaffold(body: Center(child: Text('Login Gate'))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('kimo_floating_bubble')), findsNothing);

    // Visible when authenticated
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        theme: AppTheme.light,
        builder: (context, child) => KimoFloatingOverlay(
          visible: true,
          navigatorKey: navKey,
          store: store,
          apiClient: api,
          child: child!,
        ),
        home: const Scaffold(body: Center(child: Text('Home Body'))),
      ),
    );
    await tester.pumpAndSettle();

    final bubbleFinder = find.byKey(const ValueKey('kimo_floating_bubble'));
    expect(bubbleFinder, findsOneWidget);

    final startCenter = tester.getCenter(bubbleFinder);
    await tester.drag(bubbleFinder, const Offset(-300, -100));
    await tester.pumpAndSettle();
    final afterDragCenter = tester.getCenter(bubbleFinder);
    // Should snap to the left edge after dragging far left.
    expect(afterDragCenter.dx, lessThan(startCenter.dx));
    expect(afterDragCenter.dy, lessThan(startCenter.dy));

    // Tap opens Kimo chat sheet and hides floating bubble.
    await tester.tap(bubbleFinder);
    await tester.pumpAndSettle();
    expect(find.text('嗨，我是 Kimo！'), findsOneWidget);
    expect(bubbleFinder, findsNothing);

    // Closing chat restores the bubble.
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(bubbleFinder, findsOneWidget);
  });

  testWidgets('Kimo chat persists history, extracts/recalls memories, and retains memories on clear', (
    tester,
  ) async {
    final store = FitRelayStore();
    final api = _offlineApiClient(store);
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showKimoChatSheet(
                  context,
                  store: store,
                  apiClient: api,
                ),
                child: const Text('打开 Kimo'),
              ),
            ),
          ),
        ),
      ),
    );

    // Open chat
    await tester.tap(find.text('打开 Kimo'));
    await tester.pumpAndSettle();

    // Send a message containing a constraint and a dislike preference.
    await tester.enterText(
      find.byKey(const ValueKey('kimo_chat_input')),
      '右肩热身需要久一点，我不喜欢杠铃硬拉',
    );
    await tester.tap(find.byKey(const ValueKey('kimo_chat_send')));
    await tester.pumpAndSettle();

    // Verify extracted memory badges & pill count.
    expect(find.textContaining('✦ Kimo 记住了：'), findsWidgets);
    expect(find.text('记忆 2'), findsOneWidget);

    final memoriesAfterTurn1 = await store.loadMemories();
    expect(memoriesAfterTurn1.length, 2);

    // Ask Kimo what it remembers.
    await tester.enterText(
      find.byKey(const ValueKey('kimo_chat_input')),
      '你记得我的哪些事？',
    );
    await tester.tap(find.byKey(const ValueKey('kimo_chat_send')));
    await tester.pumpAndSettle();
    expect(find.textContaining('当然记得！'), findsOneWidget);

    // Close and reopen chat -> history persists!
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开 Kimo'));
    await tester.pumpAndSettle();
    expect(find.text('右肩热身需要久一点，我不喜欢杠铃硬拉'), findsOneWidget);
    expect(find.textContaining('当然记得！'), findsOneWidget);

    // Open memory sheet -> view, manually add, and delete a memory.
    await tester.tap(find.byKey(const ValueKey('kimo_memory_pill')));
    await tester.pumpAndSettle();
    expect(find.text('Kimo 的记忆'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('kimo_memory_input')),
      '每周三晚上练腿',
    );
    await tester.tap(find.byKey(const ValueKey('kimo_memory_add')));
    await tester.pumpAndSettle();
    expect(find.text('每周三晚上练腿'), findsOneWidget);

    // Close memory sheet, verify count updated to 3.
    await tester.tap(find.byTooltip('关闭记忆'));
    await tester.pumpAndSettle();
    expect(find.text('记忆 3'), findsOneWidget);

    // Clear chat keeps all 3 long-term memories.
    await tester.tap(find.byTooltip('清空对话'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空对话'));
    await tester.pumpAndSettle();

    expect(find.text('嗨，我是 Kimo！'), findsOneWidget);
    expect(await store.loadChatMessages(), isEmpty);
    final retained = await store.loadMemories();
    expect(retained.length, 3);
    expect(
      retained.any((m) => m.type == MemoryType.constraint && m.content.contains('右肩')),
      isTrue,
    );

    // Re-open memory sheet and verify deleting one memory works.
    await tester.tap(find.byKey(const ValueKey('kimo_memory_pill')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('忘记这条').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭记忆'));
    await tester.pumpAndSettle();
    expect(find.text('记忆 2'), findsOneWidget);
    expect((await store.loadMemories()).length, 2);
  });

  testWidgets('Kimo chat fits 375x667 at 1.2x text scale with zero overflow', (
    tester,
  ) async {
    final store = FitRelayStore();
    final api = _offlineApiClient(store);
    await tester.binding.setSurfaceSize(const Size(375, 667));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.2),
          ),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showKimoChatSheet(
                  context,
                  store: store,
                  apiClient: api,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
