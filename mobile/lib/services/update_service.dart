import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';

/// Flutter's `--split-per-abi` Gradle plugin overrides Android `versionCode` to
/// `abiVersionCode * 1000 + buildNumber` (1xxx armeabi-v7a, 2xxx arm64-v8a,
/// 4xxx x86_64). Extract the logical build number so comparisons and labels
/// stay consistent across ABIs and raw build numbers.
int effectiveBuildNumber(int versionCode) =>
    versionCode >= 1000 && versionCode < 5000 ? versionCode % 1000 : versionCode;

class AppVersionInfo {
  const AppVersionInfo({required this.versionName, required this.versionCode});

  final String versionName;
  final int versionCode;

  String get displayLabel =>
      'v$versionName (Build ${effectiveBuildNumber(versionCode)})';
}

class AppUpdateRelease {
  const AppUpdateRelease({
    required this.versionCode,
    required this.versionName,
    this.commit = '',
    this.publishedAt = '',
    required this.releaseNotes,
    required this.apkSizeBytes,
    this.apkSha256 = '',
    required this.downloadUrl,
    required this.fallbackUrl,
  });

  final int versionCode;
  final String versionName;
  final String commit;
  final String publishedAt;
  final String releaseNotes;
  final int apkSizeBytes;
  final String apkSha256;
  final String downloadUrl;
  final String fallbackUrl;

  factory AppUpdateRelease.fromJson(Map<String, dynamic> json) =>
      AppUpdateRelease(
        versionCode: (json['version_code'] as num?)?.toInt() ?? 0,
        versionName: (json['version_name'] as String?)?.trim() ?? '1.0.0',
        commit: (json['commit'] as String?)?.trim() ?? '',
        publishedAt: (json['published_at'] as String?)?.trim() ?? '',
        releaseNotes:
            (json['release_notes'] as String?)?.trim().isNotEmpty == true
            ? (json['release_notes'] as String).trim()
            : '日常体验优化与问题修复。',
        apkSizeBytes: (json['apk_size_bytes'] as num?)?.toInt() ?? 0,
        apkSha256: (json['apk_sha256'] as String?)?.trim() ?? '',
        downloadUrl: (json['download_url'] as String?)?.trim() ?? '',
        fallbackUrl: (json['fallback_url'] as String?)?.trim() ?? '',
      );

  String get formattedSize {
    if (apkSizeBytes <= 0) return '约 36 MB';
    return '${(apkSizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  /// User-facing release notes that hide raw git commit prefixes like
  /// `feat(mobile): ...` or `fix: ...`.
  String get userFacingNotes {
    final trimmed = releaseNotes.trim();
    if (trimmed.isEmpty) return '体验细节优化与稳定性提升。';
    final looksLikeGitCommit = RegExp(
      r'^(feat|fix|chore|refactor|perf|ci|docs|style|test)(\([^)]+\))?:\s*',
      caseSensitive: false,
    ).hasMatch(trimmed);
    if (!looksLikeGitCommit) return trimmed;
    final stripped = trimmed.replaceFirst(
      RegExp(
        r'^(feat|fix|chore|refactor|perf|ci|docs|style|test)(\([^)]+\))?:\s*',
        caseSensitive: false,
      ),
      '',
    );
    final hasChinese = RegExp(r'[\u4e00-\u9fff]').hasMatch(stripped);
    return hasChinese ? stripped : '全新训练交互体验优化与稳定性提升。';
  }
}

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.current,
    required this.latest,
    required this.hasUpdate,
  });

  final AppVersionInfo current;
  final AppUpdateRelease latest;
  final bool hasUpdate;
}

enum UpdateInstallStatus { launched, permissionRequired }

class UpdateInstallResult {
  const UpdateInstallResult({required this.status, required this.apkPath});

  final UpdateInstallStatus status;
  final String apkPath;
}

abstract interface class UpdatePlatform {
  Future<AppVersionInfo?> getAppVersion();
  Future<String?> getUpdateCacheDir();
  Future<bool> canInstallPackages();
  Future<UpdateInstallStatus> installApk(
    String path, {
    String expectedSha256 = '',
  });
  Future<void> openExternalUrl(String url);
}

class MethodChannelUpdatePlatform implements UpdatePlatform {
  const MethodChannelUpdatePlatform();

  static const _channel = MethodChannel('ai.suilian.suilian_ai/update');

