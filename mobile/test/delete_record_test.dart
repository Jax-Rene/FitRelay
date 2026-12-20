import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/history/history_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  WorkoutRecord buildRecord({
    required String id,
    required DateTime completedAt,
    required String title,
    required double loadKg,
    int reps = 10,
  }) => WorkoutRecord(
    id: id,
    completedAt: completedAt,
    durationSeconds: 1800,
    completedSets: 3,
    completedSetsByExercise: const {'machine_chest_press': 3},
    planTitle: title,
    setLogs: [
      CompletedSetLog(
        exerciseSlug: 'machine_chest_press',
        exerciseName: '器械推胸',
        setIndex: 1,
        loadKg: loadKg,
        reps: reps,
        effort: SetEffort.good,
        completedAtMs: completedAt.millisecondsSinceEpoch,
      ),
    ],
  );

  test(
    'deleteRecord removes record, clears legacy keys, and recomputes stats',
    () async {
      final store = FitRelayStore();
      final older = buildRecord(
        id: 'rec_1',
        completedAt: DateTime(2026, 7, 10, 10),
        title: '上肢训练 A',
        loadKg: 40,
      );
      final newer = buildRecord(
        id: 'rec_2',
        completedAt: DateTime(2026, 7, 12, 10),
        title: '上肢训练 B',
        loadKg: 50,
      );

      await store.saveWorkoutAndDeriveStats(older);
      await store.saveWorkoutAndDeriveStats(newer);

      // Delete newer record: capabilities should fall back to older (40 kg).
      await store.deleteRecord('rec_2');
      final afterFirst = await store.loadRecords();
      expect(afterFirst.map((r) => r.id).toList(), ['rec_1']);
      final capsAfterFirst = await store.loadCapabilities();
      expect(capsAfterFirst['machine_chest_press']?.lastLoadKg, 40);

      // Delete last remaining record: legacy keys must NOT resurrect it.
      await store.deleteRecord('rec_1');
      final afterAll = await store.loadRecords();
      expect(afterAll, isEmpty);
      expect(await store.loadCapabilities(), isEmpty);
      expect(await store.loadMuscleStates(), isEmpty);
    },
  );

  testWidgets('HistoryScreen deletes record after confirmation dialog', (
    tester,
  ) async {
    final store = FitRelayStore();
    final record = buildRecord(
      id: 'rec_hist_1',
      completedAt: DateTime(2026, 7, 12, 10),
      title: '胸背强化训练',
      loadKg: 45,
    );
    await store.saveWorkoutAndDeriveStats(record);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: HistoryScreen(records: [record], store: store),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('胸背强化训练'), findsOneWidget);
    await tester.tap(find.byTooltip('删除记录'));
    await tester.pumpAndSettle();
    expect(find.text('删除这条训练记录？'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(find.text('胸背强化训练'), findsNothing);
    expect(find.text('已删除训练记录'), findsOneWidget);
    expect(await store.loadRecords(), isEmpty);
  });

  testWidgets(
    'SummaryScreen.fromRecord deletes record and pops route on confirm',
    (tester) async {
      final store = FitRelayStore();
      final record = buildRecord(
        id: 'rec_sum_1',
        completedAt: DateTime(2026, 7, 12, 11),
        title: '腿部力量训练',
        loadKg: 60,
      );
      await store.saveWorkoutAndDeriveStats(record);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).push<bool>(
                    MaterialPageRoute(
                      builder: (_) =>
                          SummaryScreen.fromRecord(record, store: store),
                    ),
                  ),
                  child: const Text('打开复盘'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开复盘'));
      await tester.pumpAndSettle();
      expect(find.text('删除'), findsOneWidget);

      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.text('删除这条训练记录？'), findsOneWidget);

      await tester.tap(find.text('删除').last);
      await tester.pumpAndSettle();

      expect(find.text('打开复盘'), findsOneWidget);
      expect(await store.loadRecords(), isEmpty);
    },
  );
}
