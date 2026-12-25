import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/app.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';

class _FakeUpdatePlatform implements UpdatePlatform {
  _FakeUpdatePlatform(this.version);

  final AppVersionInfo? version;

  @override
  Future<AppVersionInfo?> getAppVersion() async => version;

  @override
  Future<String?> getUpdateCacheDir() async => null;

  @override
  Future<bool> canInstallPackages() async => true;

  @override
  Future<UpdateInstallStatus> installApk(
    String path, {
    String expectedSha256 = '',
  }) async => UpdateInstallStatus.launched;

  @override
  Future<void> openExternalUrl(String url) async {}
}

class _NoopEnvironmentService implements EnvironmentService {
  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async => EnvironmentSnapshot(
    locationLabel: '上海市 · 徐汇区',
    weatherLabel: '晴 24°',
    humidity: 55,
    updatedAt: DateTime(2026, 12, 20, 12),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.dismissPendingUpdate();
  });

  http.Client mockVersionClient(int remoteCode) => MockClient((request) async {
    expect(request.url.path, '/v1/app/version');
    return http.Response(
      jsonEncode({
        'version_code': remoteCode,
        'version_name': '1.0.0',
        'release_notes': '支持自动检查更新',
        'apk_size_bytes': 37000000,
        'download_url': 'https://api.test/v1/app/download',
        'fallback_url': 'https://github.com/example/app.apk',
      }),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  });

  test('detects newer remote versionCode', () async {
    final service = UpdateService(
      client: mockVersionClient(15),
      baseUrl: 'https://api.test',
      platform: _FakeUpdatePlatform(
        const AppVersionInfo(versionName: '1.0.0', versionCode: 10),
      ),
    );
    final result = await service.checkForUpdate();
    expect(result, isNotNull);
    expect(result!.hasUpdate, isTrue);
    expect(result.latest.versionCode, 15);
    expect(result.latest.releaseNotes, '支持自动检查更新');
  });

  test('returns hasUpdate=false when already up to date', () async {
    final service = UpdateService(
      client: mockVersionClient(10),
      baseUrl: 'https://api.test',
      platform: _FakeUpdatePlatform(
        const AppVersionInfo(versionName: '1.0.0', versionCode: 10),
      ),
    );
    final result = await service.checkForUpdate();
    expect(result, isNotNull);
    expect(result!.hasUpdate, isFalse);
  });

  test('respects skipped version for auto check and ignores for manual', () async {
    final service = UpdateService(
      client: mockVersionClient(20),
      baseUrl: 'https://api.test',
      platform: _FakeUpdatePlatform(
        const AppVersionInfo(versionName: '1.0.0', versionCode: 10),
      ),
    );
    await service.skipVersion(20);

    final autoResult = await service.checkForUpdate(ignoreSkipped: false);
    expect(autoResult!.hasUpdate, isFalse);

    final manualResult = await service.checkForUpdate(ignoreSkipped: true);
    expect(manualResult!.hasUpdate, isTrue);
  });

  test('returns null cleanly when platform version is unavailable', () async {
    final service = UpdateService(
      client: mockVersionClient(20),
      baseUrl: 'https://api.test',
      platform: _FakeUpdatePlatform(null),
    );
    expect(await service.checkForUpdate(), isNull);
  });

  test('normalizes Flutter split-per-abi version codes across ABIs', () async {
    expect(
      const AppVersionInfo(versionName: '1.0.17', versionCode: 2017).displayLabel,
      'v1.0.17 (Build 17)',
    );

    final newerArm64 = UpdateService(
      client: mockVersionClient(2017),
      baseUrl: 'https://api.test',
      platform: _FakeUpdatePlatform(
        const AppVersionInfo(versionName: '1.0.0', versionCode: 2012),
      ),
    );
    expect((await newerArm64.checkForUpdate())!.hasUpdate, isTrue);

    final sameArm64 = UpdateService(
      client: mockVersionClient(2017),
      baseUrl: 'https://api.test',
      platform: _FakeUpdatePlatform(
        const AppVersionInfo(versionName: '1.0.17', versionCode: 2017),
      ),
    );
    expect((await sameArm64.checkForUpdate())!.hasUpdate, isFalse);

    final sameCrossAbi = UpdateService(
      client: mockVersionClient(2017),
      baseUrl: 'https://api.test',
      platform: _FakeUpdatePlatform(
        const AppVersionInfo(versionName: '1.0.17', versionCode: 4017),
      ),
    );
    expect((await sameCrossAbi.checkForUpdate())!.hasUpdate, isFalse);

    final newerCrossAbi = UpdateService(
      client: mockVersionClient(2018),
      baseUrl: 'https://api.test',
      platform: _FakeUpdatePlatform(
        const AppVersionInfo(versionName: '1.0.17', versionCode: 4017),
      ),
    );
    expect((await newerCrossAbi.checkForUpdate())!.hasUpdate, isTrue);
  });

  testWidgets('SuilianApp does not interrupt unauthenticated login with update dialog', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final updateService = UpdateService(
      client: mockVersionClient(2025),
      baseUrl: 'https://api.test',
      platform: _FakeUpdatePlatform(
        const AppVersionInfo(versionName: '1.0.23', versionCode: 2023),
      ),
    );

    await tester.pumpWidget(SuilianApp(updateService: updateService));
    await tester.pumpAndSettle();

    expect(find.text('发现新版本'), findsNothing);
    expect(find.byKey(const Key('api_key_input')), findsOneWidget);
  });

  testWidgets(
    'HomeScreen checks updates silently into a non-modal banner without stacking dialogs',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      var checks = 0;
      final client = MockClient((request) async {
        checks++;
        return http.Response(
          jsonEncode({
            'version_code': 2025,
            'version_name': '1.0.25',
            'release_notes': '优化健康连接与自动更新',
            'apk_size_bytes': 37000000,
            'download_url': 'https://api.test/v1/app/download',
            'fallback_url': 'https://github.com/example/app.apk',
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final updateService = UpdateService(
        client: client,
        baseUrl: 'https://api.test',
        platform: _FakeUpdatePlatform(
          const AppVersionInfo(versionName: '1.0.23', versionCode: 2023),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: DateTime(2026, 12, 20),
            environmentService: _NoopEnvironmentService(),
            updateService: updateService,
            autoUpdateCooldown: Duration.zero,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(checks, 1);
      // Non-modal banner appears instead of blocking dialog.
      expect(find.textContaining('发现新版本 v1.0.25'), findsOneWidget);
      expect(find.text('立即更新'), findsNothing);

      // Tapping the banner opens the update dialog cleanly.
      await tester.tap(find.textContaining('发现新版本 v1.0.25'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本'), findsOneWidget);
      expect(find.text('立即更新'), findsOneWidget);

      // Resume while dialog is already visible should not stack another dialog.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(checks, 1);
      expect(find.text('发现新版本'), findsOneWidget);

      // Dismissing dialog marks version prompted; banner is gone cleanly.
      await tester.tap(find.text('暂不更新'));
      await tester.pumpAndSettle();
      expect(find.text('发现新版本'), findsNothing);
      expect(find.textContaining('发现新版本 v1.0.25'), findsNothing);
    },
  );
}
