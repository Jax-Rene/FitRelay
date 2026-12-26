import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suilian_ai/features/auth/login_screen.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/onboarding/onboarding_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

ThemeData get goldenTheme => AppTheme.light.copyWith(
  textTheme: AppTheme.light.textTheme.apply(fontFamily: 'GoldenChinese'),
  primaryTextTheme: AppTheme.light.primaryTextTheme.apply(
    fontFamily: 'GoldenChinese',
  ),
  filledButtonTheme: FilledButtonThemeData(
    style: FilledButton.styleFrom(
      backgroundColor: AppColors.text,
      foregroundColor: Colors.white,
      elevation: 0,
      minimumSize: const Size.fromHeight(52),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      textStyle: const TextStyle(
        fontFamily: 'GoldenChinese',
        fontWeight: FontWeight.w700,
        fontSize: 15,
      ),
    ),
  ),
  outlinedButtonTheme: OutlinedButtonThemeData(
    style: OutlinedButton.styleFrom(
      foregroundColor: AppColors.text,
      backgroundColor: AppColors.panel,
      side: const BorderSide(color: AppColors.line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      textStyle: const TextStyle(
        fontFamily: 'GoldenChinese',
        fontWeight: FontWeight.w600,
      ),
    ),
  ),
  textButtonTheme: TextButtonThemeData(
    style: TextButton.styleFrom(
      foregroundColor: AppColors.text,
      textStyle: const TextStyle(
        fontFamily: 'GoldenChinese',
        fontWeight: FontWeight.w600,
      ),
    ),
  ),
  appBarTheme: AppTheme.light.appBarTheme.copyWith(
    titleTextStyle: AppTheme.light.appBarTheme.titleTextStyle?.copyWith(
      fontFamily: 'GoldenChinese',
    ),
  ),
  chipTheme: AppTheme.light.chipTheme.copyWith(
    labelStyle: AppTheme.light.chipTheme.labelStyle?.copyWith(
      fontFamily: 'GoldenChinese',
    ),
    secondaryLabelStyle: AppTheme.light.chipTheme.secondaryLabelStyle?.copyWith(
      fontFamily: 'GoldenChinese',
    ),
  ),
);

Future<void> renderScreen(
  WidgetTester tester,
  Widget screen,
  String goldenName, {
  bool waitForAssets = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(430, 900));
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: goldenTheme,
      home: RepaintBoundary(key: const Key('capture'), child: screen),
    ),
  );
  await tester.pump(const Duration(milliseconds: 300));
  if (screen is LoginScreen) {
    // Let the form finish its delayed entrance after the first frame.
    await tester.pump(const Duration(milliseconds: 400));
  }
  if (waitForAssets) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
  }
  await expectLater(
    find.byKey(const Key('capture')),
    matchesGoldenFile('goldens/$goldenName.png'),
  );
}

Future<void> captureCurrent(WidgetTester tester, String goldenName) async {
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pumpAndSettle();
  await expectLater(
    find.byKey(const Key('capture')),
    matchesGoldenFile('goldens/$goldenName.png'),
  );
}

void main() {
  setUpAll(() async {
    final bytes = await File(
      '/System/Library/Fonts/Hiragino Sans GB.ttc',
    ).readAsBytes();
    final loader = FontLoader('GoldenChinese')
      ..addFont(Future.value(ByteData.sublistView(Uint8List.fromList(bytes))));
    await loader.load();
    final iconLoader = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await iconLoader.load();
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('login screenshot', (tester) async {
    await renderScreen(tester, LoginScreen(onLogin: (_) async {}), '00_login');
  });

  testWidgets('complete onboarding screenshots', (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: goldenTheme,
        home: RepaintBoundary(
          key: const Key('capture'),
          child: OnboardingScreen(
            onCompleted: () {},
            referenceDate: DateTime(2026, 7, 12),
          ),
        ),
      ),
    );
    await captureCurrent(tester, '01_welcome');
    await tester.tap(find.text('开始设置  →'));
    await captureCurrent(tester, '02_gender');
    for (final name in [
      '03_birthday',
      '04_height',
      '05_weight',
      '06_experience',
      '07_limitations',
      '08_optional_voice',
    ]) {
      await tester.tap(find.text('继续  →'));
      await captureCurrent(tester, name);
    }
    await tester.enterText(find.byType(TextField), '想增肌，偏好器械，不喜欢跑步。');
    await captureCurrent(tester, '09_note_filled');
  });

  testWidgets('home screenshot', (tester) async {
    await renderScreen(
      tester,
      HomeScreen(
        date: DateTime(2026, 7, 13),
        environmentService: _GoldenEnvironmentService(),
      ),
      '10_home',
    );
  });

  testWidgets('plan screenshot', (tester) async {
    await renderScreen(
      tester,
      PlanScreen(plan: fallbackPlan(60)),
      '11_plan',
      waitForAssets: true,
    );
  });

  testWidgets('workout screenshot', (tester) async {
    // The widget test has no Android notification event source.
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('ai.suilian.suilian_ai/workout_notif_events'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    await renderScreen(
      tester,
      WorkoutScreen(plan: fallbackPlan(60)),
      '12_workout',
    );
  });

  testWidgets('summary screenshot', (tester) async {
    await renderScreen(
      tester,
      const SummaryScreen(
        completedSets: 9,
        durationSeconds: 2400,
        saveRecord: false,
        completedSetsByExercise: {
          'leg_press': 3,
          'machine_chest_press': 3,
          'lat_pulldown': 3,
        },
      ),
      '13_summary',
    );
  });

  testWidgets('exercise library screenshot', (tester) async {
    await renderScreen(
      tester,
      const ExerciseLibraryScreen(),
      '14_exercise_library',
      waitForAssets: true,
    );
  });

  testWidgets('exercise detail screenshot', (tester) async {
    await renderScreen(
      tester,
      ExerciseDetailScreen(entry: exerciseCatalog.first, selectionMode: true),
      '15_exercise_detail',
      waitForAssets: true,
    );
  });

  testWidgets('filtered exercise library screenshot', (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: goldenTheme,
        home: const RepaintBoundary(
          key: Key('capture'),
          child: ExerciseLibraryScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, '哑铃'));
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byKey(const Key('capture')),
      matchesGoldenFile('goldens/16_exercise_library_dumbbell.png'),
    );
  });
}

class _GoldenEnvironmentService implements EnvironmentService {
  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async => EnvironmentSnapshot(
    locationLabel: '上海市 · 徐汇区',
    weatherLabel: '多云 29°',
    humidity: 68,
    updatedAt: DateTime(2026, 7, 13, 12),
  );
}
