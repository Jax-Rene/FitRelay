import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/auth/login_screen.dart';
import 'package:suilian_ai/features/onboarding/onboarding_screen.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/theme/app_theme.dart';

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
  final button = tester.widget<FilledButton>(finder);
  final bg = button.style?.backgroundColor?.resolve(states);
  final fg = button.style?.foregroundColor?.resolve(states);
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
      const channel = MethodChannel('ai.suilian.suilian_ai/workout_notification');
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

  test('normalizeLoginErrorMessage rewrites raw API Key errors consistently', () {
    expect(normalizeLoginErrorMessage('API Key 无效'), '访问密钥无效');
    expect(
      normalizeLoginErrorMessage(Exception('API Key 已过期')),
      '访问密钥已过期',
    );
    expect(normalizeLoginErrorMessage('无效的 api_key'), '无效的访问密钥');
    expect(normalizeLoginErrorMessage('Invalid API key'), '访问密钥无效');
    expect(normalizeLoginErrorMessage('网络连接超时，请重试'), '网络连接超时，请重试');
  });

  testWidgets(
    'LoginScreen normalizes invalid key error, clears on typing, and ignores stale failure',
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

      // Trigger a slow login and edit input before it fails; stale error is ignored.
      await tester.tap(find.byKey(const Key('login_submit')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('api_key_input')),
        'EDITED-KEY',
      );
      await tester.pump();

      firstAttempt.completeError(Exception('API Key 已失效'));
      await tester.pumpAndSettle();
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
        expect(
          find.text('用于估算基础消耗和推荐强度，不影响你选择任何训练内容。'),
          findsOneWidget,
        );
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
}
