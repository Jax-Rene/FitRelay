import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';

/// Flutter's `--split-per-abi` Gradle plugin overrides Android `versionCode` to
/// `abiVersionCode * 1000 + buildNumber` (1xxx armeabi-v7a, 2xxx arm64-v8a,
/// 4xxx x86_64). Extract the logical build number so comparisons and labels
/// stay consistent across ABIs and raw build numbers.
int effectiveBuildNumber(int versionCode) =>
    versionCode >= 1000 && versionCode < 5000
    ? versionCode % 1000
    : versionCode;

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

  /// True when this release can only be downloaded via a browser link
  /// (e.g. legacy manifest for non-arm64 ABIs without verified in-app metadata).
  bool get isBrowserDownloadOnly =>
      downloadUrl.trim().isEmpty &&
      fallbackUrl.trim().isNotEmpty &&
      apkSizeBytes <= 0 &&
      apkSha256.trim().isEmpty;

  String get formattedSize {
    if (apkSizeBytes <= 0) return '';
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

/// Integrity, signature, metadata, or URL trust violation that must not offer
/// a browser bypass fallback.
class UpdateIntegrityException implements Exception {
  const UpdateIntegrityException(this.message, {this.code});

  final String message;
  final String? code;

  static const Set<String> platformErrorCodes = <String>{
    'SIGNATURE_MISMATCH',
    'PACKAGE_MISMATCH',
    'VERSION_INVALID',
    'CHECKSUM_MISMATCH',
    'INVALID_CHECKSUM',
    'INVALID_APK',
    'APK_TOO_LARGE',
  };

  static UpdateIntegrityException? fromPlatformException(
    PlatformException error,
  ) {
    final normalizedCode = error.code.trim().toUpperCase();
    if (!platformErrorCodes.contains(normalizedCode)) return null;
    return UpdateIntegrityException(
      _messageForPlatformCode(normalizedCode),
      code: normalizedCode,
    );
  }

  static String _messageForPlatformCode(String code) => switch (code) {
    'SIGNATURE_MISMATCH' => '安装包签名校验失败，已阻止安装。',
    'PACKAGE_MISMATCH' => '安装包与当前应用不匹配，已阻止安装。',
    'VERSION_INVALID' => '安装包版本无效或架构不匹配，已阻止安装。',
    'CHECKSUM_MISMATCH' => '安装包完整性校验失败，已阻止安装。',
    'INVALID_CHECKSUM' => '安装包校验信息无效，已阻止安装。',
    'APK_TOO_LARGE' => '安装包体积异常，已阻止安装。',
    _ => '安装包文件异常或已损坏，已阻止安装。',
  };

  @override
  String toString() => message;
}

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

enum _ApkAbi {
  armeabiV7a(
    key: 'armeabi-v7a',
    versionCodePrefix: 1,
    apkFileName: 'FitRelay-armeabi-v7a.apk',
  ),
  arm64V8a(
    key: 'arm64-v8a',
    versionCodePrefix: 2,
    apkFileName: 'FitRelay-latest.apk',
  ),
  x8664(
    key: 'x86_64',
    versionCodePrefix: 4,
    apkFileName: 'FitRelay-x86_64.apk',
  );

  const _ApkAbi({
    required this.key,
    required this.versionCodePrefix,
    required this.apkFileName,
  });

  final String key;
  final int versionCodePrefix;
  final String apkFileName;

  static const _gitHubReleasePathPrefix =
      '/Jax-Rene/FitRelay/releases/download/latest-dev/';

  String get officialGitHubPath => '$_gitHubReleasePathPrefix$apkFileName';

  String get officialGitHubUrl => 'https://github.com$officialGitHubPath';

  bool matchesVersionCode(int versionCode) =>
      versionCode >= versionCodePrefix * 1000 &&
      versionCode < (versionCodePrefix + 1) * 1000;

  int? versionCodeForBuild(int logicalBuild) =>
      logicalBuild > 0 && logicalBuild < 1000
      ? versionCodePrefix * 1000 + logicalBuild
      : null;

  static _ApkAbi? fromKey(String? key) {
    if (key == null) return null;
    for (final abi in _ApkAbi.values) {
      if (abi.key == key) return abi;
    }
    return null;
  }
}

class UpdateService {
  UpdateService({
    http.Client? client,
    String? baseUrl,
    UpdatePlatform? platform,
    this.requestTimeout = const Duration(seconds: 20),
    this.readTimeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client(),
       baseUrl =
           baseUrl ??
           const String.fromEnvironment(
             'API_BASE_URL',
             defaultValue: ApiClient.productionBaseUrl,
           ),
       _platform = platform ?? const MethodChannelUpdatePlatform();

  static const _skippedKey = 'skipped_update_version_code';
  static const _maxApkBytes = 256 * 1024 * 1024;
  static const _maxManifestBytes = 1024 * 1024;
  static const _maxRedirects = 3;
  static const _redirectStatusCodes = <int>{301, 302, 303, 307, 308};
  static const _gitHubHost = 'github.com';
  static const _gitHubReleaseAssetHost = 'release-assets.githubusercontent.com';
  static final _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');
  static final _forbiddenRawUrlChars = RegExp(r'[\x00-\x20\x7f\\]');

  final http.Client _client;
  final String baseUrl;
  final UpdatePlatform _platform;
  final Duration requestTimeout;
  final Duration readTimeout;

  // Home and account can each own a service but share one private APK cache.
  static int _nextJobToken = 0;
  static final Map<int, int> _activeJobTokens = <int, int>{};
  static final Set<String> _activeTempPaths = <String>{};

  Future<AppVersionInfo?> currentVersion() => _platform.getAppVersion();

  Future<bool> canInstallPackages() => _platform.canInstallPackages();

  Future<UpdateCheckResult?> checkForUpdate({
    bool ignoreSkipped = false,
  }) async {
    final local = await _platform.getAppVersion();
    if (local == null) return null;

    final baseUri = _tryParseValidBaseUrl(baseUrl);
    if (baseUri == null) {
      throw Exception('检查更新失败（服务地址配置无效）');
    }
    final versionUri = _buildBaseEndpointUri(baseUri, '/v1/app/version');
    final versionTimeout = requestTimeout < const Duration(seconds: 10)
        ? requestTimeout
        : const Duration(seconds: 10);

    final http.StreamedResponse streamed;
    try {
      final request = http.Request('GET', versionUri)
        ..followRedirects = false
        ..maxRedirects = 0;
      streamed = await _client.send(request).timeout(versionTimeout);
    } on TimeoutException {
      throw Exception('检查更新超时，请稍后重试。');
    } catch (_) {
      throw Exception('检查更新失败，请检查网络连接。');
    }

    if (_redirectStatusCodes.contains(streamed.statusCode)) {
      await _abortStream(streamed.stream);
      throw Exception('检查更新失败（服务端发生意外重定向）');
    }
    if (streamed.statusCode != 200) {
      await _abortStream(streamed.stream);
      throw Exception('检查更新失败（HTTP ${streamed.statusCode}）');
    }

    final Map<String, dynamic> payload;
    try {
      final bodyBytes = await _readBoundedBytes(
        streamed.stream,
        maxBytes: _maxManifestBytes,
        timeout: readTimeout < const Duration(seconds: 10)
            ? readTimeout
            : const Duration(seconds: 10),
      );
      final decoded = jsonDecode(utf8.decode(bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('Manifest root is not a JSON object.');
      }
      payload = decoded;
    } on UpdateIntegrityException {
      throw Exception('检查更新失败（版本信息异常）');
    } on TimeoutException {
      throw Exception('检查更新超时，请稍后重试。');
    } on FormatException {
      throw Exception('检查更新失败（版本信息格式无效）');
    } catch (_) {
      throw Exception('检查更新失败，请稍后重试。');
    }

    final latest = _resolveReleaseForLocal(payload, local.versionCode);

    final isNewer =
        effectiveBuildNumber(latest.versionCode) >
        effectiveBuildNumber(local.versionCode);
    if (!isNewer) {
      unawaited(_cleanupCachedApks());
      return UpdateCheckResult(
        current: local,
        latest: latest,
        hasUpdate: false,
      );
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
    void Function()? onInstallStarted,
  }) async {
    if (release.versionCode <= 0) {
      throw const UpdateIntegrityException('安装包版本信息无效，无法继续更新。');
    }
    final expectedSha256 = _normalizeSha256(release.apkSha256);
    if (expectedSha256 == null) {
      throw const UpdateIntegrityException('安装包缺少有效的校验摘要，已阻止安装。');
    }
    if (release.apkSizeBytes <= 0 || release.apkSizeBytes > _maxApkBytes) {
      throw const UpdateIntegrityException('安装包大小信息无效，无法继续更新。');
    }

    final local = await _platform.getAppVersion();
    final releaseAbi = _nonArm64AbiForVersionCode(release.versionCode);
    if (local != null) {
      final localAbi = _nonArm64AbiForVersionCode(local.versionCode);
      if (localAbi != releaseAbi) {
        throw const UpdateIntegrityException('安装包架构与当前应用不匹配，已阻止安装。');
      }
    }
    final targetAbi = releaseAbi ?? _ApkAbi.arm64V8a;

    final cacheDir = await _platform.getUpdateCacheDir();
    if (cacheDir == null || cacheDir.isEmpty) {
      throw Exception('无法访问更新缓存目录，请改用浏览器下载。');
    }

    final candidateUris = <Uri>[];
    final seenUrls = <String>{};
    for (final rawUrl in <String>[release.downloadUrl, release.fallbackUrl]) {
      if (rawUrl.trim().isEmpty) continue;
      final validated = _validateAllowedDownloadUrl(
        rawUrl,
        targetAbi: targetAbi,
      );
      if (validated == null) continue;
      final normalized = validated.toString();
      if (seenUrls.add(normalized)) {
        candidateUris.add(validated);
      }
    }
    if (candidateUris.isEmpty) {
      throw const UpdateIntegrityException('没有可用的安全下载地址，已阻止更新。');
    }

    final targetPath = '$cacheDir/FitRelay-${release.versionCode}.apk';
    final jobToken = ++_nextJobToken;
    _activeJobTokens[release.versionCode] = jobToken;

    Object? lastError;
    UpdateIntegrityException? integrityError;
    var downloaded = false;
    try {
      for (var attempt = 0; attempt < candidateUris.length; attempt++) {
        _throwIfAborted(release.versionCode, jobToken, isCancelled);
        if (attempt > 0) {
          onProgress(0, release.apkSizeBytes);
        }

        final tempPath = '$targetPath.part.$jobToken.$attempt';
        final tempFile = File(tempPath);
        _activeTempPaths.add(tempPath);
        var renamed = false;

        try {
          await _downloadAndVerifyToFile(
            candidateUris[attempt],
            tempFile,
            targetAbi: targetAbi,
            expectedTotal: release.apkSizeBytes,
            expectedSha256: expectedSha256,
            versionCode: release.versionCode,
            jobToken: jobToken,
            onProgress: onProgress,
            isCancelled: isCancelled,
          );
          _throwIfAborted(release.versionCode, jobToken, isCancelled);
          // Atomically replace the target APK only after size and digest pass.
          await tempFile.rename(targetPath);
          renamed = true;
          downloaded = true;
          break;
        } on _DownloadCancelledException {
          rethrow;
        } catch (error) {
          lastError = error;
          if (error is UpdateIntegrityException) {
            integrityError ??= error;
          } else if (error is _UpdateUrlException) {
            integrityError ??= UpdateIntegrityException(error.message);
          }
        } finally {
          _activeTempPaths.remove(tempPath);
          if (!renamed) {
            await _safeDelete(tempFile);
          }
        }
      }

      if (!downloaded) {
        throw integrityError ?? _buildDownloadError(lastError);
      }

      _throwIfAborted(release.versionCode, jobToken, isCancelled);
      // Enter native verification/install handoff only after download and digest
      // checks pass and cancellation can no longer abort the platform installer.
      onInstallStarted?.call();
      try {
        final status = await _platform.installApk(
          targetPath,
          expectedSha256: expectedSha256,
        );
        return UpdateInstallResult(status: status, apkPath: targetPath);
      } on PlatformException catch (error) {
        final platformIntegrityError =
            UpdateIntegrityException.fromPlatformException(error);
        if (platformIntegrityError != null) {
          throw platformIntegrityError;
        }
        rethrow;
      }
    } finally {
      if (_activeJobTokens[release.versionCode] == jobToken) {
        _activeJobTokens.remove(release.versionCode);
      }
    }
  }

  Future<UpdateInstallStatus> installCachedApk(
    String path, {
    String expectedSha256 = '',
  }) async {
    final normalizedSha = _normalizeSha256(expectedSha256);
    if (normalizedSha == null) {
      throw const UpdateIntegrityException('缺少有效的安装包校验摘要，无法安装缓存安装包。');
    }
    if (path.trim().isEmpty) {
      throw const UpdateIntegrityException('缓存安装包路径无效，请重新下载。');
    }

    final file = File(path);
    if (!await file.exists()) {
      throw const UpdateIntegrityException('缓存安装包不存在，请重新下载。');
    }

    final cacheDir = await _platform.getUpdateCacheDir();
    if (cacheDir == null || cacheDir.isEmpty) {
      throw Exception('无法访问更新缓存目录，请重新下载。');
    }
    {
      final dir = Directory(cacheDir);
      if (!await dir.exists()) {
        throw const UpdateIntegrityException('缓存安装包路径异常，请重新下载。');
      }
      final resolvedCacheDir = await dir.resolveSymbolicLinks();
      final resolvedFile = await file.resolveSymbolicLinks();
      if (File(resolvedFile).parent.path != resolvedCacheDir) {
        throw const UpdateIntegrityException('缓存安装包路径异常，请重新下载。');
      }
    }

    final fileSize = await file.length();
    if (fileSize <= 0 || fileSize > _maxApkBytes) {
      throw const UpdateIntegrityException('缓存安装包大小异常，请重新下载。');
    }

    final actualSha = await _computeFileSha256(file);
    if (actualSha != normalizedSha) {
      throw const UpdateIntegrityException('缓存安装包完整性校验失败，请重新下载。');
    }

    try {
      return await _platform.installApk(path, expectedSha256: normalizedSha);
    } on PlatformException catch (error) {
      final platformIntegrityError =
          UpdateIntegrityException.fromPlatformException(error);
      if (platformIntegrityError != null) {
        throw platformIntegrityError;
      }
      rethrow;
    }
  }

  Future<void> openDownloadInBrowser(String url) async {
    final validated = _validateAllowedDownloadUrl(url);
    if (validated == null) {
      throw const UpdateIntegrityException('下载地址不受信任，已阻止打开。');
    }
    await _platform.openExternalUrl(validated.toString());
  }

  AppUpdateRelease _resolveReleaseForLocal(
    Map<String, dynamic> payload,
    int localVersionCode,
  ) {
    final root = AppUpdateRelease.fromJson(payload);
    final nonArm64Abi = _nonArm64AbiForVersionCode(localVersionCode);

    if (nonArm64Abi == null) {
      // arm64-v8a (2xxx) and unsplit raw codes continue using root metadata,
      // while ensuring URLs never point to another ABI or untrusted source.
      final safeDownloadUrl =
          _validateAllowedDownloadUrl(
            root.downloadUrl,
            targetAbi: _ApkAbi.arm64V8a,
          )?.toString() ??
          '';
      final safeFallbackUrl =
          _validateAllowedDownloadUrl(
            root.fallbackUrl,
            targetAbi: _ApkAbi.arm64V8a,
          )?.toString() ??
          '';
      return AppUpdateRelease(
        versionCode: root.versionCode,
        versionName: root.versionName,
        commit: root.commit,
        publishedAt: root.publishedAt,
        releaseNotes: root.releaseNotes,
        apkSizeBytes: root.apkSizeBytes,
        apkSha256: _normalizeSha256(root.apkSha256) ?? root.apkSha256,
        downloadUrl: safeDownloadUrl,
        fallbackUrl: safeFallbackUrl == safeDownloadUrl ? '' : safeFallbackUrl,
      );
    }

    final rootBuild = effectiveBuildNumber(root.versionCode);
    final expectedVersionCode = nonArm64Abi.versionCodeForBuild(rootBuild);

    final artifactsRaw = payload['artifacts'];
    if (artifactsRaw is Map) {
      final entryRaw = artifactsRaw[nonArm64Abi.key];
      if (entryRaw is Map) {
        final artifactCode = (entryRaw['version_code'] is num)
            ? (entryRaw['version_code'] as num).toInt()
            : 0;
        final artifactSize = (entryRaw['apk_size_bytes'] is num)
            ? (entryRaw['apk_size_bytes'] as num).toInt()
            : 0;
        final artifactSha = _normalizeSha256(
          entryRaw['apk_sha256'] is String
              ? entryRaw['apk_sha256'] as String
              : '',
        );
        final artifactDownloadUri = _validateAllowedDownloadUrl(
          entryRaw['download_url'] is String
              ? entryRaw['download_url'] as String
              : '',
          targetAbi: nonArm64Abi,
        );
        final artifactFallbackUri = _validateAllowedDownloadUrl(
          entryRaw['fallback_url'] is String
              ? entryRaw['fallback_url'] as String
              : '',
          targetAbi: nonArm64Abi,
        );

        final matchesVersion =
            artifactCode > 0 &&
            nonArm64Abi.matchesVersionCode(artifactCode) &&
            effectiveBuildNumber(artifactCode) == rootBuild;

        if (matchesVersion &&
            artifactDownloadUri != null &&
            artifactSha != null &&
            artifactSize > 0 &&
            artifactSize <= _maxApkBytes) {
          final downloadStr = artifactDownloadUri.toString();
          final fallbackStr = artifactFallbackUri?.toString() ?? '';
          return AppUpdateRelease(
            versionCode: artifactCode,
            versionName: root.versionName,
            commit: root.commit,
            publishedAt: root.publishedAt,
            releaseNotes: root.releaseNotes,
            apkSizeBytes: artifactSize,
            apkSha256: artifactSha,
            downloadUrl: downloadStr,
            fallbackUrl: fallbackStr == downloadStr ? '' : fallbackStr,
          );
        }
      }
    }

    // Legacy or mismatched manifest for armeabi-v7a / x86_64: surface the
    // update notice, block in-app download, and restrict browser fallback to
    // the fixed official GitHub package for this exact ABI.
    return AppUpdateRelease(
      versionCode: expectedVersionCode ?? root.versionCode,
      versionName: root.versionName,
      commit: root.commit,
      publishedAt: root.publishedAt,
      releaseNotes: root.releaseNotes,
      apkSizeBytes: 0,
      apkSha256: '',
      downloadUrl: '',
      fallbackUrl: nonArm64Abi.officialGitHubUrl,
    );
  }

  Future<void> _downloadAndVerifyToFile(
    Uri initialUri,
    File target, {
    required _ApkAbi targetAbi,
    required int expectedTotal,
    required String expectedSha256,
    required int versionCode,
    required int jobToken,
    required void Function(int received, int total) onProgress,
    bool Function()? isCancelled,
  }) async {
    final streamed = await _sendWithValidatedRedirects(
      initialUri,
      targetAbi: targetAbi,
      versionCode: versionCode,
      jobToken: jobToken,
      isCancelled: isCancelled,
    );

    int? declaredContentLength = streamed.contentLength;
    final rawLengthHeader = _headerValue(
      streamed.headers,
      'content-length',
    )?.trim();
    if (rawLengthHeader != null && rawLengthHeader.isNotEmpty) {
      final parsed = int.tryParse(rawLengthHeader);
      if (parsed == null || parsed < 0) {
        await _abortStream(streamed.stream);
        throw const UpdateIntegrityException('服务端返回的文件大小无效。');
      }
      if (declaredContentLength != null && declaredContentLength != parsed) {
        await _abortStream(streamed.stream);
        throw const UpdateIntegrityException('服务端返回的文件大小不一致。');
      }
      declaredContentLength ??= parsed;
    }

    if (declaredContentLength != null) {
      if (declaredContentLength <= 0 || declaredContentLength > _maxApkBytes) {
        await _abortStream(streamed.stream);
        throw const UpdateIntegrityException('安装包大小超出安全限制。');
      }
      if (declaredContentLength != expectedTotal) {
        await _abortStream(streamed.stream);
        throw const UpdateIntegrityException('安装包大小与发布清单不一致。');
      }
    }

    IOSink? sink;
    try {
      sink = target.openWrite();
      final digestSink = _DigestSink();
      final hashInput = sha256.startChunkedConversion(digestSink);
      var received = 0;

      await for (final chunk in streamed.stream.timeout(readTimeout)) {
        _throwIfAborted(versionCode, jobToken, isCancelled);
        if (chunk.isEmpty) continue;
        final nextReceived = received + chunk.length;
        if (nextReceived > expectedTotal ||
            nextReceived > _maxApkBytes ||
            (declaredContentLength != null &&
                nextReceived > declaredContentLength)) {
          throw const UpdateIntegrityException('下载数据超出预期大小限制。');
        }
        sink.add(chunk);
        hashInput.add(chunk);
        received = nextReceived;
        onProgress(received, expectedTotal);
      }

      _throwIfAborted(versionCode, jobToken, isCancelled);
      await sink.flush();
      await sink.close();
      sink = null;

      if (received <= 0 ||
          received != expectedTotal ||
          (declaredContentLength != null &&
              received != declaredContentLength)) {
        throw const UpdateIntegrityException('安装包下载不完整。');
      }

      final fileLength = await target.length();
      if (fileLength != expectedTotal) {
        throw const UpdateIntegrityException('安装包大小校验失败。');
      }

      hashInput.close();
      final actualSha256 = digestSink.digest.toString().toLowerCase();
      if (actualSha256 != expectedSha256) {
        throw const UpdateIntegrityException('安装包完整性校验失败。');
      }
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
    }
  }

  Future<http.StreamedResponse> _sendWithValidatedRedirects(
    Uri initialUri, {
    required _ApkAbi targetAbi,
    required int versionCode,
    required int jobToken,
    bool Function()? isCancelled,
  }) async {
    var currentUri = initialUri;
    var redirects = 0;

    while (true) {
      _throwIfAborted(versionCode, jobToken, isCancelled);
      final request = http.Request('GET', currentUri)
        ..followRedirects = false
        ..maxRedirects = 0;
      // Never forward credential headers across update download or fallback hops.
      request.headers.remove('authorization');
      request.headers.remove('cookie');
      request.headers.remove('x-api-key');

      final streamed = await _client.send(request).timeout(requestTimeout);
      if (_isCancelledOrSuperseded(versionCode, jobToken, isCancelled)) {
        await _abortStream(streamed.stream);
        throw const _DownloadCancelledException();
      }

      if (_redirectStatusCodes.contains(streamed.statusCode)) {
        await _abortStream(streamed.stream);
        if (redirects >= _maxRedirects) {
          throw const _UpdateUrlException('下载重定向次数过多。');
        }
        final location =
            _headerValue(streamed.headers, 'location')?.trim() ?? '';
        currentUri = _resolveAndValidateRedirect(
          currentUri: currentUri,
          rawLocation: location,
          targetAbi: targetAbi,
        );
        redirects++;
        continue;
      }

      if (streamed.statusCode != 200) {
        await _abortStream(streamed.stream);
        throw _HttpStatusException(streamed.statusCode);
      }

      return streamed;
    }
  }

  Uri _resolveAndValidateRedirect({
    required Uri currentUri,
    required String rawLocation,
    required _ApkAbi targetAbi,
  }) {
    if (rawLocation.isEmpty ||
        _forbiddenRawUrlChars.hasMatch(rawLocation) ||
        rawLocation.contains('#') ||
        _hasRawAuthorityUserInfo(rawLocation)) {
      throw const _UpdateUrlException('下载重定向地址不安全。');
    }

    final parsedLocation = Uri.tryParse(rawLocation);
    if (parsedLocation == null ||
        parsedLocation.hasFragment ||
        parsedLocation.userInfo.isNotEmpty) {
      throw const _UpdateUrlException('下载重定向地址无效。');
    }

    final nextUri = parsedLocation.hasScheme
        ? parsedLocation
        : currentUri.resolveUri(parsedLocation);

    if (!nextUri.hasScheme ||
        !nextUri.hasAuthority ||
        nextUri.host.isEmpty ||
        nextUri.hasFragment ||
        nextUri.userInfo.isNotEmpty) {
      throw const _UpdateUrlException('下载重定向地址无效。');
    }

    final baseUri = _tryParseValidBaseUrl(baseUrl);
    final rawHasTraversal = _hasEncodedPathTraversal(rawLocation);

    if (baseUri != null &&
        _isSameOriginDownloadUri(currentUri, baseUri, targetAbi: targetAbi)) {
      if ((!rawHasTraversal &&
              _isSameOriginDownloadUri(
                nextUri,
                baseUri,
                targetAbi: targetAbi,
              ) &&
              !_hasEncodedPathTraversal(nextUri.toString())) ||
          (!rawHasTraversal &&
              _isOfficialGitHubApkUri(nextUri, targetAbi: targetAbi) &&
              !_hasEncodedPathTraversal(nextUri.toString())) ||
          _isGitHubReleaseAssetUri(nextUri)) {
        return nextUri;
      }
      throw const _UpdateUrlException('下载重定向目标不受信任。');
    }

    if (_isOfficialGitHubApkUri(currentUri, targetAbi: targetAbi)) {
      if ((!rawHasTraversal &&
              _isOfficialGitHubApkUri(nextUri, targetAbi: targetAbi) &&
              !_hasEncodedPathTraversal(nextUri.toString())) ||
          _isGitHubReleaseAssetUri(nextUri)) {
        return nextUri;
      }
      throw const _UpdateUrlException('下载重定向目标不受信任。');
    }

    if (_isGitHubReleaseAssetUri(currentUri) &&
        _isGitHubReleaseAssetUri(nextUri)) {
      return nextUri;
    }

    throw const _UpdateUrlException('下载重定向目标不受信任。');
  }

  Uri? _validateAllowedDownloadUrl(String rawUrl, {_ApkAbi? targetAbi}) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty ||
        _forbiddenRawUrlChars.hasMatch(trimmed) ||
        trimmed.contains('#') ||
        _hasRawAuthorityUserInfo(trimmed) ||
        _hasEncodedPathTraversal(trimmed)) {
      return null;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !uri.hasScheme ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    if (_isOfficialGitHubApkUri(uri, targetAbi: targetAbi)) {
      return uri;
    }
    final baseUri = _tryParseValidBaseUrl(baseUrl);
    if (baseUri != null &&
        _isSameOriginDownloadUri(uri, baseUri, targetAbi: targetAbi)) {
      return uri;
    }
    return null;
  }

  Uri? _tryParseValidBaseUrl(String rawBaseUrl) {
    final trimmed = rawBaseUrl.trim();
    if (trimmed.isEmpty ||
        _forbiddenRawUrlChars.hasMatch(trimmed) ||
        trimmed.contains('#') ||
        _hasRawAuthorityUserInfo(trimmed) ||
        _hasEncodedPathTraversal(trimmed)) {
      return null;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        !uri.hasScheme ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.hasFragment ||
        uri.hasQuery ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'https') return uri;
    if (scheme == 'http' && _isLoopbackHost(uri.host)) return uri;
    return null;
  }

  bool _isSameOriginDownloadUri(Uri uri, Uri baseUri, {_ApkAbi? targetAbi}) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != baseUri.scheme.toLowerCase()) return false;
    if (scheme == 'http' && !_isLoopbackHost(uri.host)) return false;
    if (scheme != 'https' && scheme != 'http') return false;
    if (uri.host.toLowerCase() != baseUri.host.toLowerCase()) return false;
    if (_effectivePort(uri) != _effectivePort(baseUri)) return false;

    final expectedPath = '${_normalizedBasePath(baseUri)}/v1/app/download';
    if (uri.path != expectedPath) return false;

    if (!uri.hasQuery) {
      return targetAbi == null || targetAbi == _ApkAbi.arm64V8a;
    }
    final params = uri.queryParameters;
    if (params.length != 1 || !params.containsKey('abi')) return false;
    final abiParam = _ApkAbi.fromKey(params['abi']);
    if (abiParam == null) return false;
    return targetAbi == null || abiParam == targetAbi;
  }

  bool _isOfficialGitHubApkUri(Uri uri, {_ApkAbi? targetAbi}) {
    if (uri.scheme.toLowerCase() != 'https') return false;
    if (uri.host.toLowerCase() != _gitHubHost) return false;
    if (_effectivePort(uri) != 443) return false;
    if (uri.hasQuery || uri.hasFragment || uri.userInfo.isNotEmpty) {
      return false;
    }
    if (targetAbi != null) {
      return uri.path == targetAbi.officialGitHubPath;
    }
    return _ApkAbi.values.any((abi) => uri.path == abi.officialGitHubPath);
  }

  bool _isGitHubReleaseAssetUri(Uri uri) {
    if (uri.scheme.toLowerCase() != 'https') return false;
    if (uri.host.toLowerCase() != _gitHubReleaseAssetHost) return false;
    if (_effectivePort(uri) != 443) return false;
    if (uri.hasFragment || uri.userInfo.isNotEmpty) return false;
    if (uri.path.isEmpty || uri.pathSegments.contains('..')) return false;
    return true;
  }

  Uri _buildBaseEndpointUri(Uri baseUri, String endpoint) =>
      baseUri.replace(path: '${_normalizedBasePath(baseUri)}$endpoint');

  String _normalizedBasePath(Uri baseUri) {
    var path = baseUri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }

  bool _isLoopbackHost(String host) {
    final normalized = host.toLowerCase();
    return normalized == 'localhost' ||
        normalized == '127.0.0.1' ||
        normalized == '::1';
  }

  int _effectivePort(Uri uri) =>
      uri.hasPort ? uri.port : (uri.scheme.toLowerCase() == 'https' ? 443 : 80);

  bool _hasRawAuthorityUserInfo(String raw) {
    int authorityStart;
    final schemeEnd = raw.indexOf('://');
    if (schemeEnd != -1) {
      authorityStart = schemeEnd + 3;
    } else if (raw.startsWith('//')) {
      authorityStart = 2;
    } else {
      return false;
    }
    var authorityEnd = raw.length;
    for (final sep in const ['/', '?', '#']) {
      final idx = raw.indexOf(sep, authorityStart);
      if (idx != -1 && idx < authorityEnd) {
        authorityEnd = idx;
      }
    }
    return raw.substring(authorityStart, authorityEnd).contains('@');
  }

  bool _hasEncodedPathTraversal(String raw) {
    final schemeEnd = raw.indexOf('://');
    final int pathStart;
    if (schemeEnd != -1) {
      pathStart = raw.indexOf('/', schemeEnd + 3);
      if (pathStart == -1) return false;
    } else if (raw.startsWith('//')) {
      pathStart = raw.indexOf('/', 2);
      if (pathStart == -1) return false;
    } else {
      pathStart = 0;
    }
    var pathEnd = raw.length;
    for (final sep in const ['?', '#']) {
      final idx = raw.indexOf(sep, pathStart);
      if (idx != -1 && idx < pathEnd) {
        pathEnd = idx;
      }
    }
    final rawPath = raw.substring(pathStart, pathEnd).toLowerCase();
    return rawPath == '..' ||
        rawPath.startsWith('../') ||
        rawPath.endsWith('/..') ||
        rawPath.contains('/../') ||
        rawPath.contains('%2e') ||
        rawPath.contains('%2f') ||
        rawPath.contains('%5c');
  }

  String? _headerValue(Map<String, String> headers, String lowerCaseName) {
    final direct = headers[lowerCaseName];
    if (direct != null) return direct;
    for (final entry in headers.entries) {
      if (entry.key.toLowerCase() == lowerCaseName) {
        return entry.value;
      }
    }
    return null;
  }

  _ApkAbi? _nonArm64AbiForVersionCode(int versionCode) {
    if (_ApkAbi.armeabiV7a.matchesVersionCode(versionCode)) {
      return _ApkAbi.armeabiV7a;
    }
    if (_ApkAbi.x8664.matchesVersionCode(versionCode)) {
      return _ApkAbi.x8664;
    }
    return null;
  }

  String? _normalizeSha256(String raw) {
    final trimmed = raw.trim();
    if (!_sha256Pattern.hasMatch(trimmed)) return null;
    return trimmed.toLowerCase();
  }

  bool _isCancelledOrSuperseded(
    int versionCode,
    int jobToken,
    bool Function()? isCancelled,
  ) => isCancelled?.call() == true || _activeJobTokens[versionCode] != jobToken;

  void _throwIfAborted(
    int versionCode,
    int jobToken,
    bool Function()? isCancelled,
  ) {
    if (_isCancelledOrSuperseded(versionCode, jobToken, isCancelled)) {
      throw const _DownloadCancelledException();
    }
  }

  Future<List<int>> _readBoundedBytes(
    Stream<List<int>> stream, {
    required int maxBytes,
    required Duration timeout,
  }) async {
    // Bound the entire manifest fetch, even if a host sends tiny chunks forever.
    return stream
        .fold<List<int>>(<int>[], (bytes, chunk) {
          if (bytes.length + chunk.length > maxBytes) {
            throw const UpdateIntegrityException('响应数据超出限制。');
          }
          return bytes..addAll(chunk);
        })
        .timeout(timeout);
  }

  Future<String> _computeFileSha256(File file) async {
    final digestSink = _DigestSink();
    final hashInput = sha256.startChunkedConversion(digestSink);
    var totalBytes = 0;
    await for (final chunk in file.openRead()) {
      totalBytes += chunk.length;
      if (totalBytes > _maxApkBytes) {
        throw const UpdateIntegrityException('缓存安装包大小超出安全限制，请重新下载。');
      }
      hashInput.add(chunk);
    }
    if (totalBytes <= 0) {
      throw const UpdateIntegrityException('缓存安装包为空或已损坏，请重新下载。');
    }
    hashInput.close();
    return digestSink.digest.toString().toLowerCase();
  }

  Future<void> _abortStream(Stream<List<int>> stream) async {
    try {
      final sub = stream.listen((_) {}, onError: (_) {}, cancelOnError: true);
      await sub.cancel();
    } catch (_) {}
  }

  Future<void> _safeDelete(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  Exception _buildDownloadError(Object? error) {
    if (error is UpdateIntegrityException) return error;
    if (error is _UpdateUrlException) {
      return UpdateIntegrityException(error.message);
    }
    if (error is _HttpStatusException) {
      return Exception('下载失败（HTTP ${error.statusCode}）');
    }
    if (error is TimeoutException) {
      return Exception('下载超时，请稍后重试或改用浏览器下载。');
    }
    if (error is http.ClientException ||
        error is SocketException ||
        error is HttpException ||
        error is HandshakeException) {
      return Exception('网络连接异常，请稍后重试或改用浏览器下载。');
    }
    if (error is FileSystemException) {
      return Exception('无法写入更新缓存，请检查存储空间后重试。');
    }
    return Exception('下载失败，请稍后重试或改用浏览器下载。');
  }

  Future<void> _cleanupCachedApks() async {
    try {
      final cacheDir = await _platform.getUpdateCacheDir();
      if (cacheDir == null || cacheDir.isEmpty) return;
      final dir = Directory(cacheDir);
      if (!await dir.exists()) return;
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        if (_activeTempPaths.contains(entity.path)) continue;
        final name = entity.uri.pathSegments.last;
        final managed = RegExp(
          r'^FitRelay-([0-9]+)\.apk(?:\.part(?:\.[0-9]+\.[0-9]+)?)?$',
        ).firstMatch(name);
        if (managed != null &&
            !_activeJobTokens.containsKey(int.tryParse(managed[1]!))) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? _digest;

  Digest get digest {
    final value = _digest;
    if (value == null) {
      throw StateError('SHA-256 digest has not been finalized.');
    }
    return value;
  }

  @override
  void add(Digest data) {
    _digest = data;
  }

  @override
  void close() {}
}

class _DownloadCancelledException implements Exception {
  const _DownloadCancelledException();

  @override
  String toString() => '已取消下载';
}

class _UpdateUrlException implements Exception {
  const _UpdateUrlException(this.message);

  final String message;

  @override
  String toString() => message;
}

class _HttpStatusException implements Exception {
  const _HttpStatusException(this.statusCode);

  final int statusCode;

  @override
  String toString() => 'HTTP $statusCode';
}
