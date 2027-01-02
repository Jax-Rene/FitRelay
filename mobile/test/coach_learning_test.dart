import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/coach_chat.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/coach_learning.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/coach_notebook.dart';

void main() {
  final now = DateTime(2027, 1, 2, 22);
  late FitRelayStore store;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = FitRelayStore();
  });

  WorkoutRecord workout(
    int days, {
    int hour = 19,
    int minutes = 40,
    bool early = false,
    String? id,
    Map<String, int>? counts,
  }) => WorkoutRecord(
    id: id ?? 'record_$days',
    completedAt: DateTime(now.year, now.month, now.day - days, hour),
    durationSeconds: minutes * 60,
    completedSets: 6,
    endedEarly: early,
    planTitle: 'personal title',
    selfNote: 'personal note',
    completedSetsByExercise:
        counts ??
        const {
          'lat_pulldown': 4,
          'ex_cable_lat_pulldown_full_range_of_motion': 2,
        },
  );

  Future<KimoChatTurnResult> speak(String text) async {
    final before = await store.confirmedMemories();
    final turn = buildLocalKimoChatReply(
      message: text,
      clientMessageId: 'user_${(await store.loadChatMessages()).length}',
      existingMemories: before,
      insights: (await store.loadCoachInsights(now: now)).training,
    );
    await store.acceptCoachTurn(
      turn,
      epoch: AccountPreferences.currentEpoch,
      atSend: before,
    );
    return turn;
  }

  test(
    'corrections revise the original memory, keep unrelated facts and can be recalled',
    () async {
      final first = await speak('我平时每周练三次，我更喜欢器械推胸');
      expect(first.newMemories.map((m) => m.content), ['每周练三次', '更喜欢器械推胸']);
      final updated = await speak('以后改成每周练四次');
      final change = updated.newMemories.single;
      expect(change.id, first.newMemories.first.id);
      expect(change.createdAtMs, first.newMemories.first.createdAtMs);
      expect(change.updatedAtMs, greaterThan(change.createdAtMs));
      expect(updated.memories, hasLength(2));
      expect((await speak('我每周练四次。')).newMemories, isEmpty);
      final answer = (await speak('你记得我的哪些事？')).assistantMessage.content;
      expect(answer, contains('四次'));
      expect(answer, isNot(contains('三次')));
      expect(answer, contains('器械推胸'));
      expect(await store.confirmedMemories(), hasLength(2));
      await store.deleteMemory(change.id);
      expect((await store.loadCoachInsights(now: now)).items, isEmpty);
      await store.clearChatMessages();
      expect((await store.confirmedMemories()).single.content, '更喜欢器械推胸');
    },
  );
  test(
    'changed preferences use polarity, distinguish weekday/weekend and protect manual changes',
    () {
      final first = learnFromChat('我喜欢跑步，工作日每次训练30分钟，周末每次训练60分钟', [], 10);
      expect(first, hasLength(3));
      final changes = learnFromChat('我不喜欢跑步，周末每次训练50分钟', first, 13);
      expect(changes.map((m) => m.id), [first.first.id, first.last.id]);
      expect(changes.first.content, '不喜欢跑步');
      expect(
        learnFromChat('工作日每次练40分钟', [first[1].copyWith(source: 'user')], 14),
        isEmpty,
      );
      expect(
        learnFromChat('以后回复简短一点', [], 15).single.type,
        MemoryType.communication,
      );
      expect(learnFromChat('我通常在家训练', [], 15).single.type, MemoryType.context);
    },
  );
  test(
    'no long-term learning from a question, passing condition, third party or explicit refusal',
    () {
      for (final text in [
        '今天我只能练20分钟',
        '这次我不想练腿',
        '我的朋友每周练三次',
        '每周练三次好吗？',
        '假如我每周练四次',
        '别记住我喜欢跑步',
        '今天我右肩有点疼',
        '记住我的访问密钥',
        '不要保存，我喜欢深蹲',
      ]) {
        expect(learnFromChat(text, [], 1), isEmpty, reason: text);
      }
      expect(learnFromChat('右肩热身需要久一点，我不喜欢杠铃硬拉', [], 1).map((m) => m.type), [
        MemoryType.constraint,
        MemoryType.preference,
      ]);
    },
  );
  test(
    'conversation summary only reviews user statements without earlier receipts',
    () async {
      await store.saveChatMessages([
        for (final (index, text) in [
          '我每周练两次',
          '我每周练四次',
          '我每次训练30分钟',
          '我平时是在家训练',
        ].indexed)
          CoachChatMessage(
            id: 'm$index',
            role: index == 3 ? 'assistant' : 'user',
            content: text,
            createdAtMs: index,
          ),
      ]);
      final notes = (await store.loadCoachInsights(now: now)).items;
      expect(notes.map((i) => i.content), ['每次训练30分钟', '每周练四次']);
      expect(notes.every((i) => i.fromChat), isTrue);
      expect(await store.confirmedMemories(), isEmpty);
      await store.hideCoachInsight(notes.first.id);
      expect(
        (await store.loadCoachInsights(now: now)).items.single.content,
        '每周练四次',
      );
      await store.clearChatMessages();
      expect((await store.loadCoachInsights(now: now)).items, isEmpty);
    },
  );
  test(
    'training summaries need three distinct dates and exclude unfinished, future and old sessions',
    () {
      final few = [
        workout(0),
        workout(0, id: 'b'),
        workout(1),
        workout(2, early: true),
        workout(42),
        workout(-1),
        workout(3, minutes: 0),
      ];
      expect(trainingInsights(few, now: now), isEmpty);
      final data = trainingInsights([
        ...few,
        workout(2, minutes: 60),
        workout(1),
      ], now: now);
      expect(data, hasLength(3));
      expect(data.first.content, '最近 4 次完整训练，平均每次 45 分钟。');
      expect(data[1].content, '最近 4 次训练都在晚上结束。');
      expect(data.last.content, '最近 4 次训练都练了高位下拉。');
      expect(data.any((i) => i.content.contains('personal')), isFalse);
    },
  );
  test(
    'one vote for repeated sets and aliases, no claims without enough evidence',
    () {
      final data = trainingInsights([
        workout(1),
        workout(2, hour: 9),
        workout(3, hour: 12, counts: const {'custom_private': 16}),
        workout(4, hour: 16, counts: const {'leg_press': 4, 'lat_pulldown': 0}),
      ], now: now);
      expect(data.map((i) => i.id), ['duration']);
      final many = trainingInsights([
        for (int i = 12; i > 0; i--) workout(i, minutes: i <= 8 ? 30 : 90),
      ], now: now);
      expect(many.first.content, contains('8 次完整训练，平均每次 30 分钟'));
    },
  );

  test(
    'observations follow training edits, can be hidden and never become planner constraints',
    () async {
      for (int i = 1; i <= 4; i++) {
        await store.saveWorkoutAndDeriveStats(workout(i));
      }
      final insights = await store.loadCoachInsights(now: now);
      expect(insights.training, hasLength(3));
      expect(
        (await speak('你记得我什么？')).assistantMessage.content,
        contains('高位下拉'),
      );
      expect(await store.confirmedMemories(), isEmpty);
      await store.hideCoachInsight('duration');
      expect((await store.loadCoachInsights(now: now)).training, hasLength(2));
      await store.hideCoachInsight(null);
      expect((await store.loadCoachInsights(now: now)).training, hasLength(3));
      await store.deleteRecord('record_1');
      expect(
        (await store.loadCoachInsights(now: now)).training.first,
        contains('最近 3 次'),
      );
      await store.deleteRecord('record_2');
      expect((await store.loadCoachInsights(now: now)).items, isEmpty);
      await store.hideCoachInsight('period');
      await store.clearAllData();
      expect((await store.loadCoachInsights(now: now)).hasHidden, isFalse);
    },
  );

  test(
    'in-flight replies respect account boundaries, edits and removals',
    () async {
      final turn = await speak('我通常每周练三次');
      final before = turn.newMemories;
      final epoch = AccountPreferences.currentEpoch;
      final lateTurn = buildLocalKimoChatReply(
        message: '改成每周练四次',
        clientMessageId: 'late',
        existingMemories: before,
      );
      await store.saveMemory(
        before.single.copyWith(content: '每周练两次', source: 'user'),
      );
      await store.acceptCoachTurn(lateTurn, epoch: epoch, atSend: before);
      expect((await store.confirmedMemories()).single.content, '每周练两次');
      await store.deleteMemory(before.single.id);
      await store.acceptCoachTurn(lateTurn, epoch: epoch, atSend: before);
      expect(await store.confirmedMemories(), isEmpty);
      final stale = buildLocalKimoChatReply(
        message: '平时喜欢腿举',
        clientMessageId: 'other',
      );
      await store.acceptCoachTurn(stale, epoch: epoch - 1, atSend: const []);
      expect(await store.confirmedMemories(), isEmpty);
      expect(
        (await store.loadChatMessages()).any((m) => m.id == 'other'),
        isFalse,
      );
    },
  );

  test(
    'overall weekly routine and individual activities have distinct identities',
    () async {
      final first = await speak('我每周锻炼三次，我每周跑步两次，周末晚上练腿');
      expect(first.newMemories, hasLength(3));
      final revised = await speak('改成每周四次，周末早上练背');
      expect(revised.newMemories.first.id, first.newMemories.first.id);
      expect(revised.newMemories.first.content, '每周四次');
      expect(revised.memories, hasLength(4));
      expect(
        revised.memories.map((m) => m.content),
        containsAll(['每周跑步两次', '周末晚上练腿', '周末早上练背']),
      );
      expect(learnFromChat('我每周开会两次', [], 10), isEmpty);
      expect(learnFromChat('我今天累了，不想练腿', [], 10), isEmpty);
      expect(learnFromChat('今天，我不喜欢深蹲', [], 10), isEmpty);
      expect(
        learnFromChat('今天练了20分钟，平时每次练40分钟', [], 10).single.content,
        '平时每次练40分钟',
      );
    },
  );

  test(
    'an online correction supersedes the acknowledged offline revision only',
    () async {
      final offline = await speak('我每周练三次，我喜欢深蹲');
      final before = offline.newMemories;
      final correction = buildLocalKimoChatReply(
        message: '改成每周四次',
        clientMessageId: 'online',
        existingMemories: before,
      );
      final edited = before[1].copyWith(
        content: '不喜欢深蹲',
        source: 'user',
        updatedAtMs: before[1].updatedAtMs + 1,
      );
      await store.saveMemory(edited);
      await store.acceptCoachTurn(
        KimoChatTurnResult(
          userMessage: correction.userMessage,
          assistantMessage: correction.assistantMessage,
          newMemories: correction.newMemories,
          memories: correction.memories,
          source: 'ai',
        ),
        epoch: AccountPreferences.currentEpoch,
        atSend: before,
      );
      final prefs = await AccountPreferences.resolve();
      expect(prefs.getStringList('dirty_coach_memories_v1'), [edited.id]);
      expect(
        (await store.loadMemories()).map((m) => m.content),
        unorderedEquals(['每周四次', '不喜欢深蹲']),
      );
      await store.mergeMemoriesFromServer(before);
      expect(
        (await store.loadMemories()).map((m) => m.content),
        unorderedEquals(['每周四次', '不喜欢深蹲']),
      );
    },
  );

  testWidgets(
    'shared notebook shows data sources and remains editable with large fonts',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 660);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final chat = learnFromChat('我每周练三次', [], 1);
      final notes = trainingInsights([
        workout(0),
        workout(1),
        workout(2),
      ], now: now);
      String? hidden;
      String? edited;
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.8)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: CoachNotebook(
                    memories: chat,
                    insights: CoachInsights(items: notes),
                    onHide: (id) => hidden = id,
                    onDelete: (_) {},
                    onEdit: (m) => edited = m.id,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('聊天总结'), findsOneWidget);
      expect(find.text('训练洞察'), findsOneWidget);
      await t.tap(find.byTooltip('编辑记忆'));
      expect(edited, chat.single.id);
      final hide = find.byKey(const ValueKey('hide_insight_movement'));
      await t.ensureVisible(hide);
      await t.pumpAndSettle();
      await t.tap(hide);
      expect(hidden, 'movement');
      expect(t.takeException(), isNull);
    },
  );
}
