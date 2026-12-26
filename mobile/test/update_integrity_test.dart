import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/services/update_service.dart';

const _arm64GitHubUrl =
    'https://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-latest.apk';
const _v7aGitHubUrl =
    'https://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-armeabi-v7a.apk';
const _x8664GitHubUrl =
    'https://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-x86_64.apk';

class _InstallCall {
  const _InstallCall({required this.path, required this.expectedSha256});

  final String path;
  final String expectedSha256;
}

class _FakeUpdatePlatform implements UpdatePlatform {
  _FakeUpdatePlatform({this.version, this.cacheDir, this.onInstallApk});

  final AppVersionInfo? version;
  final String? cacheDir;
  final Future<UpdateInstallStatus> Function(
    String path,
    String expectedSha256,
  )?
  onInstallApk;

  final List<_InstallCall> installCalls = <_InstallCall>[];
  final List<String> openedUrls = <String>[];

  @override
  Future<AppVersionInfo?> getAppVersion() async => version;

  @override
  Future<String?> getUpdateCacheDir() async => cacheDir;

  @override
  Future<bool> canInstallPackages() async => true;

  @override
  Future<UpdateInstallStatus> installApk(
    String path, {
    String expectedSha256 = '',
  }) async {
    installCalls.add(_InstallCall(path: path, expectedSha256: expectedSha256));
    final handler = onInstallApk;
    if (handler != null) {
      return handler(path, expectedSha256);
    }
    return UpdateInstallStatus.launched;
  }

  @override
  Future<void> openExternalUrl(String url) async {
    openedUrls.add(url);
  }
}

String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

Directory _createTempCacheDir() {
  final dir = Directory.systemTemp.createTempSync('suilian_update_test_');
  addTearDown(() {
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  });
  return dir;
}

