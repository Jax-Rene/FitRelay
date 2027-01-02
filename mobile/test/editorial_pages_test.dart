import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/account/account_screen.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/history/history_overview.dart';
import 'package:suilian_ai/features/history/history_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/exercise_cover.dart';
import 'package:suilian_ai/widgets/instrument_widgets.dart';
import 'package:suilian_ai/widgets/muscle_body_map.dart';

import 'helpers/account_navigation.dart';

class _Updates extends UpdateService {
  bool? manual;
  @override
  Future<AppVersionInfo> currentVersion() async =>
      const AppVersionInfo(versionName: '1.2.3', versionCode: 2003);

  @override
  Future<UpdateCheckResult?> checkForUpdate({
    bool ignoreSkipped = false,
  }) async {
    manual = ignoreSkipped;
    return null;
  }
}

WorkoutRecord _workout(String title, DateTime date) => WorkoutRecord(
  id: title,
  planTitle: title,
  completedAt: date,
  durationSeconds: 2340,
  completedSets: 4,
  completedSetsByExercise: const {'lat_pulldown': 4},
);

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'Profile keeps the three training shortcuts and manual updates one tap away',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final updates = _Updates();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: AccountScreen(onLogout: () async {}, updateService: updates),
        ),
      );
      await tester.pumpAndSettle();
      final icon = tester.widget<Image>(
        find.descendant(
          of: find.byKey(const ValueKey('account_app_icon')),
          matching: find.byType(Image),
        ),
      );
      expect(
        (icon.image as AssetImage).assetName,
        'assets/branding/fitrelay.png',
      );
      for (final title in ['我的课程包', '常做动作', '不喜欢的动作', '检查更新', '账号与连接']) {
        expect(find.text(title).hitTestable(), findsOneWidget);
      }
      expect(
        tester
            .state<ScrollableState>(find.byType(Scrollable))
            .position
            .maxScrollExtent,
        0,
      );
      expect(find.text('v1.2.3 (Build 3)'), findsOneWidget);
      expect(updates.manual, isNull);
      await _tap(tester, find.text('检查更新'));
      expect(updates.manual, isTrue);
      for (final entry in {'常做动作': 'frequent', '不喜欢的动作': 'disliked'}.entries) {
        await _tap(tester, find.text(entry.key));
        expect(
          tester
              .widget<ExerciseLibraryScreen>(find.byType(ExerciseLibraryScreen))
              .initialPreferenceFilter,
          entry.value,
        );
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
    },
  );

  test(
    'Preferences follow either ID without changing saved workout IDs',
    () async {
      final store = FitRelayStore();
      const legacy = 'leg_press';
      const catalog = 'ex_sled_45_leg_press';
      final today = DateTime.now();
      WorkoutRecord session(String id) => WorkoutRecord(
        id: id,
        completedAt: today,
        durationSeconds: 120,
        completedSets: 2,
        completedSetsByExercise: const {legacy: 1, catalog: 1},
      );
      await store.saveWorkoutAndDeriveStats(session('first'));
      var prefs = await store.loadExercisePreferences();
      expect(prefs.frequentCount, 1);
      expect(prefs.usageCount(legacy), 1);
      expect(prefs.usageCount(catalog), 1);
      prefs = await store.toggleFrequentExercise(legacy);
      expect(prefs.isFrequent(catalog), isFalse);
      prefs = await store.recordExerciseChoice(catalog);
      expect(prefs.usageCount(legacy), 2);
      expect(prefs.frequentCount, 1);
      await store.toggleFrequentExercise(catalog);
      await store.saveWorkoutAndDeriveStats(session('next'));
      prefs = await store.loadExercisePreferences();
      expect(prefs.isFrequent(legacy), isTrue);
      expect(prefs.usageCount(catalog), 3);
      expect((await store.loadRecords()).first.completedSetsByExercise, {
        legacy: 1,
        catalog: 1,
      });
      await store.toggleDislikedExercise(catalog);
      prefs = await store.toggleFrequentExercise(legacy);
      expect(prefs.isDisliked(catalog), isFalse);
      expect(prefs.isFrequent(catalog), isTrue);
      prefs = await store.toggleDislikedExercise(catalog);
      expect(prefs.pinnedFrequentSlugs, isEmpty);
      expect(prefs.isDisliked(legacy), isTrue);
      prefs = await store.toggleDislikedExercise(legacy);
      expect(prefs.dislikedCount, 0);

      // Unknown and custom plan entries stay in history but have no library row.
      await store.recordExerciseChoice('custom_movement');
      await store.toggleDislikedExercise('removed_id');
      await store.toggleFrequentExercise('elliptical');
      prefs = await store.loadExercisePreferences();
      expect(prefs.isFrequent('ex_walk_elliptical_cross_trainer'), isTrue);
      expect(prefs.isFrequent('custom_movement'), isTrue);
      expect(prefs.isDisliked('removed_id'), isTrue);
      expect(prefs.frequentCount, 2);
      expect(prefs.dislikedCount, 0);
    },
  );

  testWidgets(
    'Profile counts match the library for all nine starter moves and update on return',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FitRelayStore();
      final moves = {
        for (final pack in buildStarterCoursePacks())
          for (final exercise in pack.exercises) exercise.slug: 1,
      };
      expect(moves, hasLength(9));
      await store.saveWorkoutAndDeriveStats(
        WorkoutRecord(
          id: 'starters',
          completedAt: DateTime.now(),
          durationSeconds: 1200,
          completedSets: moves.length,
          completedSetsByExercise: moves,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: AccountScreen(store: store, onLogout: () async {}),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('常做动作，9 个'), findsOneWidget);
      await _tap(tester, find.text('常做动作'));
      expect(find.text('常做 (9)'), findsOneWidget);
      expect(find.text('找到 9 个动作'), findsOneWidget);
      await store.setDislikedExercise('leg_press', true);
      await tester.pumpAndSettle();
      expect(find.text('找到 8 个动作'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('常做动作，8 个'), findsOneWidget);
      expect(find.bySemanticsLabel('不喜欢的动作，1 个'), findsOneWidget);
      await _tap(tester, find.text('不喜欢的动作'));
      expect(find.text('找到 1 个动作'), findsOneWidget);
      final entry = catalogEntryForSlug('ex_sled_45_leg_press')!;
      await _tap(tester, find.text('45° 倒蹬腿举'));
      expect(
        tester
            .widget<ExerciseDetailScreen>(find.byType(ExerciseDetailScreen))
            .entry,
        same(entry),
      );
      await _tap(tester, find.text('已屏蔽 · 不再规划'));
      expect(find.text('常做 · 1 次'), findsOneWidget);
      expect((await store.loadExercisePreferences()).dislikedSlugs, isEmpty);
    },
  );

  testWidgets(
    'A historical capability opens the matching catalog demo with the saved weight',
    (tester) async {
      final store = FitRelayStore();
      final today = DateTime.now();
      for (final (slug, load, date) in [
        (
          'ex_cable_lat_pulldown_full_range_of_motion',
          30.0,
          today.subtract(const Duration(days: 1)),
        ),
        ('lat_pulldown', 42.5, today),
      ]) {
        await store.saveWorkoutAndDeriveStats(
          WorkoutRecord(
            id: slug,
            completedAt: date,
            durationSeconds: 240,
            completedSets: 1,
            completedSetsByExercise: {slug: 1},
            setLogs: [
              CompletedSetLog(
                exerciseSlug: slug,
                exerciseName: '高位下拉',
                setIndex: 1,
                loadKg: load,
                reps: 8,
                completedAtMs: date.millisecondsSinceEpoch,
              ),
            ],
          ),
        );
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: HistoryScreen(store: store),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, find.text('动作能力'));
      expect(find.textContaining('30 kg ×'), findsNothing);
      await _tap(tester, find.textContaining('42.5 kg × 8 次'));
      final detail = tester.widget<ExerciseDetailScreen>(
        find.byType(ExerciseDetailScreen),
      );
      expect(detail.entry.sourceId, '2330');
      expect(find.text('常做 · 2 次'), findsOneWidget);
      expect(find.textContaining('42.5 kg ·'), findsOneWidget);
      await _tap(tester, find.text('返回记录'));
      expect(find.textContaining('42.5 kg × 8 次'), findsOneWidget);
      expect((await store.loadCapabilities()).length, 2);
    },
  );

  testWidgets(
    'Profile groups are exclusive and clearing data still requires confirmation',
    (tester) async {
      final store = FitRelayStore();
      const memory = '休息日只练拉伸';
      await store.saveMemory(
        CoachMemory.fromJson({'id': 'mem', 'content': memory}),
      );
      var loggedOut = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: AccountScreen(
            store: store,
            onLogout: () async {
              loggedOut = true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('1 条'), findsOneWidget);
      expect(find.text(memory), findsNothing);
      expect(find.text('清空全部训练数据'), findsNothing);
      expect(find.text('退出并更换访问密钥'), findsNothing);
      await _tap(tester, find.text('教练记忆'));
      expect(find.text(memory), findsOneWidget);
      expect(find.byTooltip('编辑记忆'), findsOneWidget);
      expect(find.text('添加记忆'), findsOneWidget);
      await openHealthAndWeather(tester);
      expect(find.text(memory), findsNothing);
      await _tap(tester, find.text('数据与隐私'));
      expect(find.text('Android Health Connect'), findsNothing);
      expect(find.text('导出训练数据'), findsOneWidget);
      expect(find.text('隐私说明'), findsOneWidget);
      await _tap(tester, find.text('清空全部训练数据'));
      expect(find.text('确认清空'), findsOneWidget);
      await _tap(tester, find.text('取消'));
      expect((await store.loadMemories()).single.content, memory);
      await _tap(tester, find.text('账号与连接'));
      expect(find.text('清空全部训练数据'), findsNothing);
      expect(find.text('当前访问密钥'), findsOneWidget);
      expect(find.text('服务端地址'), findsOneWidget);
      expect(loggedOut, isFalse);
      await _tap(tester, find.text('退出并更换访问密钥'));
      expect(loggedOut, isTrue);
    },
  );

  testWidgets(
    'Weekly overview groups workouts by day and counts only the last 12 calendar weeks',
    (tester) async {
      final now = DateTime.now();
      DateTime day(int past, int hour) =>
          DateTime(now.year, now.month, now.day - past, hour);
      final records = [
        _workout('晚间力量', day(0, 19)),
        _workout('早间拉伸', day(0, 8)),
        _workout('上周训练', day(now.weekday, 17)),
        _workout('最早的周一', day(77 + now.weekday - 1, 8)),
        _workout('窗口以外', day(77 + now.weekday, 8)),
      ];
      WorkoutRecord? opened;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: Scaffold(
            body: SingleChildScrollView(
              child: HistoryOverview(
                records: records,
                onOpen: (record) => opened = record,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('连续训练 2 周，本周训练 1 天'), findsOneWidget);
      expect(find.text('4 次训练'), findsOneWidget);
      expect(find.text('5 次'), findsOneWidget);

      await _tap(tester, find.bySemanticsLabel(RegExp(r'今天，2 次训练')));
      expect(find.text('晚间力量'), findsOneWidget);
      await _tap(tester, find.text('早间拉伸'));
      expect(opened, same(records[1]));

      await _tap(tester, find.text('近 12 周'));
      expect(find.text('晚间力量'), findsOneWidget);
      expect(find.text('早间拉伸'), findsOneWidget);
      expect(find.text('上周训练'), findsNothing);
      expect(find.text('窗口以外'), findsNothing);
      await _tap(tester, find.byTooltip('上一周'));
      expect(find.text('晚间力量'), findsNothing);
      await _tap(tester, find.text('上周训练'));
      expect(opened, same(records[2]));
      await _tap(tester, find.text('近 12 周'));
      expect(find.byTooltip('上一周'), findsNothing);
      await _tap(tester, find.text('背'));
      expect(find.textContaining('背部  /  '), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('History columns follow the pane when a tablet is resized', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final record = _workout('上背训练', DateTime(2026, 10, 5, 16, 15));
    Widget pane(double width) => MaterialApp(
      theme: AppTheme.light,
      home: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: width,
          child: HistoryScreen(records: [record]),
        ),
      ),
    );
    for (final wide in [true, false, true]) {
      await tester.pumpWidget(pane(wide ? 830 : 390));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byType(ExercisePhoto), wide ? findsOneWidget : findsNothing);
      expect(find.text('39 分钟'), wide ? findsOneWidget : findsNothing);
      expect(find.text('4 组'), wide ? findsOneWidget : findsNothing);
      expect(
        find.text('39 分钟 · 4 组 · 背部'),
        wide ? findsNothing : findsOneWidget,
      );
      expect(find.byTooltip('删除记录').hitTestable(), findsOneWidget);
    }
  });

  testWidgets(
    'Record review uses the saved date and one selectable front/back map',
    (tester) async {
      final record = WorkoutRecord(
        id: 'previous',
        planTitle: '胸背训练',
        completedAt: DateTime(2026, 5, 12),
        durationSeconds: 2100,
        completedSets: 6,
        completedSetsByExercise: const {
          'lat_pulldown': 4,
          'machine_chest_press': 2,
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: SummaryScreen.fromRecord(record),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('2026 年 5 月 12 日'), findsOneWidget);
      expect(find.text('今天完成了'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('胸部  2 组'),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.byType(InstrumentModule), findsNothing);
      expect(find.byType(MuscleBodyFigure), findsNWidgets(2));
      expect(find.text('肌群覆盖'), findsOneWidget);
      expect(find.textContaining('背部 · 主刺激'), findsOneWidget);
      await _tap(tester, find.text('胸部  2 组'));
      expect(find.textContaining('胸部 · 协同刺激'), findsOneWidget);
      expect(
        tester
            .widget<MuscleBodyFigure>(find.byType(MuscleBodyFigure).first)
            .primaryRegions,
        MuscleRegions.regionsForSummaryMuscle('胸部'),
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final reduced in [true, false]) {
    testWidgets(
      'Large type keeps settings and record controls usable (reduced motion $reduced)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 625));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        Widget host(Widget page) => MaterialApp(
          theme: reduced ? AppTheme.light : AppTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations: reduced,
              textScaler: TextScaler.linear(1.8),
              boldText: true,
            ),
            child: child!,
          ),
          home: page,
        );
        await tester.pumpWidget(host(AccountScreen(onLogout: () async {})));
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.text('常做动作')).dy,
          greaterThan(tester.getBottomLeft(find.text('我的课程包')).dy),
        );
        await openHealthAndWeather(tester);
        expect(find.text('健康与天气').hitTestable(), findsOneWidget);
        expect(
          find.text('Android Health Connect').hitTestable(),
          findsOneWidget,
        );
        await _tap(tester, find.text('健康与天气'));
        await _tap(tester, find.text('数据与隐私'));
        expect(find.text('数据与隐私').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);

        const title = '肩颈放松和基础力量训练 · 哑铃和绳索组合训练';
        final record = _workout(title, DateTime.now());
        await tester.pumpWidget(host(HistoryScreen(records: [record])));
        await tester.pumpAndSettle();
        await _tap(tester, find.text('近 12 周'));
        expect(find.byTooltip('上一周'), findsOneWidget);
        await _tap(tester, find.text('近 12 周'));
        await _tap(tester, find.text('时间线'));
        expect(find.text(title), findsOneWidget);
        await _tap(tester, find.text(title));
        expect(find.byType(SummaryScreen), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
