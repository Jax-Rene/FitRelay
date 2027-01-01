import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/auth/login_screen.dart';
import 'package:suilian_ai/features/course_packs/course_packs_screen.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/history/history_screen.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/onboarding/onboarding_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

import 'helpers/text_layout.dart';

double _wcagContrastRatio(Color a, Color b) {
  final l1 = a.computeLuminance();
  final l2 = b.computeLuminance();
  final lighter = l1 > l2 ? l1 : l2;
  final darker = l1 > l2 ? l2 : l1;
  return (lighter + 0.05) / (darker + 0.05);
}

void _expectFilledButtonMeetsAaContrast(
  WidgetTester tester,
  Finder finder, {
  Set<WidgetState> states = const <WidgetState>{},
}) {
  final element = tester.element(finder);
  final button = tester.widget<FilledButton>(finder);
  final themeStyle = Theme.of(element).filledButtonTheme.style;
  final bg =
      button.style?.backgroundColor?.resolve(states) ??
      themeStyle?.backgroundColor?.resolve(states);
  final fg =
      button.style?.foregroundColor?.resolve(states) ??
      themeStyle?.foregroundColor?.resolve(states);
  expect(bg, isNotNull);
  expect(fg, isNotNull);
  expect(
    _wcagContrastRatio(bg!, fg!),
    greaterThanOrEqualTo(4.5),
    reason: 'Expected >= 4.5:1 contrast between $fg and $bg',
  );
}