Map<String, dynamic> _manifestWithArtifacts({
  required List<int> arm64Bytes,
  required List<int> v7aBytes,
  required List<int> x86Bytes,
  String baseUrl = 'https://api.test',
  String fallbackUrl = _arm64GitHubUrl,
}) => <String, dynamic>{
  'version_code': 2035,
  'version_name': '1.0.35',
  'release_notes': '修复更新链路安全校验',
  'apk_size_bytes': arm64Bytes.length,
  'apk_sha256': _sha256Hex(arm64Bytes),
  'download_url': '$baseUrl/v1/app/download',
  'fallback_url': fallbackUrl,
  'artifacts': <String, dynamic>{
    'armeabi-v7a': <String, dynamic>{
      'version_code': 1035,
      'apk_size_bytes': v7aBytes.length,
      'apk_sha256': _sha256Hex(v7aBytes),
      'download_url': _v7aGitHubUrl,
    },
    'x86_64': <String, dynamic>{
      'version_code': 4035,
      'apk_size_bytes': x86Bytes.length,
      'apk_sha256': _sha256Hex(x86Bytes),
      'download_url': _x8664GitHubUrl,
    },
  },
};

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ABI manifest resolution and version checks', () {
    test(
      'selects matching armeabi-v7a and x86_64 artifacts by local ABI',
      () async {
        final arm64Bytes = utf8.encode('arm64-apk-payload');
        final v7aBytes = utf8.encode('armeabi-v7a-apk-payload');
        final x86Bytes = utf8.encode('x86_64-apk-payload');
        final manifest = _manifestWithArtifacts(
          arm64Bytes: arm64Bytes,
          v7aBytes: v7aBytes,
          x86Bytes: x86Bytes,
        );

        MockClient buildClient() => MockClient((request) async {
          expect(request.followRedirects, isFalse);
          expect(request.url.path, '/v1/app/version');
          return http.Response(
            jsonEncode(manifest),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final v7aService = UpdateService(
          client: buildClient(),
          baseUrl: 'https://api.test',
          platform: _FakeUpdatePlatform(
            version: const AppVersionInfo(
              versionName: '1.0.34',
              versionCode: 1034,
            ),
          ),
        );
        final v7aResult = await v7aService.checkForUpdate();
        expect(v7aResult, isNotNull);
        expect(v7aResult!.hasUpdate, isTrue);
        expect(v7aResult.latest.versionCode, 1035);
        expect(v7aResult.latest.apkSizeBytes, v7aBytes.length);
        expect(v7aResult.latest.apkSha256, _sha256Hex(v7aBytes));
        expect(v7aResult.latest.downloadUrl, _v7aGitHubUrl);
        expect(v7aResult.latest.fallbackUrl, isEmpty);

        final x86Service = UpdateService(
          client: buildClient(),
          baseUrl: 'https://api.test',
          platform: _FakeUpdatePlatform(
            version: const AppVersionInfo(
              versionName: '1.0.34',
              versionCode: 4034,
            ),
          ),
        );
        final x86Result = await x86Service.checkForUpdate();
        expect(x86Result, isNotNull);
        expect(x86Result!.hasUpdate, isTrue);
        expect(x86Result.latest.versionCode, 4035);
        expect(x86Result.latest.apkSizeBytes, x86Bytes.length);
        expect(x86Result.latest.apkSha256, _sha256Hex(x86Bytes));
        expect(x86Result.latest.downloadUrl, _x8664GitHubUrl);
        expect(x86Result.latest.fallbackUrl, isEmpty);
      },
    );

    test(
      'arm64 and raw builds keep root fields and drop cross-ABI fallback',
      () async {
        final arm64Bytes = utf8.encode('arm64-root-apk');
        final manifest = _manifestWithArtifacts(
          arm64Bytes: arm64Bytes,
          v7aBytes: utf8.encode('v7a'),
          x86Bytes: utf8.encode('x86'),
          baseUrl: 'https://api.test/fitrelay',
          fallbackUrl: _x8664GitHubUrl,
        );

        final client = MockClient((request) async {
          expect(request.url.path, '/fitrelay/v1/app/version');
          return http.Response(
            jsonEncode(manifest),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        for (final localCode in <int>[2034, 34]) {
          final service = UpdateService(
            client: client,
            baseUrl: 'https://api.test/fitrelay/',
            platform: _FakeUpdatePlatform(
              version: AppVersionInfo(
                versionName: '1.0.34',
                versionCode: localCode,
              ),
            ),
          );
          final result = await service.checkForUpdate();
          expect(result, isNotNull);
          expect(result!.hasUpdate, isTrue);
          expect(result.latest.versionCode, 2035);
          expect(result.latest.apkSha256, _sha256Hex(arm64Bytes));
          expect(
            result.latest.downloadUrl,
            'https://api.test/fitrelay/v1/app/download',
          );
          expect(result.latest.fallbackUrl, isEmpty);
        }
      },
    );

    test(
      'legacy or mismatched manifest for non-arm64 only allows official browser ABI APK',
      () async {
        final cacheDir = _createTempCacheDir();
        final arm64Bytes = utf8.encode('arm64-only-apk');
        var networkCalls = 0;

        final payloads = <Map<String, dynamic>>[
          // Legacy manifest with no artifacts field.
          <String, dynamic>{
            'version_code': 2035,
            'version_name': '1.0.35',
            'release_notes': '旧清单',
            'apk_size_bytes': arm64Bytes.length,
            'apk_sha256': _sha256Hex(arm64Bytes),
            'download_url': 'https://api.test/v1/app/download',
            'fallback_url': _arm64GitHubUrl,
          },
          // Mismatched logical build in artifact (1034 vs root 2035).
          <String, dynamic>{
            'version_code': 2035,
            'version_name': '1.0.35',
            'apk_size_bytes': arm64Bytes.length,
            'apk_sha256': _sha256Hex(arm64Bytes),
            'download_url': 'https://api.test/v1/app/download',
            'artifacts': <String, dynamic>{
              'armeabi-v7a': <String, dynamic>{
                'version_code': 1034,
                'apk_size_bytes': arm64Bytes.length,
                'apk_sha256': _sha256Hex(arm64Bytes),
                'download_url': _v7aGitHubUrl,
              },
            },
          },
          // Wrong ABI download_url in artifact (points to arm64).
          <String, dynamic>{
            'version_code': 2035,
            'version_name': '1.0.35',
            'apk_size_bytes': arm64Bytes.length,
            'apk_sha256': _sha256Hex(arm64Bytes),
            'download_url': 'https://api.test/v1/app/download',
            'artifacts': <String, dynamic>{
              'armeabi-v7a': <String, dynamic>{
                'version_code': 1035,
                'apk_size_bytes': arm64Bytes.length,
                'apk_sha256': _sha256Hex(arm64Bytes),
                'download_url': _arm64GitHubUrl,
              },
            },
          },
        ];

        for (final payload in payloads) {
          networkCalls = 0;
          final platform = _FakeUpdatePlatform(
            version: const AppVersionInfo(
              versionName: '1.0.34',
              versionCode: 1034,
            ),
            cacheDir: cacheDir.path,
          );
          final service = UpdateService(
            client: MockClient((request) async {
              networkCalls++;
              expect(request.url.path, '/v1/app/version');
              return http.Response(
                jsonEncode(payload),
                200,
                headers: {'content-type': 'application/json; charset=utf-8'},
              );
            }),
            baseUrl: 'https://api.test',
            platform: platform,
          );

          final result = await service.checkForUpdate();
          expect(result, isNotNull);
          expect(result!.hasUpdate, isTrue);
          expect(result.latest.versionCode, 1035);
          expect(result.latest.downloadUrl, isEmpty);
          expect(result.latest.fallbackUrl, _v7aGitHubUrl);
          expect(result.latest.apkSha256, isEmpty);

          // Must block auto-download without issuing any download request.
          await expectLater(
            service.downloadAndInstall(result.latest, onProgress: (_, _) {}),
            throwsException,
          );
          expect(networkCalls, 1);
          expect(platform.installCalls, isEmpty);

          // Browser fallback opens the exact official armeabi-v7a APK.
          await service.openDownloadInBrowser(result.latest.fallbackUrl);
          expect(platform.openedUrls, <String>[_v7aGitHubUrl]);
        }
      },
    );

    test(
      'checkForUpdate rejects unexpected redirect and keeps missing-sha display compat',
      () async {
        final redirectService = UpdateService(
          client: MockClient((request) async {
            expect(request.followRedirects, isFalse);
            return http.Response(
              '',
              302,
              headers: {'location': 'https://evil.example/v1/app/version'},
            );
          }),
          baseUrl: 'https://api.test',
          platform: _FakeUpdatePlatform(
            version: const AppVersionInfo(
              versionName: '1.0.34',
              versionCode: 2034,
            ),
          ),
        );
        await expectLater(
          redirectService.checkForUpdate(),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'message',
              allOf(contains('重定向'), isNot(contains('evil.example'))),
            ),
          ),
        );

        final cacheDir = _createTempCacheDir();
        final noShaService = UpdateService(
          client: MockClient((_) async {
            return http.Response(
              jsonEncode(<String, dynamic>{
                'version_code': 2035,
                'version_name': '1.0.35',
                'release_notes': '无摘要旧清单',
                'apk_size_bytes': 1024,
                'download_url': 'https://api.test/v1/app/download',
                'fallback_url': _arm64GitHubUrl,
              }),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }),
          baseUrl: 'https://api.test',
          platform: _FakeUpdatePlatform(
            version: const AppVersionInfo(
              versionName: '1.0.34',
              versionCode: 2034,
            ),
            cacheDir: cacheDir.path,
          ),
        );
        final check = await noShaService.checkForUpdate();
        expect(check!.hasUpdate, isTrue);
        await expectLater(
          noShaService.downloadAndInstall(check.latest, onProgress: (_, _) {}),
          throwsException,
        );
      },
    );
  });

  group('Download integrity, redirects, fallback, and caching', () {
    test(
      'downloads via subpath/loopback and via GitHub 302 to release-assets',
      () async {
        final cacheDir = _createTempCacheDir();
        final arm64Bytes = utf8.encode('verified-arm64-apk-contents');
        final arm64Sha = _sha256Hex(arm64Bytes);

        // 1) Isolated loopback HTTP same-origin download with subpath.
        final loopbackPlatform = _FakeUpdatePlatform(
          version: const AppVersionInfo(
            versionName: '1.0.34',
            versionCode: 2034,
          ),
          cacheDir: cacheDir.path,
        );
        final loopbackService = UpdateService(
          client: MockClient.streaming((request, _) async {
            expect(request.followRedirects, isFalse);
            expect(
              request.url.toString(),
              'http://127.0.0.1:8080/sub/v1/app/download',
            );
            return http.StreamedResponse(
              Stream<List<int>>.fromIterable(<List<int>>[
                arm64Bytes.sublist(0, 10),
                arm64Bytes.sublist(10),
              ]),
              200,
              contentLength: arm64Bytes.length,
            );
          }),
          baseUrl: 'http://127.0.0.1:8080/sub',
          platform: loopbackPlatform,
        );

        final progressEvents = <int>[];
        final res1 = await loopbackService.downloadAndInstall(
          AppUpdateRelease(
            versionCode: 2035,
            versionName: '1.0.35',
            releaseNotes: 'ok',
            apkSizeBytes: arm64Bytes.length,
            apkSha256: arm64Sha.toUpperCase(),
            downloadUrl: 'http://127.0.0.1:8080/sub/v1/app/download',
            fallbackUrl: '',
          ),
          onProgress: (received, _) => progressEvents.add(received),
        );

        expect(res1.status, UpdateInstallStatus.launched);
        expect(res1.apkPath, '${cacheDir.path}/FitRelay-2035.apk');
        expect(File(res1.apkPath).readAsBytesSync(), arm64Bytes);
        expect(progressEvents.last, arm64Bytes.length);
        expect(loopbackPlatform.installCalls.length, 1);
        expect(loopbackPlatform.installCalls.single.expectedSha256, arm64Sha);
        expect(
          cacheDir.listSync().where((e) => e.path.contains('.part')),
          isEmpty,
        );

        // 2) armeabi-v7a download via GitHub 302 to signed release-assets CDN.
        final v7aBytes = utf8.encode('verified-v7a-apk-contents');
        final v7aSha = _sha256Hex(v7aBytes);
        final signedAssetUrl =
            'https://release-assets.githubusercontent.com/github-production-release-asset-1/42'
            '?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=key%2F2026%2Fs3&X-Amz-Signature=abc123';
        final requestedUrls = <String>[];

        final v7aPlatform = _FakeUpdatePlatform(
          version: const AppVersionInfo(
            versionName: '1.0.34',
            versionCode: 1034,
          ),
          cacheDir: cacheDir.path,
        );
        final v7aService = UpdateService(
          client: MockClient.streaming((request, _) async {
            expect(request.followRedirects, isFalse);
            expect(request.headers.containsKey('authorization'), isFalse);
            expect(request.headers.containsKey('cookie'), isFalse);
            expect(request.headers.containsKey('x-api-key'), isFalse);
            requestedUrls.add(request.url.toString());

            if (request.url.toString() == _v7aGitHubUrl) {
              return http.StreamedResponse(
                const Stream<List<int>>.empty(),
                302,
                headers: {'Location': signedAssetUrl},
              );
            }
            expect(request.url.toString(), signedAssetUrl);
            return http.StreamedResponse(
              Stream<List<int>>.value(v7aBytes),
              200,
              headers: {'Content-Length': '${v7aBytes.length}'},
            );
          }),
          baseUrl: 'https://api.test',
          platform: v7aPlatform,
        );

        final res2 = await v7aService.downloadAndInstall(
          AppUpdateRelease(
            versionCode: 1035,
            versionName: '1.0.35',
            releaseNotes: 'v7a',
            apkSizeBytes: v7aBytes.length,
            apkSha256: v7aSha,
            downloadUrl: _v7aGitHubUrl,
            fallbackUrl: '',
          ),
          onProgress: (_, _) {},
        );
        expect(requestedUrls, <String>[_v7aGitHubUrl, signedAssetUrl]);
        expect(res2.apkPath, '${cacheDir.path}/FitRelay-1035.apk');
        expect(File(res2.apkPath).readAsBytesSync(), v7aBytes);
        expect(v7aPlatform.installCalls.single.expectedSha256, v7aSha);

        // 3) x86_64 download via GitHub 302 and ABI mismatch guard.
        final x86Bytes = utf8.encode('verified-x86_64-apk-contents');
        final x86Sha = _sha256Hex(x86Bytes);
        final x86Platform = _FakeUpdatePlatform(
          version: const AppVersionInfo(
            versionName: '1.0.34',
            versionCode: 4034,
          ),
          cacheDir: cacheDir.path,
        );
        final x86Service = UpdateService(
          client: MockClient.streaming((request, _) async {
            if (request.url.toString() == _x8664GitHubUrl) {
              return http.StreamedResponse(
                const Stream<List<int>>.empty(),
                302,
                headers: {'location': signedAssetUrl},
              );
            }
            return http.StreamedResponse(
              Stream<List<int>>.value(x86Bytes),
              200,
              contentLength: x86Bytes.length,
            );
          }),
          baseUrl: 'https://api.test',
          platform: x86Platform,
        );

        final res3 = await x86Service.downloadAndInstall(
          AppUpdateRelease(
            versionCode: 4035,
            versionName: '1.0.35',
            releaseNotes: 'x86_64',
            apkSizeBytes: x86Bytes.length,
            apkSha256: x86Sha,
            downloadUrl: _x8664GitHubUrl,
            fallbackUrl: '',
          ),
          onProgress: (_, _) {},
        );
        expect(res3.apkPath, '${cacheDir.path}/FitRelay-4035.apk');
        expect(File(res3.apkPath).readAsBytesSync(), x86Bytes);
        expect(x86Platform.installCalls.single.expectedSha256, x86Sha);

        // Local x86_64 device must reject an arm64 release before network I/O.
        await expectLater(
          x86Service.downloadAndInstall(
            AppUpdateRelease(
              versionCode: 2035,
              versionName: '1.0.35',
              releaseNotes: 'wrong abi',
              apkSizeBytes: arm64Bytes.length,
              apkSha256: arm64Sha,
              downloadUrl: 'https://api.test/v1/app/download',
              fallbackUrl: _arm64GitHubUrl,
            ),
            onProgress: (_, _) {},
          ),
          throwsException,
        );
      },
    );

    test(
      'rejects invalid size, truncated/oversized stream, wrong sha, and timeout without leaking URL or using stale cache',
      () async {
        final cacheDir = _createTempCacheDir();
        final validBytes = utf8.encode('expected-apk-bytes-1234');
        final validSha = _sha256Hex(validBytes);
        final staleFile = File('${cacheDir.path}/FitRelay-2035.apk')
          ..writeAsBytesSync(utf8.encode('stale-old-apk'));

        final platform = _FakeUpdatePlatform(
          version: const AppVersionInfo(
            versionName: '1.0.34',
            versionCode: 2034,
          ),
          cacheDir: cacheDir.path,
        );

        // Oversized metadata (> 256 MiB) rejected before network.
        final oversizedMetaService = UpdateService(
          client: MockClient((_) async => throw StateError('must not call')),
          baseUrl: 'https://private.internal.example',
          platform: platform,
        );
        await expectLater(
          oversizedMetaService.downloadAndInstall(
            AppUpdateRelease(
              versionCode: 2035,
              versionName: '1.0.35',
              releaseNotes: 'too big',
              apkSizeBytes: 256 * 1024 * 1024 + 1,
              apkSha256: validSha,
              downloadUrl: 'https://private.internal.example/v1/app/download',
              fallbackUrl: '',
            ),
            onProgress: (_, _) {},
          ),
          throwsException,
        );

        final failureClients = <String, http.Client>{
          'http-500': MockClient.streaming(
            (_, _) async =>
                http.StreamedResponse(const Stream<List<int>>.empty(), 500),
          ),
          'content-length-mismatch': MockClient.streaming(
            (_, _) async => http.StreamedResponse(
              Stream<List<int>>.value(validBytes),
              200,
              contentLength: validBytes.length + 1,
            ),
          ),
          'truncated': MockClient.streaming(
            (_, _) async => http.StreamedResponse(
              Stream<List<int>>.value(validBytes.sublist(0, 5)),
              200,
            ),
          ),
          'oversized-stream': MockClient.streaming(
            (_, _) async => http.StreamedResponse(
              Stream<List<int>>.fromIterable(<List<int>>[
                validBytes,
                utf8.encode('extra'),
              ]),
              200,
            ),
          ),
          'wrong-sha256': MockClient.streaming(
            (_, _) async => http.StreamedResponse(
              Stream<List<int>>.value(
                List<int>.filled(validBytes.length, 0x42),
              ),
              200,
              contentLength: validBytes.length,
            ),
          ),
          'read-timeout': MockClient.streaming((_, _) async {
            final controller = StreamController<List<int>>();
            addTearDown(controller.close);
            return http.StreamedResponse(
              controller.stream,
              200,
              contentLength: validBytes.length,
            );
          }),
          'client-exception-secret-leak': MockClient.streaming((_, _) async {
            throw http.ClientException(
              'connection reset',
              Uri.parse(
                'https://private.internal.example/v1/app/download?token=SUPER_SECRET',
              ),
            );
          }),
        };

        for (final entry in failureClients.entries) {
          final service = UpdateService(
            client: entry.value,
            baseUrl: 'https://private.internal.example',
            platform: platform,
            requestTimeout: const Duration(milliseconds: 80),
            readTimeout: const Duration(milliseconds: 80),
          );
          Object? caught;
          try {
            await service.downloadAndInstall(
              AppUpdateRelease(
                versionCode: 2035,
                versionName: '1.0.35',
                releaseNotes: entry.key,
                apkSizeBytes: validBytes.length,
                apkSha256: validSha,
                downloadUrl: 'https://private.internal.example/v1/app/download',
                fallbackUrl: '',
              ),
              onProgress: (_, _) {},
            );
          } catch (err) {
            caught = err;
          }
          expect(caught, isNotNull, reason: 'case ${entry.key} must throw');
          final message = caught.toString();
          expect(message, isNot(contains('private.internal.example')));
          expect(message, isNot(contains('SUPER_SECRET')));
          expect(platform.installCalls, isEmpty, reason: entry.key);
          expect(
            staleFile.readAsBytesSync(),
            utf8.encode('stale-old-apk'),
            reason:
                'stale cache must not be replaced on failure (${entry.key})',
          );
          expect(
            cacheDir.listSync().where((e) => e.path.contains('.part')),
            isEmpty,
            reason: 'temp files must be cleaned up (${entry.key})',
          );
        }
      },
    );

    test(
      'retries fallback on primary integrity failure and skips wrong-ABI fallback',
      () async {
        final cacheDir = _createTempCacheDir();
        final validBytes = utf8.encode('good-fallback-apk');
        final validSha = _sha256Hex(validBytes);
        final seenUrls = <String>[];

        final platform = _FakeUpdatePlatform(
          version: const AppVersionInfo(
            versionName: '1.0.34',
            versionCode: 2034,
          ),
          cacheDir: cacheDir.path,
        );
        final service = UpdateService(
          client: MockClient.streaming((request, _) async {
            seenUrls.add(request.url.toString());
            if (request.url.host == 'api.test') {
              return http.StreamedResponse(
                Stream<List<int>>.value(
                  List<int>.filled(validBytes.length, 0x00),
                ),
                200,
                contentLength: validBytes.length,
              );
            }
            return http.StreamedResponse(
              Stream<List<int>>.value(validBytes),
              200,
              contentLength: validBytes.length,
            );
          }),
          baseUrl: 'https://api.test',
          platform: platform,
        );

        final result = await service.downloadAndInstall(
          AppUpdateRelease(
            versionCode: 2035,
            versionName: '1.0.35',
            releaseNotes: 'fallback',
            apkSizeBytes: validBytes.length,
            apkSha256: validSha,
            downloadUrl: 'https://api.test/v1/app/download',
            fallbackUrl: _arm64GitHubUrl,
          ),
          onProgress: (_, _) {},
        );
        expect(seenUrls, <String>[
          'https://api.test/v1/app/download',
          _arm64GitHubUrl,
        ]);
        expect(File(result.apkPath).readAsBytesSync(), validBytes);
        expect(platform.installCalls.length, 1);

        // Wrong-ABI fallback must never be contacted.
        final wrongAbiSeen = <String>[];
        final wrongAbiService = UpdateService(
          client: MockClient.streaming((request, _) async {
            wrongAbiSeen.add(request.url.toString());
            return http.StreamedResponse(const Stream<List<int>>.empty(), 503);
          }),
          baseUrl: 'https://api.test',
          platform: platform,
        );
        await expectLater(
          wrongAbiService.downloadAndInstall(
            AppUpdateRelease(
              versionCode: 2035,
              versionName: '1.0.35',
              releaseNotes: 'wrong fallback abi',
              apkSizeBytes: validBytes.length,
              apkSha256: validSha,
              downloadUrl: 'https://api.test/v1/app/download',
              fallbackUrl: _v7aGitHubUrl,
            ),
            onProgress: (_, _) {},
          ),
          throwsException,
        );
        expect(wrongAbiSeen, <String>['https://api.test/v1/app/download']);
      },
    );

    test(
      'installCachedApk enforces valid SHA-256, file digest, and cacheDir boundary',
      () async {
        final cacheDir = _createTempCacheDir();
        final outsideDir = _createTempCacheDir();
        final bytes = utf8.encode('cached-apk-bytes');
        final digest = _sha256Hex(bytes);

        final cachedFile = File('${cacheDir.path}/FitRelay-2035.apk')
          ..writeAsBytesSync(bytes);
        final outsideFile = File('${outsideDir.path}/FitRelay-2035.apk')
          ..writeAsBytesSync(bytes);

        final platform = _FakeUpdatePlatform(
          version: const AppVersionInfo(
            versionName: '1.0.34',
            versionCode: 2034,
          ),
          cacheDir: cacheDir.path,
        );
        final service = UpdateService(
          client: MockClient((_) async => http.Response('', 200)),
          baseUrl: 'https://api.test',
          platform: platform,
        );

        await expectLater(
          service.installCachedApk(cachedFile.path, expectedSha256: ''),
          throwsException,
        );
        await expectLater(
          service.installCachedApk(cachedFile.path, expectedSha256: '0' * 64),
          throwsException,
        );
        await expectLater(
          service.installCachedApk(outsideFile.path, expectedSha256: digest),
          throwsException,
        );
        expect(platform.installCalls, isEmpty);

        final status = await service.installCachedApk(
          cachedFile.path,
          expectedSha256: digest.toUpperCase(),
        );
        expect(status, UpdateInstallStatus.launched);
        expect(platform.installCalls.length, 1);
        expect(platform.installCalls.single.expectedSha256, digest);
      },
    );
  });

  group('Cancellation and same-version concurrency', () {
    test(
      'cancelling stops without retrying fallback or launching installer',
      () async {
        final cacheDir = _createTempCacheDir();
        final bytes = utf8.encode('cancel-me-apk-payload');
        final sha = _sha256Hex(bytes);
        var cancelled = false;
        var requests = 0;

        final platform = _FakeUpdatePlatform(
          version: const AppVersionInfo(
            versionName: '1.0.34',
            versionCode: 2034,
          ),
          cacheDir: cacheDir.path,
        );
        final service = UpdateService(
          client: MockClient.streaming((request, _) async {
            requests++;
            return http.StreamedResponse(
              Stream<List<int>>.fromIterable(<List<int>>[
                bytes.sublist(0, 6),
                bytes.sublist(6),
              ]),
              200,
              contentLength: bytes.length,
            );
          }),
          baseUrl: 'https://api.test',
          platform: platform,
        );

        await expectLater(
          service.downloadAndInstall(
            AppUpdateRelease(
              versionCode: 2035,
              versionName: '1.0.35',
              releaseNotes: 'cancel',
              apkSizeBytes: bytes.length,
              apkSha256: sha,
              downloadUrl: 'https://api.test/v1/app/download',
              fallbackUrl: _arm64GitHubUrl,
            ),
            onProgress: (received, _) {
              if (received > 0) cancelled = true;
            },
            isCancelled: () => cancelled,
          ),
          throwsException,
        );
        expect(requests, 1);
        expect(platform.installCalls, isEmpty);
        expect(cacheDir.listSync(), isEmpty);
      },
    );

    test(
      'concurrent same-version jobs do not overwrite each other or launch cancelled job',
      () async {
        final cacheDir = _createTempCacheDir();
        final bytes = utf8.encode('concurrent-verified-apk-data');
        final sha = _sha256Hex(bytes);
        final firstController = StreamController<List<int>>();
        final firstChunkDelivered = Completer<void>();
        var callCount = 0;
        var cancelFirst = false;

        final platform = _FakeUpdatePlatform(
          version: const AppVersionInfo(
            versionName: '1.0.34',
            versionCode: 2034,
          ),
          cacheDir: cacheDir.path,
        );
        final service = UpdateService(
          client: MockClient.streaming((_, _) async {
            callCount++;
            if (callCount == 1) {
              return http.StreamedResponse(
                firstController.stream,
                200,
                contentLength: bytes.length,
              );
            }
            return http.StreamedResponse(
              Stream<List<int>>.value(bytes),
              200,
              contentLength: bytes.length,
            );
          }),
          baseUrl: 'https://api.test',
          platform: platform,
        );

        final release = AppUpdateRelease(
          versionCode: 2035,
          versionName: '1.0.35',
          releaseNotes: 'concurrent',
          apkSizeBytes: bytes.length,
          apkSha256: sha,
          downloadUrl: 'https://api.test/v1/app/download',
          fallbackUrl: '',
        );

        final firstFuture = service.downloadAndInstall(
          release,
          onProgress: (received, _) {
            if (received > 0 && !firstChunkDelivered.isCompleted) {
              firstChunkDelivered.complete();
            }
          },
          isCancelled: () => cancelFirst,
        );

        firstController.add(bytes.sublist(0, 8));
        await firstChunkDelivered.future;

        // Attach matcher before triggering cancellation to avoid unhandled async errors.
        final firstExpectation = expectLater(firstFuture, throwsException);

        // User cancels first job and immediately restarts same version.
        cancelFirst = true;
        final secondResult = await service.downloadAndInstall(
          release,
          onProgress: (_, _) {},
        );

        // First stream finishes later; it must abort and not clobber or install.
        firstController.add(bytes.sublist(8));
        await firstController.close();
        await firstExpectation;

        expect(secondResult.apkPath, '${cacheDir.path}/FitRelay-2035.apk');
        expect(File(secondResult.apkPath).readAsBytesSync(), bytes);
        expect(platform.installCalls.length, 1);
        expect(
          cacheDir.listSync().where((e) => e.path.contains('.part')),
          isEmpty,
        );
      },
    );
  });

  group('URL allowlist and redirect safety', () {
    test('openDownloadInBrowser enforces strict allowlist', () async {
      final platform = _FakeUpdatePlatform(
        version: const AppVersionInfo(versionName: '1.0.34', versionCode: 2034),
      );
      final service = UpdateService(
        client: MockClient((_) async => http.Response('', 200)),
        baseUrl: 'https://api.test/app/',
        platform: platform,
      );

      final allowed = <String>[
        'https://api.test/app/v1/app/download',
        _arm64GitHubUrl,
        _v7aGitHubUrl,
        _x8664GitHubUrl,
      ];
      for (final url in allowed) {
        await service.openDownloadInBrowser(url);
      }
      expect(platform.openedUrls, allowed);

      final rejected = <String>[
        'https://user:pass@api.test/app/v1/app/download',
        'https://@api.test/app/v1/app/download',
        'https://api.test/app/v1/app/download#frag',
        'http://api.test/app/v1/app/download',
        'http://127.0.0.1:8080/app/v1/app/download',
        'https://api.test/v1/app/download',
        'https://evil.example/v1/app/download',
        'https://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-universal.apk',
        'http://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-latest.apk',
        'file:///sdcard/Download/evil.apk',
        'javascript:alert(1)',
        'https://api.test/app/v1/app/../app/download',
      ];
      for (final url in rejected) {
        await expectLater(
          service.openDownloadInBrowser(url),
          throwsException,
          reason: 'must reject $url',
        );
      }
      expect(platform.openedUrls.length, allowed.length);
    });

    test('blocks unsafe redirect targets and excessive redirect hops', () async {
      final cacheDir = _createTempCacheDir();
      final bytes = utf8.encode('redirect-test-apk');
      final sha = _sha256Hex(bytes);

      final platform = _FakeUpdatePlatform(
        version: const AppVersionInfo(versionName: '1.0.34', versionCode: 2034),
        cacheDir: cacheDir.path,
      );

      final badRedirectTargets = <String>[
        'http://release-assets.githubusercontent.com/asset/1?sig=1',
        'https://evil.example/FitRelay-latest.apk',
        'https://raw.githubusercontent.com/Jax-Rene/FitRelay/main/app.apk',
        'https://release-assets.githubusercontent.com.evil.com/asset/1',
        'https://user:pass@release-assets.githubusercontent.com/asset/1',
        'https://release-assets.githubusercontent.com/asset/1#frag',
        _x8664GitHubUrl,
        'http://127.0.0.1:8080/v1/app/download',
      ];

      for (final target in badRedirectTargets) {
        final service = UpdateService(
          client: MockClient.streaming((request, _) async {
            if (request.url.toString() == _arm64GitHubUrl) {
              return http.StreamedResponse(
                const Stream<List<int>>.empty(),
                302,
                headers: {'location': target},
              );
            }
            fail('must not follow untrusted redirect to $target');
          }),
          baseUrl: 'http://127.0.0.1:8080',
          platform: platform,
        );

        await expectLater(
          service.downloadAndInstall(
            AppUpdateRelease(
              versionCode: 2035,
              versionName: '1.0.35',
              releaseNotes: 'bad redirect',
              apkSizeBytes: bytes.length,
              apkSha256: sha,
              downloadUrl: _arm64GitHubUrl,
              fallbackUrl: '',
            ),
            onProgress: (_, _) {},
          ),
          throwsException,
          reason: 'must reject redirect to $target',
        );
      }

      // Redirect loop exceeding max hops (3) must fail cleanly.
      var hops = 0;
      final loopService = UpdateService(
        client: MockClient.streaming((request, _) async {
          hops++;
          return http.StreamedResponse(
            const Stream<List<int>>.empty(),
            302,
            headers: {
              'location':
                  'https://release-assets.githubusercontent.com/hop/$hops?sig=1',
            },
          );
        }),
        baseUrl: 'https://api.test',
        platform: platform,
      );
      await expectLater(
        loopService.downloadAndInstall(
          AppUpdateRelease(
            versionCode: 2035,
            versionName: '1.0.35',
            releaseNotes: 'loop',
            apkSizeBytes: bytes.length,
            apkSha256: sha,
            downloadUrl: _arm64GitHubUrl,
            fallbackUrl: '',
          ),
          onProgress: (_, _) {},
        ),
        throwsException,
      );
      expect(hops, 4);
      expect(platform.installCalls, isEmpty);
    });
  });

  group('Integrity classification, browser-only metadata, and transfer stage', () {
    test(
      'classifies platform and downloader integrity failures as UpdateIntegrityException while preserving HTTP 502',
      () async {
        final cacheDir = _createTempCacheDir();
        final validBytes = utf8.encode('verified-apk-for-native-check');
        final validSha = _sha256Hex(validBytes);
        final cachedFile = File('${cacheDir.path}/FitRelay-2035.apk')
          ..writeAsBytesSync(validBytes);

        // Native integrity codes must map to typed UpdateIntegrityException without leaking raw details.
        for (final code in <String>[
          'SIGNATURE_MISMATCH',
          'PACKAGE_MISMATCH',
          'VERSION_INVALID',
          'CHECKSUM_MISMATCH',
        ]) {
          final platform = _FakeUpdatePlatform(
            version: const AppVersionInfo(
              versionName: '1.0.34',
              versionCode: 2034,
            ),
            cacheDir: cacheDir.path,
            onInstallApk: (_, _) async {
              throw PlatformException(
                code: code,
                message: 'raw /data/local/tmp/evil.apk https://evil.example',
              );
            },
          );
          final service = UpdateService(
            client: MockClient.streaming(
              (_, _) async => http.StreamedResponse(
                Stream<List<int>>.value(validBytes),
                200,
                contentLength: validBytes.length,
              ),
            ),
            baseUrl: 'https://api.test',
            platform: platform,
          );

          await expectLater(
            service.downloadAndInstall(
              AppUpdateRelease(
                versionCode: 2035,
                versionName: '1.0.35',
                releaseNotes: code,
                apkSizeBytes: validBytes.length,
                apkSha256: validSha,
                downloadUrl: 'https://api.test/v1/app/download',
                fallbackUrl: '',
              ),
              onProgress: (_, _) {},
            ),
            throwsA(
              isA<UpdateIntegrityException>()
                  .having((e) => e.code, 'code', code)
                  .having(
                    (e) => e.message,
                    'message',
                    allOf(
                      isNot(contains('浏览器')),
                      isNot(contains('/data/')),
                      isNot(contains('evil.example')),
                    ),
                  ),
            ),
          );

          await expectLater(
            service.installCachedApk(cachedFile.path, expectedSha256: validSha),
            throwsA(
              isA<UpdateIntegrityException>().having(
                (e) => e.code,
                'code',
                code,
              ),
            ),
          );
        }

        // Non-integrity platform error (e.g. permission settings failure) stays PlatformException.
        final permPlatform = _FakeUpdatePlatform(
          version: const AppVersionInfo(
            versionName: '1.0.34',
            versionCode: 2034,
          ),
          cacheDir: cacheDir.path,
          onInstallApk: (_, _) async {
            throw PlatformException(
              code: 'PERMISSION_SETTINGS_FAILED',
              message: '无法打开安装权限设置',
            );
          },
        );
        final permService = UpdateService(
          client: MockClient((_) async => http.Response('', 200)),
          baseUrl: 'https://api.test',
          platform: permPlatform,
        );
        await expectLater(
          permService.installCachedApk(
            cachedFile.path,
            expectedSha256: validSha,
          ),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'PERMISSION_SETTINGS_FAILED',
            ),
          ),
        );

        // Primary integrity failure + fallback HTTP 502 must still surface UpdateIntegrityException.
        final mixedService = UpdateService(
          client: MockClient.streaming((request, _) async {
            if (request.url.host == 'api.test') {
              return http.StreamedResponse(
                Stream<List<int>>.value(
                  List<int>.filled(validBytes.length, 0x11),
                ),
                200,
                contentLength: validBytes.length,
              );
            }
            return http.StreamedResponse(const Stream<List<int>>.empty(), 502);
          }),
          baseUrl: 'https://api.test',
          platform: _FakeUpdatePlatform(
            version: const AppVersionInfo(
              versionName: '1.0.34',
              versionCode: 2034,
            ),
            cacheDir: cacheDir.path,
          ),
        );
        await expectLater(
          mixedService.downloadAndInstall(
            AppUpdateRelease(
              versionCode: 2035,
              versionName: '1.0.35',
              releaseNotes: 'mixed',
              apkSizeBytes: validBytes.length,
              apkSha256: validSha,
              downloadUrl: 'https://api.test/v1/app/download',
              fallbackUrl: _arm64GitHubUrl,
            ),
            onProgress: (_, _) {},
          ),
          throwsA(
            isA<UpdateIntegrityException>().having(
              (e) => e.message,
              'message',
              isNot(contains('浏览器')),
            ),
          ),
        );

        // Plain HTTP 502 without integrity failure stays a non-integrity Exception.
        final http502Service = UpdateService(
          client: MockClient.streaming(
            (_, _) async =>
                http.StreamedResponse(const Stream<List<int>>.empty(), 502),
          ),
          baseUrl: 'https://api.test',
          platform: _FakeUpdatePlatform(
            version: const AppVersionInfo(
              versionName: '1.0.34',
              versionCode: 2034,
            ),
            cacheDir: cacheDir.path,
          ),
        );
        await expectLater(
          http502Service.downloadAndInstall(
            AppUpdateRelease(
              versionCode: 2035,
              versionName: '1.0.35',
              releaseNotes: '502',
              apkSizeBytes: validBytes.length,
              apkSha256: validSha,
              downloadUrl: 'https://api.test/v1/app/download',
              fallbackUrl: '',
            ),
            onProgress: (_, _) {},
          ),
          throwsA(
            allOf(
              isA<Exception>(),
              isNot(isA<UpdateIntegrityException>()),
              predicate<Object>((e) => e.toString().contains('HTTP 502')),
            ),
          ),
        );
      },
    );

    test(
      'marks legacy non-arm64 manifest as browser-only without fabricated size',
      () async {
        final arm64Bytes = utf8.encode('arm64-only');
        final legacyPayload = <String, dynamic>{
          'version_code': 2035,
          'version_name': '1.0.35',
          'release_notes': '旧清单',
          'apk_size_bytes': arm64Bytes.length,
          'apk_sha256': _sha256Hex(arm64Bytes),
          'download_url': 'https://api.test/v1/app/download',
          'fallback_url': _arm64GitHubUrl,
        };

        final v7aService = UpdateService(
          client: MockClient(
            (_) async => http.Response(
              jsonEncode(legacyPayload),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            ),
          ),
          baseUrl: 'https://api.test',
          platform: _FakeUpdatePlatform(
            version: const AppVersionInfo(
              versionName: '1.0.34',
              versionCode: 1034,
            ),
          ),
        );
        final v7aResult = await v7aService.checkForUpdate();
        expect(v7aResult, isNotNull);
        expect(v7aResult!.latest.isBrowserDownloadOnly, isTrue);
        expect(v7aResult.latest.formattedSize, isEmpty);
        expect(v7aResult.latest.fallbackUrl, _v7aGitHubUrl);

        final arm64Service = UpdateService(
          client: MockClient(
            (_) async => http.Response(
              jsonEncode(legacyPayload),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            ),
          ),
          baseUrl: 'https://api.test',
          platform: _FakeUpdatePlatform(
            version: const AppVersionInfo(
              versionName: '1.0.34',
              versionCode: 2034,
            ),
          ),
        );
        final arm64Result = await arm64Service.checkForUpdate();
        expect(arm64Result, isNotNull);
        expect(arm64Result!.latest.isBrowserDownloadOnly, isFalse);
        expect(arm64Result.latest.formattedSize, isNotEmpty);
      },
    );

    test(
      'Only signals install once after a verified fallback, just before platform handoff',
      () async {
        final cacheDir = _createTempCacheDir();
        final validBytes = utf8.encode('good-fallback-stage-apk');
        final validSha = _sha256Hex(validBytes);
        final events = <String>[];
        final platform = _FakeUpdatePlatform(
          version: const AppVersionInfo(
            versionName: '1.0.34',
            versionCode: 2034,
          ),
          cacheDir: cacheDir.path,
          onInstallApk: (_, _) {
            events.add('platform');
            return Future.value(UpdateInstallStatus.launched);
          },
        );
        final service = UpdateService(
          client: MockClient.streaming((request, _) async {
            events.add(request.url.host);
            if (request.url.host == 'api.test') {
              return http.StreamedResponse(
                Stream<List<int>>.value(
                  List<int>.filled(validBytes.length, 0x00),
                ),
                200,
                contentLength: validBytes.length,
              );
            }
            return http.StreamedResponse(
              Stream<List<int>>.value(validBytes),
              200,
              contentLength: validBytes.length,
            );
          }),
          baseUrl: 'https://api.test',
          platform: platform,
        );
        await service.downloadAndInstall(
          AppUpdateRelease(
            versionCode: 2035,
            versionName: '1.0.35',
            releaseNotes: 'stage',
            apkSizeBytes: validBytes.length,
            apkSha256: validSha,
            downloadUrl: 'https://api.test/v1/app/download',
            fallbackUrl: _arm64GitHubUrl,
          ),
          onProgress: (_, _) {},
          onInstallStarted: () => events.add('handoff'),
        );
        expect(events, ['api.test', 'github.com', 'handoff', 'platform']);
      },
    );
  });
}
