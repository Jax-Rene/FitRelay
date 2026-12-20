import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/services/update_service.dart';

class _FakeUpdatePlatform implements UpdatePlatform {
  _FakeUpdatePlatform(this.version);

  final AppVersionInfo? version;

  @override
  Future<AppVersionInfo?> getAppVersion() async => version;

  @override
  Future<String?> getUpdateCacheDir() async => null;

  @override
  Future<UpdateInstallStatus> installApk(
    String path, {
    String expectedSha256 = '',
  }) async => UpdateInstallStatus.launched;

  @override
  Future<void> openExternalUrl(String url) async {}
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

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
}