  @override
  Future<AppVersionInfo?> getAppVersion() async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'getAppVersion',
      );
      if (result == null) return null;
      return AppVersionInfo(
        versionName: (result['version_name'] as String?)?.trim() ?? '1.0.0',
        versionCode: (result['version_code'] as num?)?.toInt() ?? 1,
      );
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<String?> getUpdateCacheDir() async {
    try {
      return await _channel.invokeMethod<String>('getUpdateCacheDir');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<bool> canInstallPackages() async {
    try {
      return await _channel.invokeMethod<bool>('canInstallPackages') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<UpdateInstallStatus> installApk(
    String path, {
    String expectedSha256 = '',
  }) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      'installApk',
      {'path': path, 'expected_sha256': expectedSha256},
    );
    final status = (result?['status'] as String?) ?? 'launched';
    return status == 'permission_required'
        ? UpdateInstallStatus.permissionRequired
        : UpdateInstallStatus.launched;
  }

  @override
  Future<void> openExternalUrl(String url) async {
    await _channel.invokeMethod<bool>('openExternalUrl', {'url': url});
  }
}

class UpdateService {
  UpdateService({
    http.Client? client,
    String? baseUrl,
    UpdatePlatform? platform,
  }) : _client = client ?? http.Client(),
       baseUrl =
           baseUrl ??
           const String.fromEnvironment(
             'API_BASE_URL',
             defaultValue: ApiClient.productionBaseUrl,
           ),
       _platform = platform ?? const MethodChannelUpdatePlatform();

  static const _skippedKey = 'skipped_update_version_code';

  final http.Client _client;
  final String baseUrl;
  final UpdatePlatform _platform;

  Future<AppVersionInfo?> currentVersion() => _platform.getAppVersion();

  Future<bool> canInstallPackages() => _platform.canInstallPackages();

  Future<UpdateCheckResult?> checkForUpdate({
    bool ignoreSkipped = false,
  }) async {
    final local = await _platform.getAppVersion();
    if (local == null) return null;

    final response = await _client
        .get(Uri.parse('$baseUrl/v1/app/version'))
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw Exception('检查更新失败（HTTP ${response.statusCode}）');
    }
    final payload = jsonDecode(response.body) as Map<String, dynamic>;
    final latest = AppUpdateRelease.fromJson(payload);

    final isNewer =
        effectiveBuildNumber(latest.versionCode) >
        effectiveBuildNumber(local.versionCode);
    if (!isNewer) {
      unawaited(_cleanupCachedApks());
      return UpdateCheckResult(current: local, latest: latest, hasUpdate: false);
    }

    if (!ignoreSkipped) {
      final prefs = await SharedPreferences.getInstance();
      final skipped = prefs.getInt(_skippedKey);
      if (skipped != null &&
          effectiveBuildNumber(skipped) ==
              effectiveBuildNumber(latest.versionCode)) {
        return UpdateCheckResult(
          current: local,
          latest: latest,
          hasUpdate: false,
        );
      }
    }

    return UpdateCheckResult(current: local, latest: latest, hasUpdate: true);
  }

  Future<void> skipVersion(int versionCode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_skippedKey, versionCode);
  }

  Future<UpdateInstallResult> downloadAndInstall(
    AppUpdateRelease release, {
    required void Function(int received, int total) onProgress,
    bool Function()? isCancelled,
  }) async {
    final cacheDir = await _platform.getUpdateCacheDir();
    if (cacheDir == null || cacheDir.isEmpty) {
      throw Exception('无法访问更新缓存目录，请改用浏览器下载。');
    }
    final targetPath = '$cacheDir/FitRelay-${release.versionCode}.apk';
    final urls = <String>[
      if (release.downloadUrl.isNotEmpty) release.downloadUrl,
      if (release.fallbackUrl.isNotEmpty &&
          release.fallbackUrl != release.downloadUrl)
        release.fallbackUrl,
    ];
    if (urls.isEmpty) {
      throw Exception('没有可用的下载地址。');
    }

    Object? lastError;
    var downloaded = false;
    for (final url in urls) {
      final file = File('$targetPath.part');
      try {
        await _downloadToFile(
          url,
          file,
          expectedTotal: release.apkSizeBytes,
          onProgress: onProgress,
          isCancelled: isCancelled,
        );
        if (isCancelled?.call() == true) {
          if (await file.exists()) await file.delete();
          throw const _DownloadCancelledException();
        }
        final finalFile = File(targetPath);
        if (await finalFile.exists()) await finalFile.delete();
        await file.rename(targetPath);
        downloaded = true;
        break;
      } on _DownloadCancelledException {
        rethrow;
      } catch (error) {
        lastError = error;
        if (await file.exists()) {
          try {
            await file.delete();
          } catch (_) {}
        }
      }
    }
    if (!downloaded) {
      throw Exception('下载失败：${lastError ?? '网络异常'}');
    }

    final status = await _platform.installApk(
      targetPath,
      expectedSha256: release.apkSha256,
    );
    return UpdateInstallResult(status: status, apkPath: targetPath);
  }

  Future<UpdateInstallStatus> installCachedApk(
    String path, {
    String expectedSha256 = '',
  }) => _platform.installApk(path, expectedSha256: expectedSha256);

  Future<void> openDownloadInBrowser(String url) =>
      _platform.openExternalUrl(url);

  Future<void> _downloadToFile(
    String url,
    File target, {
    required int expectedTotal,
    required void Function(int received, int total) onProgress,
    bool Function()? isCancelled,
  }) async {
    final request = http.Request('GET', Uri.parse(url));
    final streamed = await _client
        .send(request)
        .timeout(const Duration(seconds: 20));
    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      throw Exception('HTTP ${streamed.statusCode}');
    }
    final total = (streamed.contentLength ?? 0) > 0
        ? streamed.contentLength!
        : expectedTotal;
    final sink = target.openWrite();
    var received = 0;
    try {
      await for (final chunk in streamed.stream) {
        if (isCancelled?.call() == true) {
          throw const _DownloadCancelledException();
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  Future<void> _cleanupCachedApks() async {
    try {
      final cacheDir = await _platform.getUpdateCacheDir();
      if (cacheDir == null || cacheDir.isEmpty) return;
      final dir = Directory(cacheDir);
      if (!await dir.exists()) return;
      await for (final entity in dir.list()) {
        if (entity is File &&
            (entity.path.endsWith('.apk') ||
                entity.path.endsWith('.apk.part'))) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
}

class _DownloadCancelledException implements Exception {
  const _DownloadCancelledException();

  @override
  String toString() => '已取消下载';
}
