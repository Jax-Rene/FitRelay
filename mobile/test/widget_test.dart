import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/app.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/home/main_tab_shell.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/credential_store.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  testWidgets('new users authenticate with API key before profile setup', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final mockHttp = MockClient((request) async {
      if (request.url.path == '/v1/installations') {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if (body['invite_code'] == 'TEST-VALID-KEY') {
          return http.Response(
            jsonEncode({
              'installation_id': 'ins_widget',
              'access_token': 'widget-test-token-12345678901234567890',
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }
        return http.Response(
          jsonEncode({
            'error': {'code': 'invalid_installation', 'message': 'API Key 无效'},
          }),
          400,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      return http.Response('{}', 404);
    });
    final apiClient = ApiClient(client: mockHttp, baseUrl: 'http://api.test');

    await tester.pumpWidget(SuilianApp(apiClient: apiClient));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('api_key_input')), findsOneWidget);
    expect(find.text('进入'), findsOneWidget);
    const appIcon = AssetImage('assets/branding/fitrelay.png');
    expect(find.image(appIcon), findsOneWidget);

    // Invalid key shows normalized inline error, clears while typing, and stays on login.
    await tester.enterText(find.byKey(const Key('api_key_input')), 'BAD-KEY');
    await tester.tap(find.byKey(const Key('login_submit')));
    await tester.pumpAndSettle();
    expect(find.text('访问密钥无效'), findsOneWidget);
    expect(find.textContaining('API Key'), findsNothing);
    expect(find.text('欢迎来到 Fitrelay'), findsNothing);

    // Typing clears the inline error before resubmitting.
    await tester.enterText(
      find.byKey(const Key('api_key_input')),
      'TEST-VALID-KEY',
    );
    await tester.pump();
    expect(find.text('访问密钥无效'), findsNothing);

    // Valid key proceeds to onboarding.
    await tester.tap(find.byKey(const Key('login_submit')));
    await tester.pumpAndSettle();
    expect(find.text('欢迎来到 Fitrelay'), findsOneWidget);
    expect(find.image(appIcon), findsOneWidget);
    expect(find.text('不用坚持打卡，\n每次来都能练。'), findsOneWidget);

    await tester.tap(find.text('开始设置  →'));
    await tester.pumpAndSettle();
    expect(find.text('你的性别是？'), findsOneWidget);
    expect(find.text('1 / 7 · 性别'), findsOneWidget);
    expect(
      find.text('用于估算基础消耗和推荐强度，不影响你选择任何训练内容。'),
      findsOneWidget,
    );
  });

  testWidgets('completed workout opens instantly and offers restart', (
    tester,
  ) async {
    final now = DateTime.now();
    final record = WorkoutRecord(
      id: 'today',
      completedAt: now,
      durationSeconds: 2400,
      completedSets: 9,
      completedSetsByExercise: const {
        'leg_press': 3,
        'machine_chest_press': 3,
        'lat_pulldown': 3,
      },
    );
    SharedPreferences.setMockInitialValues({
      'workout_records_v1': [jsonEncode(record.toJson())],
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: HomeScreen(
          date: now,
          environmentService: _FakeEnvironmentService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('练完了'), findsOneWidget);
    expect(find.text('重新开练'), findsOneWidget);
    expect(find.text('沿用上次'), findsNothing);
    expect(find.textContaining('上海市 · 徐汇区'), findsOneWidget);
    expect(find.textContaining('湿度 68%'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('today_record')));
    await tester.tap(find.byKey(const Key('today_record')));
    await tester.pumpAndSettle();
    expect(find.text('完成 9 个有效组，训练已记录。'), findsOneWidget);
    expect(find.text('正在整理训练…'), findsNothing);
  });

  testWidgets('an older workout is not presented as completed today', (
    tester,
  ) async {
    final today = DateTime(2026, 7, 24);
    final record = WorkoutRecord(
      id: 'yesterday',
      completedAt: DateTime(2026, 7, 23, 20),
      durationSeconds: 1800,
      completedSets: 6,
      completedSetsByExercise: const {'leg_press': 3, 'lat_pulldown': 3},
    );
    SharedPreferences.setMockInitialValues({
      'workout_records_v1': [jsonEncode(record.toJson())],
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: HomeScreen(
          date: today,
          environmentService: _FakeEnvironmentService(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('练完了'), findsNothing);
    expect(find.byKey(const ValueKey('home_direct_start')), findsOneWidget);
    expect(find.text('重新开练'), findsNothing);
  });

  testWidgets('ending before the first set requires explicit abandonment', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    await tester.pumpWidget(
      MaterialApp(home: WorkoutScreen(plan: fallbackPlan(60))),
    );
    await tester.tap(find.text('结束'));
    await tester.pumpAndSettle();
    expect(find.text('还没有完成任何一组'), findsOneWidget);
    expect(find.text('现在结束不会保存训练记录。'), findsOneWidget);
  });

  testWidgets('rest countdown decreases every second and sounds once at zero', (
    tester,
  ) async {
    const channel = MethodChannel('ai.suilian.suilian_ai/rest_timer');
    var soundCalls = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'playCompletionSound') soundCalls++;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );

    await tester.binding.setSurfaceSize(const Size(430, 900));
    await tester.pumpWidget(
      MaterialApp(home: WorkoutScreen(plan: fallbackPlan(60))),
    );
    await tester.tap(find.byKey(const ValueKey('complete_set_button')));
    await tester.pump();
    expect(find.text('1:30'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1:29'), findsOneWidget);

    await tester.pump(const Duration(seconds: 89));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('workout_rest_fullscreen')), findsNothing);
    expect(find.text('第 2 组 · 开始'), findsOneWidget);
    expect(find.byKey(const ValueKey('complete_set_button')), findsOneWidget);
    expect(soundCalls, 1);

    await tester.pump(const Duration(seconds: 3));
    expect(soundCalls, 1);
  });

  testWidgets('core screens fit a small phone with larger text', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(375, 667));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    const media = MediaQueryData(
      size: Size(375, 667),
      textScaler: TextScaler.linear(1.2),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: MediaQuery(
          data: media,
          child: HomeScreen(
            date: DateTime(2026, 7, 13),
            environmentService: _FakeEnvironmentService(),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: MediaQuery(
          data: media,
          child: WorkoutScreen(plan: fallbackPlan(60)),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('locks API key input while login request is pending', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final pendingResponse = Completer<http.Response>();
    var loginCalls = 0;
    final mockHttp = MockClient((request) {
      if (request.url.path == '/v1/installations') {
        loginCalls++;
        return pendingResponse.future;
      }
      return Future.value(http.Response('{}', 404));
    });
    final credStore = CredentialStore(storage: _InMemorySecureStorage());
    final apiClient = ApiClient(
      client: mockHttp,
      baseUrl: 'http://api.test',
      credentialStore: credStore,
    );

    await tester.pumpWidget(
      SuilianApp(
        key: const ValueKey('login_lock_test'),
        apiClient: apiClient,
        autoCheckUpdate: false,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.enterText(find.byKey(const Key('api_key_input')), 'FIRST-KEY');
    await tester.tap(find.byKey(const Key('login_submit')));
    await tester.pump();

    expect(loginCalls, 1);
    expect(find.text('正在验证…'), findsOneWidget);
    final lockedField = tester.widget<TextField>(
      find.byKey(const Key('api_key_input')),
    );
    expect(lockedField.enabled, isFalse);
    expect(lockedField.readOnly, isTrue);

    // Tapping the locked input or submit while pending must not focus, edit,
    // or fire a duplicate login request.
    await tester.tap(
      find.byKey(const Key('api_key_input')),
      warnIfMissed: false,
    );
    await tester.tap(find.byKey(const Key('login_submit')));
    await tester.pump();
    final lockedEditable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const Key('api_key_input')),
        matching: find.byType(EditableText),
      ),
    );
    expect(lockedEditable.readOnly, isTrue);
    expect(lockedEditable.focusNode.hasFocus, isFalse);
    expect(lockedField.controller?.text, 'FIRST-KEY');
    expect(find.text('正在验证…'), findsOneWidget);
    expect(loginCalls, 1);

    // Once the pending request fails, the input unlocks for editing and retry.
    pendingResponse.complete(
      http.Response(
        jsonEncode({
          'error': {'code': 'invalid_installation', 'message': 'API Key 无效'},
        }),
        400,
        headers: {'content-type': 'application/json; charset=utf-8'},
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('访问密钥无效'), findsOneWidget);
    final unlockedField = tester.widget<TextField>(
      find.byKey(const Key('api_key_input')),
    );
    expect(unlockedField.enabled, isTrue);
    expect(unlockedField.readOnly, isFalse);
    await tester.enterText(find.byKey(const Key('api_key_input')), 'RETRY-KEY');
    await tester.pump();
    expect(unlockedField.controller?.text, 'RETRY-KEY');
  });

  testWidgets(
    'sessionExpired shows expired hint on background and foreground 401, but manual logout does not',
    (tester) async {
      const origin = 'http://api.test';
      const expiredHint = '登录已过期，请重新输入密钥';
      final accountId = AccountIdentity.deriveId(
        origin: origin,
        apiKey: 'KEY-EXPIRE-TEST',
      );
      final credStore = CredentialStore(storage: _InMemorySecureStorage());

      // 1. Background 401 (during post-restore syncWithRemote) lands on login with hint.
      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        AccountIdentity.activeAccountIdPrefKey: accountId,
        AccountIdentity.sessionStatePrefKey: 'active',
        AccountIdentity.scopedKey(accountId, 'onboarding_completed'): true,
      });
      final bgPrefs = await SharedPreferences.getInstance();
      await credStore.saveToken(
        bgPrefs,
        token: 'tok_expired_bg',
        origin: origin,
      );

      final bgApi = ApiClient(
        baseUrl: origin,
        credentialStore: credStore,
        client: MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {'code': 'unauthorized', 'message': '访问凭证无效。'},
            }),
            401,
            headers: {'content-type': 'application/json; charset=utf-8'},
          ),
        ),
      );

      await tester.pumpWidget(
        SuilianApp(
          key: const ValueKey('bg_401_test'),
          apiClient: bgApi,
          autoCheckUpdate: false,
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('api_key_input')), findsOneWidget);
      expect(find.text(expiredHint), findsOneWidget);

      // 2. Foreground 401 lands on login with hint; re-login clears it; manual logout has no hint.
      var return401 = false;
      final fgApi = ApiClient(
        baseUrl: origin,
        credentialStore: credStore,
        client: MockClient((request) async {
          if (request.url.path == '/v1/installations') {
            return http.Response(
              jsonEncode({
                'installation_id': 'ins_fg',
                'access_token': 'tok_fg_fresh',
              }),
              201,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (return401) {
            return http.Response(
              jsonEncode({
                'error': {'code': 'unauthorized', 'message': '访问凭证无效。'},
              }),
              401,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response(
            jsonEncode({
              'course_packs': [],
              'exercise_presets': {},
              'messages': [],
              'memories': [],
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      SharedPreferences.setMockInitialValues({
        'local_session_active': true,
        AccountIdentity.activeAccountIdPrefKey: accountId,
        AccountIdentity.sessionStatePrefKey: 'active',
        AccountIdentity.scopedKey(accountId, 'onboarding_completed'): true,
      });
      final fgPrefs = await SharedPreferences.getInstance();
      await credStore.saveToken(
        fgPrefs,
        token: 'tok_fg_active',
        origin: origin,
      );

      await tester.pumpWidget(
        SuilianApp(
          key: const ValueKey('fg_401_and_logout_test'),
          apiClient: fgApi,
          autoCheckUpdate: false,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(MainTabShell), findsOneWidget);
      expect(find.text(expiredHint), findsNothing);

      // Trigger foreground 401 -> returns to LoginScreen with expired hint.
      return401 = true;
      await expectLater(
        fgApi.fetchCoursePacks(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 401),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('api_key_input')), findsOneWidget);
      expect(find.text(expiredHint), findsOneWidget);

      // Re-login clears hint and enters MainTabShell.
      return401 = false;
      await tester.enterText(
        find.byKey(const Key('api_key_input')),
        'KEY-EXPIRE-TEST',
      );
      await tester.tap(find.byKey(const Key('login_submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(MainTabShell), findsOneWidget);
      expect(find.text(expiredHint), findsNothing);

      // Manual logout lands on LoginScreen with NO expired hint.
      final shell = tester.widget<MainTabShell>(find.byType(MainTabShell));
      await Future<void>.sync(shell.onLogout);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('api_key_input')), findsOneWidget);
      expect(find.text(expiredHint), findsNothing);
    },
  );
}

class _InMemorySecureStorage implements SecureKeyValueStorage {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

class _FakeEnvironmentService implements EnvironmentService {
  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async => EnvironmentSnapshot(
    locationLabel: '上海市 · 徐汇区',
    weatherLabel: '多云 29°',
    humidity: 68,
    updatedAt: DateTime(2026, 7, 24, 12),
  );
}
