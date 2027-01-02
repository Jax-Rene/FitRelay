import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/coach_companion.dart';

class _DummyEnv implements EnvironmentService {
  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async => EnvironmentSnapshot(
    locationLabel: '上海市',
    weatherLabel: '晴 24°',
    humidity: 52,
    updatedAt: DateTime(2026, 12, 22, 23),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('CoachCompanionAvatar renders all moods and settles cleanly', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Wrap(
            children: CoachMood.values
                .map((m) => CoachCompanionAvatar(mood: m, size: 48))
                .toList(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(CoachCompanionAvatar), findsNWidgets(CoachMood.values.length));
  });

  testWidgets('HomeScreen displays context-aware late-night and self-note companion greeting', (
    tester,
  ) async {
    final store = FitRelayStore();
    await store.saveWorkoutAndDeriveStats(
      WorkoutRecord(
        id: 'prev_1',
        completedAt: DateTime(2026, 12, 20, 19),
        durationSeconds: 1800,
        completedSets: 8,
        completedSetsByExercise: const {'machine_chest_press': 4},
        selfNote: '右肩有点紧，下次多热身',
      ),
    );

    // Late night takes priority
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: HomeScreen(
          date: DateTime(2026, 12, 22, 23),
          environmentService: _DummyEnv(),
          autoCheckUpdate: false,
          store: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('深夜陪练'), findsOneWidget);
    expect(find.textContaining('这么晚还准备动一动'), findsOneWidget);

    // Daytime recalls previous selfNote
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: HomeScreen(
          date: DateTime(2026, 12, 22, 18),
          environmentService: _DummyEnv(),
          autoCheckUpdate: false,
          store: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('上次纸条'), findsOneWidget);
    expect(find.textContaining('右肩有点紧'), findsOneWidget);
  });

  testWidgets('WorkoutScreen shows set reaction and phased rest companion prompts', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: WorkoutScreen(plan: fallbackPlan(60)),
      ),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('complete_set_button')));
    await tester.pump();

    expect(find.text('喝口水，抖抖手臂放松一下'), findsOneWidget);
    // Advance from 90s to 15s (75s elapsed)
    await tester.pump(const Duration(seconds: 75));
    expect(find.text('深吸一口气，准备回到器械前'), findsOneWidget);
    // Advance from 15s to 3s (12s elapsed)
    await tester.pump(const Duration(seconds: 12));
    expect(find.text('3、2、1，稳住呼吸准备上！'), findsOneWidget);
    // Finish countdown
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('第 2 组 · 开始'), findsOneWidget);
    expect(find.byKey(const ValueKey('workout_rest_fullscreen')), findsNothing);
    // Once set 2 is active, the button describes the current action.
    expect(find.text('开局很稳，抖抖手臂准备第二组。'), findsNothing);
    expect(find.text('完成本组 · 长按标记体感'), findsOneWidget);
  });

  testWidgets('SummaryScreen persists mood sticker and self-note with updated coach commentary', (
    tester,
  ) async {
    final store = FitRelayStore();
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final record = WorkoutRecord(
      id: 'sum_rec_1',
      completedAt: DateTime(2026, 12, 22, 19),
      durationSeconds: 1800,
      completedSets: 9,
      completedSetsByExercise: const {'machine_chest_press': 4},
    );
    await store.saveWorkoutAndDeriveStats(record);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: SummaryScreen.fromRecord(record, store: store),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Kimo 点评'), findsOneWidget);
    expect(find.text('本次状态贴纸'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, '爽到了'));
    await tester.pumpAndSettle();
    expect(find.textContaining('练得很通透'), findsOneWidget);

    await tester.tap(find.textContaining('给下次自己留张小纸条'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '右肩有点紧，下次多热身');
    await tester.tap(find.text('贴好纸条'));
    await tester.pumpAndSettle();

    final saved = (await store.loadRecords()).firstWhere((r) => r.id == 'sum_rec_1');
    expect(saved.moodTag, 'great');
    expect(saved.selfNote, '右肩有点紧，下次多热身');
    expect(saved.coachComment, contains('小纸条'));
  });

  testWidgets('Home and Summary fit 375x667 at 1.2x text scale with zero overflow', (
    tester,
  ) async {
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
        home: HomeScreen(
          date: DateTime(2026, 12, 22, 23),
          environmentService: _DummyEnv(),
          autoCheckUpdate: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(1.2),
          ),
          child: child!,
        ),
        home: const SummaryScreen(
          completedSets: 9,
          durationSeconds: 1800,
          completedSetsByExercise: {'machine_chest_press': 4},
          saveRecord: false,
          reviewOnly: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
