import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/models/set_timer.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/editorial_widgets.dart';

void main() {
  for (final seconds in [0, 42]) {
    testWidgets(
      'weighted personal record reports only positive durations ($seconds)',
      (t) async {
        const key = 'ex_weighted_front_plank';
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          'exercise_capabilities_v1',
          '{"ex_weighted_front_plank":{"exercise_slug":"ex_weighted_front_plank","last_load_kg":5,"last_reps":1,"last_performed_at_ms":500}}',
        );
        final history = FitRelayStore();
        final client = ApiClient(
          baseUrl: 'https://offline.fitrelay.test',
          store: history,
          client: MockClient((_) async => http.Response('{}', 503)),
        );
        await t.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: SummaryScreen(
              store: history,
              apiClient: client,
              completedSets: 1,
              durationSeconds: 87,
              completedSetsByExercise: const {key: 1},
              setLogs: [
                CompletedSetLog(
                  exerciseSlug: key,
                  exerciseName: '负重平板支撑',
                  setIndex: 1,
                  loadKg: 10,
                  reps: 1,
                  durationSeconds: seconds,
                  completedAtMs: 1700000000000,
                ),
              ],
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.textContaining('新纪录 · 负重平板支撑 10 kg'), findsOneWidget);
        if (seconds > 0) {
          expect(
            find.textContaining('新纪录 · 负重平板支撑 10 kg · 42 秒'),
            findsOneWidget,
          );
        }
        expect(find.textContaining('· 0 秒'), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }

  late FitRelayStore store;
  late ApiClient apiClient;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = FitRelayStore();
    apiClient = ApiClient(
      baseUrl: 'https://offline.fitrelay.test',
      store: store,
      client: MockClient((_) async => http.Response('{}', 503)),
    );
  });

  Future<void> pumpSummary(
    WidgetTester tester, {
    required int completedSets,
    required int durationSeconds,
    Map<String, int> completedSetsByExercise = const {},
    List<CompletedSetLog> setLogs = const [],
    int cardioMinutes = 0,
    Size size = const Size(390, 844),
    double scale = 1.0,
    bool reduced = true,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reduced,
            textScaler: TextScaler.linear(scale),
          ),
          child: child!,
        ),
        home: SummaryScreen(
          key: UniqueKey(),
          completedSets: completedSets,
          durationSeconds: durationSeconds,
          completedSetsByExercise: completedSetsByExercise,
          setLogs: setLogs,
          cardioMinutes: cardioMinutes,
          saveRecord: false,
          reviewOnly: true,
          store: store,
          apiClient: apiClient,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'pure stationary bike shows wall time and exact timed work without false missing-detail notice',
    (tester) async {
      await pumpSummary(
        tester,
        completedSets: 1,
        durationSeconds: 95,
        completedSetsByExercise: const {'ex_stationary_bike_run_v_3': 1},
        setLogs: const [
          CompletedSetLog(
            exerciseSlug: 'ex_stationary_bike_run_v_3',
            exerciseName: '固定单车有氧',
            setIndex: 1,
            loadKg: 0,
            reps: 1,
            durationSeconds: 5,
            completedAtMs: 1700000000000,
          ),
        ],
      );

      expect(tester.takeException(), isNull);
      final strip = find.byType(HairlineMetricStrip);
      expect(
        find.descendant(of: strip, matching: find.text('1:35')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('总用时')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('5秒')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('运动计时')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('肌群')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('summary_timed_work_note')),
        findsNothing,
      );
      await tester.scrollUntilVisible(
        find.text('固定单车有氧'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('缺少动作明细'), findsNothing);
      expect(find.text('总用时包含暂停和休息，运动计时只累计已记录的组。'), findsOneWidget);
      expect(find.text('固定单车有氧'), findsOneWidget);
      expect(find.text(formatSetDuration(5)), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow pure stationary bike at double font scale stays legible without overflow',
    (tester) async {
      await pumpSummary(
        tester,
        completedSets: 1,
        durationSeconds: 95,
        completedSetsByExercise: const {'ex_stationary_bike_run_v_3': 1},
        setLogs: const [
          CompletedSetLog(
            exerciseSlug: 'ex_stationary_bike_run_v_3',
            exerciseName: '固定单车有氧',
            setIndex: 1,
            loadKg: 0,
            reps: 1,
            durationSeconds: 5,
            completedAtMs: 1700000000000,
          ),
        ],
        size: const Size(320, 568),
        scale: 2.0,
      );

      expect(tester.takeException(), isNull);
      final strip = find.byType(HairlineMetricStrip);
      expect(
        find.descendant(of: strip, matching: find.text('1:35')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('总用时')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('5秒')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('运动计时')),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('总用时包含暂停和休息，运动计时只累计已记录的组。'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('缺少动作明细'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mixed workout keeps muscle metric and adds exact accumulated timed work note without double counting',
    (tester) async {
      await pumpSummary(
        tester,
        completedSets: 3,
        durationSeconds: 615,
        completedSetsByExercise: const {
          'leg_press': 1,
          'ex_stationary_bike_run_v_3': 2,
        },
        cardioMinutes: 2,
        setLogs: const [
          CompletedSetLog(
            exerciseSlug: 'leg_press',
            exerciseName: '腿举',
            setIndex: 1,
            loadKg: 60,
            reps: 12,
            completedAtMs: 1700000000000,
          ),
          CompletedSetLog(
            exerciseSlug: 'ex_stationary_bike_run_v_3',
            exerciseName: '固定单车有氧',
            setIndex: 1,
            loadKg: 0,
            reps: 1,
            durationSeconds: 5,
            completedAtMs: 1700000010000,
          ),
          CompletedSetLog(
            exerciseSlug: 'ex_stationary_bike_run_v_3',
            exerciseName: '固定单车有氧',
            setIndex: 2,
            loadKg: 0,
            reps: 2,
            durationSeconds: 85,
            completedAtMs: 1700000100000,
          ),
        ],
        size: const Size(320, 568),
        scale: 1.5,
      );

      expect(tester.takeException(), isNull);
      final strip = find.byType(HairlineMetricStrip);
      expect(
        find.descendant(of: strip, matching: find.text('10:15')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('总用时')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('1')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('肌群')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('运动计时')),
        findsNothing,
      );
      final note = find.byKey(const ValueKey('summary_timed_work_note'));
      expect(note, findsOneWidget);
      expect(
        find.descendant(
          of: note,
          matching: find.text('其中计时训练累计 ${formatSetDuration(90)}'),
        ),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('肌群覆盖'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('缺少动作明细'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('timed strength work shows both load and exact seconds', (
    tester,
  ) async {
    await pumpSummary(
      tester,
      completedSets: 1,
      durationSeconds: 95,
      completedSetsByExercise: const {'ex_weighted_front_plank': 1},
      setLogs: const [
        CompletedSetLog(
          exerciseSlug: 'ex_weighted_front_plank',
          exerciseName: '负重平板支撑',
          setIndex: 1,
          loadKg: 12.5,
          reps: 1,
          durationSeconds: 43,
          completedAtMs: 1700000000000,
        ),
      ],
    );
    final details = find.text('12.5 kg · ${formatSetDuration(43)}');
    await tester.scrollUntilVisible(
      details,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(details, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'unknown all-body sets avoid false missing-detail copy while empty logs keep missing-detail notice without inventing timed work',
    (tester) async {
      await pumpSummary(
        tester,
        completedSets: 1,
        durationSeconds: 120,
        completedSetsByExercise: const {'custom_fullbody_flow': 1},
        setLogs: const [
          CompletedSetLog(
            exerciseSlug: 'custom_fullbody_flow',
            exerciseName: '全身综合循环',
            setIndex: 1,
            loadKg: 0,
            reps: 15,
            completedAtMs: 1700000000000,
          ),
        ],
      );

      expect(tester.takeException(), isNull);
      final strip = find.byType(HairlineMetricStrip);
      expect(
        find.descendant(of: strip, matching: find.text('2:00')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('肌群')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('运动计时')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('summary_timed_work_note')),
        findsNothing,
      );
      await tester.scrollUntilVisible(
        find.text('本次动作未区分具体肌群。'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('缺少动作明细'), findsNothing);
      expect(tester.takeException(), isNull);

      await pumpSummary(
        tester,
        completedSets: 3,
        durationSeconds: 45,
        cardioMinutes: 10,
      );

      expect(tester.takeException(), isNull);
      expect(
        find.descendant(of: strip, matching: find.text('45秒')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('总用时')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('肌群')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: strip, matching: find.text('运动计时')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('summary_timed_work_note')),
        findsNothing,
      );
      await tester.scrollUntilVisible(
        find.text('本次缺少动作明细，不生成肌群覆盖估算。'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