void main() {
  testWidgets(
    'ActiveWorkoutCoordinator persists asked-once notification marker across restart',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      const channel = MethodChannel(
        'ai.suilian.suilian_ai/workout_notification',
      );
      var requestCalls = 0;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'requestPermission') {
          requestCalls++;
        }
        return null;
      });
      addTearDown(() {
        ActiveWorkoutCoordinator.instance.resetForTest();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
      });

      final coordinator = ActiveWorkoutCoordinator.instance;
      coordinator.resetForTest();

      // First automatic workout prompt asks once and persists marker.
      await coordinator.requestNotificationPermission();
      expect(requestCalls, 1);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(ActiveWorkoutCoordinator.notificationPermissionAskedKey),
        isTrue,
      );

      // Repeated call in the same session does not prompt again.
      await coordinator.requestNotificationPermission();
      expect(requestCalls, 1);

      // Simulate force-stop and reopening a resumed workout session.
      coordinator.resetForTest();
      await coordinator.requestNotificationPermission();
      expect(requestCalls, 1);

      // Concurrent calls on a fresh install only prompt once.
      requestCalls = 0;
      SharedPreferences.setMockInitialValues({});
      coordinator.resetForTest();
      await Future.wait([
        coordinator.requestNotificationPermission(),
        coordinator.requestNotificationPermission(),
      ]);
      expect(requestCalls, 1);
    },
  );

  test(
    'normalizeLoginErrorMessage rewrites raw API Key errors consistently',
    () {
      expect(normalizeLoginErrorMessage('API Key 无效'), '访问密钥无效');
      expect(normalizeLoginErrorMessage(Exception('API Key 已过期')), '访问密钥已过期');
      expect(normalizeLoginErrorMessage('无效的 api_key'), '无效的访问密钥');
      expect(normalizeLoginErrorMessage('Invalid API key'), '访问密钥无效');
      expect(normalizeLoginErrorMessage('网络连接超时，请重试'), '网络连接超时，请重试');
    },
  );

  testWidgets(
    'LoginScreen clears invalid key errors on edit and locks the submitted key until the result',
    (tester) async {
      final firstAttempt = Completer<void>();
      var attempt = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: LoginScreen(
            onLogin: (key) {
              attempt++;
              if (attempt == 1) {
                return Future<void>.error(Exception('API Key 无效'));
              }
              return firstAttempt.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const Key('api_key_input')), 'BAD-KEY');
      await tester.tap(find.byKey(const Key('login_submit')));
      await tester.pumpAndSettle();

      expect(find.text('访问密钥无效'), findsOneWidget);
      expect(find.textContaining('API Key'), findsNothing);

      // Typing immediately clears the error.
      await tester.enterText(find.byKey(const Key('api_key_input')), 'NEW-KEY');
      await tester.pump();
      expect(find.text('访问密钥无效'), findsNothing);

      await tester.tap(find.byKey(const Key('login_submit')));
      await tester.pump();
      final input = find.byKey(const Key('api_key_input'));
      expect(tester.widget<TextField>(input).readOnly, isTrue);
      firstAttempt.completeError(Exception('API Key 已失效'));
      await tester.pumpAndSettle();
      expect(find.text('访问密钥已失效'), findsOneWidget);
      expect(tester.widget<TextField>(input).readOnly, isFalse);
      await tester.enterText(input, 'EDITED-KEY');
      await tester.pump();
      expect(find.text('访问密钥已失效'), findsNothing);
    },
  );

  testWidgets(
    'LoginScreen and OnboardingScreen orange CTAs meet WCAG AA contrast in dark and light themes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final theme in [AppTheme.dark, AppTheme.light]) {
        // Login CTA contrast
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: LoginScreen(onLogin: (_) async {}),
          ),
        );
        await tester.pumpAndSettle();
        _expectFilledButtonMeetsAaContrast(
          tester,
          find.byKey(const Key('login_submit')),
        );

        // Onboarding Welcome, Step 1/7 (gender), and Optional Note CTA contrast
        SharedPreferences.setMockInitialValues({});
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: OnboardingScreen(
              onCompleted: () {},
              referenceDate: DateTime(2026, 12, 20),
            ),
          ),
        );
        await tester.pumpAndSettle();
        _expectFilledButtonMeetsAaContrast(
          tester,
          find.widgetWithText(FilledButton, '开始设置  →'),
        );

        await tester.tap(find.text('开始设置  →'));
        await tester.pumpAndSettle();
        expect(find.text('你的性别是？'), findsOneWidget);
        expect(find.text('怎么称呼你的\n身体数据？'), findsNothing);
        expect(find.text('1 / 7 · 性别'), findsOneWidget);
        expect(find.text('用于估算基础消耗和推荐强度，不影响你选择任何训练内容。'), findsOneWidget);
        _expectFilledButtonMeetsAaContrast(
          tester,
          find.widgetWithText(FilledButton, '继续  →'),
        );

        // Advance through steps 1..6 to Optional Note page (step 7/7)
        for (var step = 0; step < 6; step++) {
          await tester.tap(find.text('继续  →'));
          await tester.pumpAndSettle();
        }
        _expectFilledButtonMeetsAaContrast(
          tester,
          find.widgetWithText(FilledButton, '保存并进入  →'),
        );
      }
    },
  );

  testWidgets(
    'AppTheme, HomeScreen, PlanScreen, and WorkoutScreen orange surfaces meet WCAG AA contrast',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(411, 915));
      addTearDown(() {
        ActiveWorkoutCoordinator.instance.resetForTest();
        tester.binding.setSurfaceSize(null);
      });

      for (final theme in [AppTheme.dark, AppTheme.light]) {
        ActiveWorkoutCoordinator.instance.resetForTest();
        SharedPreferences.setMockInitialValues({});
        final themeBg = theme.filledButtonTheme.style?.backgroundColor?.resolve(
          const <WidgetState>{},
        );
        final themeFg = theme.filledButtonTheme.style?.foregroundColor?.resolve(
          const <WidgetState>{},
        );
        expect(themeBg, isNotNull);
        expect(themeFg, isNotNull);
        expect(
          _wcagContrastRatio(themeBg!, themeFg!),
          greaterThanOrEqualTo(4.5),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: HomeScreen(
              date: DateTime(2026, 12, 26, 10),
              store: FitRelayStore(),
              autoCheckUpdate: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final orbContainer = tester.widget<Container>(
          find.descendant(
            of: find.byKey(const ValueKey('home_voice_orb')),
            matching: find.byType(Container),
          ),
        );
        final orbBg = (orbContainer.decoration as BoxDecoration?)?.color;
        final orbIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const ValueKey('home_voice_orb')),
            matching: find.byType(Icon),
          ),
        );
        expect(orbBg, isNotNull);
        expect(orbIcon.color, isNotNull);
        expect(
          _wcagContrastRatio(orbBg!, orbIcon.color!),
          greaterThanOrEqualTo(4.5),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: PlanScreen(plan: fallbackPlan(40), store: FitRelayStore()),
          ),
        );
        await tester.pumpAndSettle();
        final slideTrack = tester.widget<Container>(
          find
              .descendant(
                of: find.byKey(const ValueKey('plan_slide_start_button')),
                matching: find.byType(Container),
              )
              .first,
        );
        final slideBg = (slideTrack.decoration as BoxDecoration?)?.color;
        final slideLabel = tester.widget<Text>(find.text('开始训练  →'));
        expect(slideBg, isNotNull);
        expect(slideLabel.style?.color, isNotNull);
        expect(
          _wcagContrastRatio(slideBg!, slideLabel.style!.color!),
          greaterThanOrEqualTo(4.5),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: WorkoutScreen(plan: fallbackPlan(40), store: FitRelayStore()),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('complete_set_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('rest_collapse_button')));
        await tester.pumpAndSettle();
        _expectFilledButtonMeetsAaContrast(
          tester,
          find.descendant(
            of: find.byKey(const ValueKey('collapsed_rest_bar')),
            matching: find.byType(FilledButton),
          ),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    },
  );

  testWidgets(
    'HomeScreen keeps the selected duration and course actions across a fold',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() {
        ActiveWorkoutCoordinator.instance.resetForTest();
        tester.binding.setSurfaceSize(null);
      });
      await tester.binding.setSurfaceSize(const Size(390, 840));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: HomeScreen(
            date: DateTime(2026, 12, 26, 10),
            store: FitRelayStore(),
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home_adjust')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('60'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('应用调整'));
      await tester.tap(find.text('应用调整'));
      await tester.pumpAndSettle();
      final wide = find.byKey(const ValueKey('home_wide_layout'));
      expect(wide, findsNothing);
      for (final width in [740.0, 852.0, 1280.0]) {
        await tester.binding.setSurfaceSize(Size(width, 880));
        await tester.pumpAndSettle();
        expect(wide, findsOneWidget);
        expect(find.text('60 分钟'), findsOneWidget);
        final open = tester.getRect(
          find.byKey(const ValueKey('home_pack_open_0')),
        );
        final start = tester.getRect(
          find.byKey(const ValueKey('home_pack_start_0')),
        );
        expect(open.left, greaterThan(width / 2));
        expect(open.right, lessThanOrEqualTo(start.left));
        expect(start.height, greaterThanOrEqualTo(44));
        expect(tester.takeException(), isNull);
      }
      await tester.binding.setSurfaceSize(const Size(360, 780));
      await tester.pumpAndSettle();
      expect(wide, findsNothing);
      expect(find.text('60 分钟'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'HomeScreen 常用训练 shows two complete tiles on 411dp & 360dp@1.3x, scrolls, and separates tap actions',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() {
        ActiveWorkoutCoordinator.instance.resetForTest();
        tester.binding.setSurfaceSize(null);
      });

      final viewports = <({Size size, double textScale, bool expectTwoUp})>[
        (size: const Size(411, 915), textScale: 1.0, expectTwoUp: true),
        (size: const Size(360, 800), textScale: 1.3, expectTwoUp: true),
        (size: const Size(320, 640), textScale: 1.0, expectTwoUp: false),
        (size: const Size(360, 800), textScale: 1.6, expectTwoUp: false),
      ];

      for (final vp in viewports) {
        await tester.binding.setSurfaceSize(vp.size);
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('home_packs_${vp.size.width}_${vp.textScale}'),
            theme: AppTheme.dark,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(vp.textScale)),
              child: child!,
            ),
            home: HomeScreen(
              date: DateTime(2026, 12, 26, 10),
              store: FitRelayStore(),
              autoCheckUpdate: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final listFinder = find.byKey(const ValueKey('home_pack_list'));
        await tester.scrollUntilVisible(
          listFinder,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(listFinder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final listRect = tester.getRect(listFinder);
        final tile0Rect = tester.getRect(
          find.byKey(const ValueKey('home_pack_tile_0')),
        );
        final open0Rect = tester.getRect(
          find.byKey(const ValueKey('home_pack_open_0')),
        );
        final start0Rect = tester.getRect(
          find.byKey(const ValueKey('home_pack_start_0')),
        );

        expect(tile0Rect.left, greaterThanOrEqualTo(listRect.left - 0.5));
        expect(tile0Rect.width, lessThanOrEqualTo(listRect.width + 0.5));
        expect(start0Rect.height, greaterThanOrEqualTo(44.0));
        expect(open0Rect.bottom, lessThanOrEqualTo(start0Rect.top));

        if (vp.expectTwoUp) {
          final tile1Rect = tester.getRect(
            find.byKey(const ValueKey('home_pack_tile_1')),
          );
          final start1Rect = tester.getRect(
            find.byKey(const ValueKey('home_pack_start_1')),
          );
          expect(tile1Rect.right, lessThanOrEqualTo(listRect.right + 0.5));
          expect(start1Rect.right, lessThanOrEqualTo(listRect.right + 0.5));
          expect(start1Rect.height, greaterThanOrEqualTo(44.0));
        }

        // Horizontal scroll still reveals the 3rd starter pack tile.
        await tester.drag(listFinder, const Offset(-260, 0));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('home_pack_tile_2')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      // Open-card and 直接开练 actions navigate to PlanScreen and WorkoutScreen without colliding.
      await tester.binding.setSurfaceSize(const Size(411, 915));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: HomeScreen(
            date: DateTime(2026, 12, 26, 10),
            store: FitRelayStore(),
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final listFinder = find.byKey(const ValueKey('home_pack_list'));
      await tester.scrollUntilVisible(
        listFinder,
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(listFinder);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('home_pack_open_0')));
      await tester.pumpAndSettle();
      expect(find.byType(PlanScreen), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('home_pack_start_0')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home_pack_start_0')));
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'SummaryScreen, CoursePacksScreen, ExerciseDetailScreen, and HistoryScreen accent surfaces meet WCAG AA contrast',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final sampleRecord = WorkoutRecord(
        id: 'rec_contrast',
        completedAt: DateTime(2026, 12, 26, 10),
        durationSeconds: 1200,
        completedSets: 4,
        completedSetsByExercise: const {'machine_chest_press': 4},
        planTitle: '上肢训练',
      );
      final sampleEntry = exerciseCatalog.first;

      for (final theme in [AppTheme.dark, AppTheme.light]) {
        SharedPreferences.setMockInitialValues({});
        final store = FitRelayStore();

        // SummaryScreen: dual-button footer (with course pack save)
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('summary_dual_${theme.brightness}'),
            theme: theme,
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              completedSetsByExercise: const {'machine_chest_press': 4},
              saveRecord: false,
              store: store,
            ),
          ),
        );
        await tester.pumpAndSettle();
        _expectFilledButtonMeetsAaContrast(
          tester,
          find.widgetWithText(FilledButton, '完成，回到首页'),
        );

        // SummaryScreen: single-button footer (no saveable exercises)
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('summary_single_${theme.brightness}'),
            theme: theme,
            home: SummaryScreen(
              completedSets: 0,
              durationSeconds: 60,
              saveRecord: false,
              store: store,
            ),
          ),
        );
        await tester.pumpAndSettle();
        _expectFilledButtonMeetsAaContrast(
          tester,
          find.widgetWithText(FilledButton, '完成，回到首页'),
        );

        // CoursePacksScreen: create course pack sheet primary CTA
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('course_packs_${theme.brightness}'),
            theme: theme,
            home: CoursePacksScreen(store: store),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('新建 +'));
        await tester.pumpAndSettle();
        _expectFilledButtonMeetsAaContrast(
          tester,
          find.widgetWithText(FilledButton, '保存课程包'),
        );

        // ExerciseDetailScreen: bottom CTA and preset sheet save CTA
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('exercise_detail_${theme.brightness}'),
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: child!,
            ),
            home: ExerciseDetailScreen(entry: sampleEntry, store: store),
          ),
        );
        await tester.pumpAndSettle();
        _expectFilledButtonMeetsAaContrast(
          tester,
          find.widgetWithText(FilledButton, '返回动作库'),
        );
        await tester.tap(find.widgetWithText(OutlinedButton, '设置'));
        await tester.pumpAndSettle();
        _expectFilledButtonMeetsAaContrast(
          tester,
          find.widgetWithText(FilledButton, '保存设定'),
        );

        // HistoryScreen: swipe-delete danger surface contrast
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('history_${theme.brightness}'),
            theme: theme,
            home: HistoryScreen(records: [sampleRecord], store: store),
          ),
        );
        await tester.pumpAndSettle();
        final dismissible = tester.widget<Dismissible>(
          find.byType(Dismissible),
        );
        final bgContainer = dismissible.background! as Container;
        final bgColor = bgContainer.color!;
        final row = bgContainer.child! as Row;
        final deleteIcon = row.children.whereType<Icon>().single;
        final deleteText = row.children.whereType<Text>().single;
        expect(
          _wcagContrastRatio(bgColor, deleteIcon.color!),
          greaterThanOrEqualTo(4.5),
        );
        expect(
          _wcagContrastRatio(bgColor, deleteText.style!.color!),
          greaterThanOrEqualTo(4.5),
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
    },
  );

  testWidgets(
    'SummaryScreen footer keeps full labels, shares one row when room permits, stacks when tight, and honors bottom safe area',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final store = FitRelayStore();

      Future<void> pumpSummary({
        required Size size,
        required double textScale,
        required bool reviewOnly,
        required double bottomInset,
        bool boldText = false,
      }) async {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(
              'summary_footer_${size.width}_${textScale}_${reviewOnly}_${bottomInset}_$boldText',
            ),
            theme: AppTheme.dark,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(textScale),
                boldText: boldText,
                padding: EdgeInsets.only(bottom: bottomInset),
                viewPadding: EdgeInsets.only(bottom: bottomInset),
              ),
              child: child!,
            ),
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              completedSetsByExercise: const {'machine_chest_press': 4},
              saveRecord: false,
              reviewOnly: reviewOnly,
              store: store,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // A short back action fits next to Save even with large text. The
      // longer post-workout action stacks at 180% without clipping either label.
      for (final vp in const [
        (
          size: Size(360, 800),
          scale: 1.3,
          inset: 34.0,
          review: true,
          bold: false,
          stacked: false,
        ),
        (
          size: Size(412, 915),
          scale: 1.3,
          inset: 34.0,
          review: true,
          bold: false,
          stacked: false,
        ),
        (
          size: Size(411, 915),
          scale: 1.0,
          inset: 0.0,
          review: true,
          bold: false,
          stacked: false,
        ),
        (
          size: Size(411, 915),
          scale: 1.0,
          inset: 0.0,
          review: false,
          bold: false,
          stacked: false,
        ),
        (
          size: Size(360, 800),
          scale: 1.3,
          inset: 34.0,
          review: false,
          bold: false,
          stacked: null,
        ),
        (
          size: Size(360, 800),
          scale: 1.3,
          inset: 34.0,
          review: false,
          bold: true,
          stacked: null,
        ),
        (
          size: Size(360, 800),
          scale: 1.8,
          inset: 34.0,
          review: false,
          bold: false,
          stacked: true,
        ),
      ]) {
        await pumpSummary(
          size: vp.size,
          textScale: vp.scale,
          reviewOnly: vp.review,
          bottomInset: vp.inset,
          boldText: vp.bold,
        );
        expect(tester.takeException(), isNull);
        final primary = vp.review ? '返回' : '完成，回到首页';
        const secondary = '存为课程包';
        expect(tester.widget<Text>(find.text(secondary)).overflow, isNull);
        if (vp.bold) {
          expect(
            MediaQuery.boldTextOf(tester.element(find.text(secondary))),
            isTrue,
          );
          expect(
            tester
                .renderObject<RenderParagraph>(find.text(secondary))
                .text
                .style
                ?.fontWeight,
            FontWeight.bold,
          );
        }
        for (final label in [primary, secondary]) {
          expectPhraseOnSingleLine(tester, find.text(label), label);
        }
        final saveRect = tester.getRect(
          find.widgetWithText(OutlinedButton, secondary),
        );
        final doneRect = tester.getRect(
          find.widgetWithText(FilledButton, primary),
        );
        final sideBySide =
            saveRect.right <= doneRect.left &&
            (saveRect.center.dy - doneRect.center.dy).abs() < 2;
        final stacked = doneRect.bottom <= saveRect.top;
        expect(sideBySide || stacked, isTrue);
        if (vp.stacked != null) expect(stacked, vp.stacked);
        for (final button in [saveRect, doneRect]) {
          expect(button.bottom, lessThanOrEqualTo(vp.size.height - vp.inset));
        }
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets(
    'HomeScreen 常用训练 tiles keep action count and duration phrases intact across 360dp@1.3x and normal viewports',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      addTearDown(() {
        ActiveWorkoutCoordinator.instance.resetForTest();
        tester.binding.setSurfaceSize(null);
      });

      for (final vp in const [
        (size: Size(411, 915), scale: 1.0),
        (size: Size(360, 800), scale: 1.3),
        (size: Size(412, 915), scale: 1.3),
      ]) {
        await tester.binding.setSurfaceSize(vp.size);
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('pack_meta_${vp.size.width}_${vp.scale}'),
            theme: AppTheme.dark,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(vp.scale)),
              child: child!,
            ),
            home: HomeScreen(
              date: DateTime(2026, 12, 26, 10),
              store: FitRelayStore(),
              autoCheckUpdate: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final listFinder = find.byKey(const ValueKey('home_pack_list'));
        await tester.scrollUntilVisible(
          listFinder,
          250,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(listFinder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        for (var i = 0; i < 2; i++) {
          final metaFinder = find.descendant(
            of: find.byKey(ValueKey('home_pack_open_$i')),
            matching: find.textContaining('分钟'),
          );
          expect(metaFinder, findsOneWidget);
          final metaText = tester.widget<Text>(metaFinder).data!;
          final exercisePhrase = RegExp(r'\d+ 个动作').stringMatch(metaText);
          final durationPhrase = RegExp(r'约 \d+ 分钟').stringMatch(metaText);
          expect(exercisePhrase, isNotNull);
          expect(durationPhrase, isNotNull);
          expectPhraseOnSingleLine(tester, metaFinder, exercisePhrase!);
          expectPhraseOnSingleLine(tester, metaFinder, durationPhrase!);
        }
      }

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('AppTextStyles.singleLineWidth responds to MediaQuery boldText', (
    tester,
  ) async {
    final boldText = ValueNotifier<bool>(false);
    addTearDown(boldText.dispose);
    var builds = 0;

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: DefaultTextStyle(
          style: const TextStyle(fontSize: 14),
          child: ValueListenableBuilder<bool>(
            valueListenable: boldText,
            builder: (context, bold, child) => MediaQuery(
              data: MediaQueryData(
                textScaler: const TextScaler.linear(1.3),
                boldText: bold,
              ),
              child: child!,
            ),
            child: Builder(
              builder: (context) {
                builds++;
                final width = AppTextStyles.singleLineWidth(
                  context,
                  '存为课程包',
                  const TextStyle(fontSize: 14),
                );
                expect(width, greaterThan(0));
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      ),
    );

    expect(builds, 1);
    boldText.value = true;
    await tester.pump();
    expect(builds, 2);
  });
}
