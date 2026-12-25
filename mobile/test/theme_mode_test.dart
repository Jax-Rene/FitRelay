import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/app.dart';
import 'package:suilian_ai/features/account/account_screen.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppThemeController.mode.value = ThemeMode.system;
  });

  tearDown(() {
    AppThemeController.mode.value = ThemeMode.system;
  });

  test('AppThemeController defaults to dark (Focus Coach) and persists mode', () async {
    await AppThemeController.load();
    expect(AppThemeController.mode.value, ThemeMode.dark);

    await AppThemeController.setMode(ThemeMode.light);
    expect(AppThemeController.mode.value, ThemeMode.light);
    AppThemeController.mode.value = ThemeMode.dark;
    await AppThemeController.load();
    expect(AppThemeController.mode.value, ThemeMode.light);

    await AppThemeController.setMode(ThemeMode.system);
    await AppThemeController.load();
    expect(AppThemeController.mode.value, ThemeMode.system);

    await AppThemeController.setMode(ThemeMode.dark);
    await AppThemeController.load();
    expect(AppThemeController.mode.value, ThemeMode.dark);
  });

  testWidgets('SuilianApp follows system brightness when set to system mode', (
    tester,
  ) async {
    final dispatcher = tester.platformDispatcher;
    addTearDown(dispatcher.clearPlatformBrightnessTestValue);
    await AppThemeController.setMode(ThemeMode.system);

    dispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpWidget(const SuilianApp());
    await tester.pumpAndSettle();

    final lightCtx = tester.element(find.byType(Scaffold).first);
    expect(Theme.of(lightCtx).brightness, Brightness.light);
    expect(lightCtx.colors.background, AppPalette.light.background);

    dispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();

    final darkCtx = tester.element(find.byType(Scaffold).first);
    expect(Theme.of(darkCtx).brightness, Brightness.dark);
    expect(darkCtx.colors.background, AppPalette.dark.background);
  });

  testWidgets('AccountScreen switches appearance mode cleanly', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        home: AccountScreen(onLogout: () async {}),
      ),
    );
    await tester.pumpAndSettle();

    final darkOption = find.text('深色');
    await tester.scrollUntilVisible(
      darkOption,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(darkOption);
    await tester.pumpAndSettle();
    expect(AppThemeController.mode.value, ThemeMode.dark);

    await tester.tap(find.text('浅色'));
    await tester.pumpAndSettle();
    expect(AppThemeController.mode.value, ThemeMode.light);

    await tester.tap(find.text('跟随系统'));
    await tester.pumpAndSettle();
    expect(AppThemeController.mode.value, ThemeMode.system);
  });
}
