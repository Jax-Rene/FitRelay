import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/update_service.dart';
import '../theme/app_theme.dart';

Future<void> showUpdateDialog(
  BuildContext context, {
  required UpdateCheckResult result,
  required UpdateService updateService,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UpdateDialog(result: result, updateService: updateService),
  );
}

enum _UpdatePhase {
  idle,
  downloading,
  verifyingInstall,
  permissionRequired,
  error,
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.result, required this.updateService});

  final UpdateCheckResult result;
  final UpdateService updateService;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog>
    with WidgetsBindingObserver {
  _UpdatePhase _phase = _UpdatePhase.idle;
  int _received = 0;
  int _total = 0;
  bool _cancelled = false;
  bool _closed = false;
  bool _installLaunched = false;
  bool _downloadInFlight = false;
  bool _verifyingPermission = false;
  bool _pendingResumeCheck = false;
  bool _pendingResumeFromPermissionPhase = false;
  bool _permissionDeniedAfterReturn = false;
  bool _openingBrowser = false;
  bool _skipping = false;
  bool _errorBlocksBrowserFallback = false;
  String? _cachedApkPath;
  String? _error;
  String? _browserError;

  static final _unsafeErrorDetailPattern = RegExp(
    r'(https?://|file://|/[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+|\\[a-zA-Z0-9._-]+|'
    r'Exception\b|Error\b|StateError|FormatException|FileSystemException|'
    r'ClientException|SocketException|HandshakeException|HttpException|'
    r'PlatformException|java\.|android\.|kotlin\.)',
  );

  AppUpdateRelease get _release => widget.result.latest;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _closed = true;
    _cancelled = true;
    _pendingResumeCheck = false;
    _pendingResumeFromPermissionPhase = false;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  UpdateIntegrityException? _asIntegrityError(Object error) {
    if (error is UpdateIntegrityException) return error;
    if (error is PlatformException) {
      return UpdateIntegrityException.fromPlatformException(error);
    }
    return null;
  }

  void _setErrorState(Object error, {required String fallback}) {
    final integrityError = _asIntegrityError(error);
    _pendingResumeCheck = false;
    _pendingResumeFromPermissionPhase = false;
    setState(() {
      _phase = _UpdatePhase.error;
      _errorBlocksBrowserFallback = integrityError != null;
      _error = integrityError != null
          ? integrityError.message
          : _formatError(error, fallback: fallback);
    });
  }

  void _closeDialog() {
    if (_closed) return;
    _closed = true;
    _cancelled = true;
    _pendingResumeCheck = false;
    _pendingResumeFromPermissionPhase = false;
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  void _handleClosePressed() {
    if (_verifyingPermission) return;
    _closeDialog();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || _closed || _installLaunched) {
      return;
    }
    if (_phase == _UpdatePhase.permissionRequired) {
      if (_openingBrowser) {
        return;
      }
      if (_verifyingPermission) {
        // Capture a fast resume while permission check or Settings launch is
        // still settling so the callback is never dropped.
        _pendingResumeCheck = true;
        _pendingResumeFromPermissionPhase = true;
        return;
      }
      unawaited(_verifyAndResumeInstall(showUngrantedFeedback: true));
      return;
    }
    if (_downloadInFlight) {
      // Capture a fast return from system permission settings that arrives
      // before downloadAndInstall completes with permissionRequired.
      _pendingResumeCheck = true;
    }
  }

  Future<void> _verifyAndResumeInstall({
    required bool showUngrantedFeedback,
  }) async {
    if (!mounted ||
        _closed ||
        _installLaunched ||
        _verifyingPermission ||
        _openingBrowser ||
        _phase != _UpdatePhase.permissionRequired) {
      return;
    }
    setState(() {
      _verifyingPermission = true;
      _browserError = null;
    });
    var replayResume = false;
    var replayWithFeedback = false;
    try {
      final allowed = await widget.updateService.canInstallPackages();
      if (!mounted ||
          _closed ||
          _installLaunched ||
          _phase != _UpdatePhase.permissionRequired) {
        return;
      }
      if (allowed) {
        await _installCachedLocked();
        if (!mounted || _closed || _installLaunched) return;
        if (_pendingResumeCheck) {
          replayResume = true;
          replayWithFeedback = true;
          _pendingResumeCheck = false;
          _pendingResumeFromPermissionPhase = false;
        }
        return;
      }
      if (_pendingResumeCheck) {
        replayResume = true;
        replayWithFeedback =
            showUngrantedFeedback || _pendingResumeFromPermissionPhase;
        _pendingResumeCheck = false;
        _pendingResumeFromPermissionPhase = false;
        return;
      }
      if (showUngrantedFeedback) {
        setState(() {
          _permissionDeniedAfterReturn = true;
        });
      }
    } catch (error) {
      if (!mounted || _closed) return;
      _setErrorState(error, fallback: '无法检查安装权限，请稍后重试或改用浏览器下载。');
    } finally {
      if (mounted && !_closed) {
        setState(() => _verifyingPermission = false);
      } else {
        _verifyingPermission = false;
      }
    }
    if (replayResume && mounted && !_closed && !_installLaunched) {
      await _verifyAndResumeInstall(showUngrantedFeedback: replayWithFeedback);
    }
  }

  Future<void> _installCachedLocked() async {
    final path = _cachedApkPath;
    if (path == null) {
      _pendingResumeCheck = false;
      _pendingResumeFromPermissionPhase = false;
      return;
    }
    final status = await widget.updateService.installCachedApk(
      path,
      expectedSha256: _release.apkSha256,
    );
    if (!mounted || _closed) return;
    if (status == UpdateInstallStatus.launched) {
      _installLaunched = true;
      _closeDialog();
    } else {
      setState(() {
        _phase = _UpdatePhase.permissionRequired;
      });
    }
  }

  Future<void> _startDownload() async {
    if (!mounted ||
        _closed ||
        _downloadInFlight ||
        _installLaunched ||
        _verifyingPermission ||
        _openingBrowser) {
      return;
    }
    _cancelled = false;
    _downloadInFlight = true;
    _pendingResumeCheck = false;
    _pendingResumeFromPermissionPhase = false;
    setState(() {
      _phase = _UpdatePhase.downloading;
      _received = 0;
      _total = _release.apkSizeBytes;
      _error = null;
      _browserError = null;
      _errorBlocksBrowserFallback = false;
      _permissionDeniedAfterReturn = false;
    });
    var replayResume = false;
    try {
      final installResult = await widget.updateService.downloadAndInstall(
        _release,
        onProgress: (received, total) {
          if (!mounted || _cancelled || _closed) return;
          // Still streaming APK bytes, so any earlier resume was unrelated to
          // system install-permission settings.
          _pendingResumeCheck = false;
          _pendingResumeFromPermissionPhase = false;
          setState(() {
            _received = received;
            _total = total;
          });
        },
        isCancelled: () => _cancelled || _closed,
        onInstallStarted: () {
          if (!mounted || _cancelled || _closed) return;
          setState(() => _phase = _UpdatePhase.verifyingInstall);
        },
      );
      if (!mounted || _cancelled || _closed) return;
      _cachedApkPath = installResult.apkPath;
      if (installResult.status == UpdateInstallStatus.permissionRequired) {
        setState(() {
          _phase = _UpdatePhase.permissionRequired;
          _permissionDeniedAfterReturn = false;
        });
        if (_pendingResumeCheck) {
          replayResume = true;
          _pendingResumeCheck = false;
          _pendingResumeFromPermissionPhase = false;
        }
      } else {
        _installLaunched = true;
        _closeDialog();
      }
    } on PlatformException catch (error) {
      if (!mounted || _cancelled || _closed) return;
      _setErrorState(error, fallback: '无法启动安装界面，请改用浏览器下载。');
    } catch (error) {
      if (!mounted || _cancelled || _closed) return;
      _setErrorState(error, fallback: '更新失败，请稍后重试或改用浏览器下载。');
    } finally {
      _downloadInFlight = false;
    }
    if (replayResume && mounted && !_closed && !_installLaunched) {
      await _verifyAndResumeInstall(showUngrantedFeedback: false);
    }
  }

  Future<void> _handleContinueInstall() async {
    if (!mounted ||
        _closed ||
        _installLaunched ||
        _verifyingPermission ||
        _openingBrowser) {
      return;
    }
    final path = _cachedApkPath;
    if (path == null) {
      await _startDownload();
      return;
    }
    setState(() {
      _verifyingPermission = true;
      _browserError = null;
      _permissionDeniedAfterReturn = false;
      _pendingResumeCheck = false;
      _pendingResumeFromPermissionPhase = false;
    });
    var replayResume = false;
    try {
      final status = await widget.updateService.installCachedApk(
        path,
        expectedSha256: _release.apkSha256,
      );
      if (!mounted || _closed) return;
      if (status == UpdateInstallStatus.launched) {
        _installLaunched = true;
        _closeDialog();
        return;
      }
      if (_pendingResumeCheck) {
        replayResume = true;
        _pendingResumeCheck = false;
        _pendingResumeFromPermissionPhase = false;
      }
    } catch (error) {
      if (!mounted || _closed) return;
      _setErrorState(error, fallback: '无法启动安装界面，请改用浏览器下载。');
    } finally {
      if (mounted && !_closed) {
        setState(() => _verifyingPermission = false);
      } else {
        _verifyingPermission = false;
      }
    }
    if (replayResume && mounted && !_closed && !_installLaunched) {
      await _verifyAndResumeInstall(showUngrantedFeedback: true);
    }
  }

  Future<void> _openBrowser() async {
    if (!mounted || _closed || _openingBrowser || _verifyingPermission) return;
    final url = _release.downloadUrl.trim().isNotEmpty
        ? _release.downloadUrl.trim()
        : _release.fallbackUrl.trim();
    if (url.isEmpty) {
      setState(() {
        _browserError = '暂无可用的外部下载链接，请稍后重试。';
      });
      return;
    }
    setState(() {
      _openingBrowser = true;
      _browserError = null;
    });
    try {
      await widget.updateService.openDownloadInBrowser(url);
    } catch (error) {
      if (!mounted || _closed) return;
      setState(() {
        _browserError = _formatBrowserError(error);
      });
    } finally {
      if (mounted && !_closed) {
        setState(() => _openingBrowser = false);
      } else {
        _openingBrowser = false;
      }
    }
  }

  Future<void> _skip() async {
    if (!mounted || _closed || _skipping) return;
    _skipping = true;
    try {
      await widget.updateService.skipVersion(_release.versionCode);
      if (!mounted || _closed) return;
      _closeDialog();
    } catch (error) {
      _skipping = false;
      if (!mounted || _closed) return;
      setState(() {
        _browserError = _formatError(error, fallback: '暂时无法忽略该版本，请稍后再试。');
      });
    }
  }

  String _formatBytes(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  String _formatError(Object error, {required String fallback}) {
    if (error is UpdateIntegrityException) {
      return error.message;
    }
    if (error is PlatformException) {
      final integrity = UpdateIntegrityException.fromPlatformException(error);
      if (integrity != null) return integrity.message;
      final msg = error.message?.trim() ?? '';
      if (msg.isNotEmpty &&
          !msg.contains('\n') &&
          !_unsafeErrorDetailPattern.hasMatch(msg)) {
        return msg;
      }
      return fallback;
    }
    if (error is TimeoutException) {
      return '网络连接超时，请检查网络后重试，或改用浏览器下载。';
    }
    final raw = error.toString().replaceAll('Exception: ', '').trim();
    if (raw.isEmpty) return fallback;
    if (raw.contains('SocketException') ||
        raw.contains('Failed host lookup') ||
        raw.contains('ClientException')) {
      return '网络连接失败，请检查网络后重试，或改用浏览器下载。';
    }
    if (raw.contains('TimeoutException')) {
      return '网络连接超时，请检查网络后重试，或改用浏览器下载。';
    }
    if (raw.contains('\n') || _unsafeErrorDetailPattern.hasMatch(raw)) {
      return fallback;
    }
    return raw;
  }

  String _formatBrowserError(Object error) {
    final detail = _formatError(error, fallback: '');
    if (detail.isEmpty) {
      return '无法打开外部浏览器，请检查系统浏览器设置或稍后重试。';
    }
    if (detail.contains('无法打开') || detail.contains('浏览器')) {
      return detail;
    }
    return '无法打开外部下载链接：$detail';
  }

  String get _title => switch (_phase) {
    _UpdatePhase.idle => '发现新版本',
    _UpdatePhase.downloading => '正在下载更新…',
    _UpdatePhase.verifyingInstall => '正在校验安装包',
    _UpdatePhase.permissionRequired => '需要安装权限',
    _UpdatePhase.error => '更新失败',
  };

  Widget _buildHeader(AppPalette c) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _title,
          style: TextStyle(
            color: c.text,
            fontSize: 18,
            height: 1.3,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: c.accentSoft,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: c.accentBorder),
              ),
              child: Text(
                // Keep "Build" and its number together when wrapping.
                'v${_release.versionName} · Build\u00A0${effectiveBuildNumber(_release.versionCode)}',
                style: TextStyle(
                  color: c.accent,
                  fontSize: 12,
                  height: 1.35,
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ),
            if (_release.formattedSize.isNotEmpty)
              Text(
                _release.formattedSize,
                style: TextStyle(
                  color: c.muted,
                  fontSize: 12.5,
                  height: 1.35,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildInlineErrorBanner(AppPalette c, String message, {Key? key}) {
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: c.dangerSoft,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: c.dangerBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(Icons.error_outline_rounded, size: 16, color: c.danger),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: c.text, fontSize: 13.5, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(AppPalette c) {
    final progress = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : null;
    final percent = progress != null ? (progress * 100).round() : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_phase == _UpdatePhase.idle) ...[
          Text(
            _release.userFacingNotes,
            style: TextStyle(color: c.text, fontSize: 14, height: 1.5),
          ),
          if (_release.isBrowserDownloadOnly) ...[
            const SizedBox(height: 10),
            Container(
              key: const ValueKey('update_browser_only_notice'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: c.accentSoft,
                borderRadius: BorderRadius.circular(AppRadius.sm),
                border: Border.all(color: c.accentBorder),
              ),
              child: Text(
                '当前设备需通过浏览器下载对应安装包。',
                style: TextStyle(color: c.text, fontSize: 13, height: 1.45),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Text(
            // Keep "(Build N)" intact without mutating AppVersionInfo.displayLabel.
            '当前版本：${widget.result.current.displayLabel.replaceFirst('(Build ', '(Build\u00A0')}',
            style: TextStyle(
              color: c.muted,
              fontSize: 12.5,
              height: 1.4,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ] else if (_phase == _UpdatePhase.downloading) ...[
          LinearProgressIndicator(
            value: progress,
            minHeight: 4,
            backgroundColor: c.line,
            color: c.accent,
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                _total > 0
                    ? '${_formatBytes(_received)} / ${_formatBytes(_total)} MB'
                    : '已下载 ${_formatBytes(_received)} MB',
                style: TextStyle(
                  color: c.muted,
                  fontSize: 13,
                  height: 1.4,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              if (percent != null)
                Text(
                  '$percent%',
                  style: TextStyle(
                    color: c.text,
                    fontSize: 13,
                    height: 1.4,
                    fontWeight: FontWeight.w700,
                    fontFeatures: AppTextStyles.tabular,
                  ),
                ),
            ],
          ),
        ] else if (_phase == _UpdatePhase.verifyingInstall) ...[
          LinearProgressIndicator(
            minHeight: 4,
            backgroundColor: c.line,
            color: c.accent,
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          const SizedBox(height: 12),
          Container(
            key: const ValueKey('update_verifying_install_banner'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: c.accentSoft,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(color: c.accentBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: c.accent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '正在校验安装包并请求系统安装，请稍候…',
                    style: TextStyle(
                      color: c.text,
                      fontSize: 13,
                      height: 1.4,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ] else if (_phase == _UpdatePhase.permissionRequired) ...[
          Text(
            '已下载。允许随练安装此来源的应用，返回后由系统确认安装。',
            style: TextStyle(color: c.text, fontSize: 14, height: 1.5),
          ),
          if (_verifyingPermission) ...[
            const SizedBox(height: 12),
            Container(
              key: const ValueKey('update_verifying_banner'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: c.accentSoft,
                borderRadius: BorderRadius.circular(AppRadius.sm),
                border: Border.all(color: c.accentBorder),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: c.accent,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '正在验证安装权限，请稍候…',
                      style: TextStyle(
                        color: c.text,
                        fontSize: 13,
                        height: 1.4,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else if (_permissionDeniedAfterReturn) ...[
            const SizedBox(height: 12),
            Container(
              key: const ValueKey('update_permission_ungranted_notice'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: c.amberSoft,
                borderRadius: BorderRadius.circular(AppRadius.sm),
                border: Border.all(color: c.amber.withValues(alpha: 0.35)),
              ),
              child: Text(
                '权限仍关闭。点「继续安装」可重新设置。',
                style: TextStyle(color: c.text, fontSize: 13, height: 1.45),
              ),
            ),
          ],
        ] else ...[
          _buildInlineErrorBanner(
            c,
            _error ??
                (_errorBlocksBrowserFallback
                    ? '安装包校验失败，已阻止安装。'
                    : '更新失败，请稍后重试或改用浏览器下载。'),
            key: const ValueKey('update_error_banner'),
          ),
        ],
        if (_browserError != null) ...[
          const SizedBox(height: 10),
          _buildInlineErrorBanner(
            c,
            _browserError!,
            key: const ValueKey('update_browser_error_notice'),
          ),
        ],
      ],
    );
  }

  Widget _buildActions(AppPalette c) {
    final primaryStyle = FilledButton.styleFrom(
      backgroundColor: c.accent,
      foregroundColor: c.onAccent,
      disabledBackgroundColor: c.accent.withValues(alpha: 0.38),
      disabledForegroundColor: c.text.withValues(alpha: 0.6),
      elevation: 0,
      minimumSize: const Size(double.infinity, 48),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
    );

    final secondaryTextStyle = TextButton.styleFrom(
      foregroundColor: c.text,
      minimumSize: const Size(48, 44),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    );

    final mutedTextStyle = secondaryTextStyle.copyWith(
      foregroundColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.disabled)
            ? c.textSecondary.withValues(alpha: 0.38)
            : c.textSecondary,
      ),
    );

    switch (_phase) {
      case _UpdatePhase.idle:
        final browserOnly = _release.isBrowserDownloadOnly;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              key: const ValueKey('update_primary_action'),
              onPressed: browserOnly
                  ? (_openingBrowser ? null : _openBrowser)
                  : _startDownload,
              style: primaryStyle,
              child: Text(
                browserOnly ? (_openingBrowser ? '正在打开…' : '浏览器下载') : '立即更新',
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton(
                  onPressed: _skip,
                  style: mutedTextStyle,
                  child: const Text('忽略此版本'),
                ),
                TextButton(
                  onPressed: _closeDialog,
                  style: secondaryTextStyle,
                  child: const Text('暂不更新'),
                ),
              ],
            ),
          ],
        );
      case _UpdatePhase.downloading:
        return OutlinedButton(
          onPressed: _closeDialog,
          style: OutlinedButton.styleFrom(
            foregroundColor: c.text,
            backgroundColor: c.panel,
            side: BorderSide(color: c.lineStrong),
            minimumSize: const Size(double.infinity, 46),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            textStyle: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          child: const Text('取消', textAlign: TextAlign.center),
        );
      case _UpdatePhase.verifyingInstall:
        return FilledButton(
          key: const ValueKey('update_primary_action'),
          onPressed: null,
          style: primaryStyle,
          child: const Text('正在请求系统安装…', textAlign: TextAlign.center),
        );
      case _UpdatePhase.permissionRequired:
        final permissionActionLocked = _verifyingPermission || _openingBrowser;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              key: const ValueKey('update_primary_action'),
              onPressed: permissionActionLocked ? null : _handleContinueInstall,
              style: primaryStyle,
              child: Text(
                _verifyingPermission ? '正在验证…' : '继续安装',
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton(
                  onPressed: permissionActionLocked ? null : _openBrowser,
                  style: mutedTextStyle,
                  child: const Text('改用浏览器下载'),
                ),
                TextButton(
                  onPressed: _verifyingPermission ? null : _handleClosePressed,
                  style: secondaryTextStyle,
                  child: const Text('稍后'),
                ),
              ],
            ),
          ],
        );
      case _UpdatePhase.error:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton(
              key: const ValueKey('update_primary_action'),
              onPressed: _startDownload,
              style: primaryStyle,
              child: const Text('重试', textAlign: TextAlign.center),
            ),
            const SizedBox(height: 8),
            Wrap(
              alignment: _errorBlocksBrowserFallback
                  ? WrapAlignment.end
                  : WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                if (!_errorBlocksBrowserFallback)
                  TextButton(
                    onPressed: _openingBrowser ? null : _openBrowser,
                    style: mutedTextStyle,
                    child: const Text('改用浏览器下载'),
                  ),
                TextButton(
                  onPressed: _closeDialog,
                  style: secondaryTextStyle,
                  child: const Text('关闭'),
                ),
              ],
            ),
          ],
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final textScale = (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(
      1.0,
      4.0,
    );

    return PopScope(
      canPop:
          _phase != _UpdatePhase.downloading &&
          _phase != _UpdatePhase.verifyingInstall &&
          !_verifyingPermission,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _closed = true;
          _cancelled = true;
          _pendingResumeCheck = false;
          _pendingResumeFromPermissionPhase = false;
        }
      },
      child: Dialog(
        backgroundColor: c.panel,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          side: BorderSide(color: c.cardBorder),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final header = _buildHeader(c);
              final body = _buildBody(c);
              final actions = _buildActions(c);

              // Fall back to one scroll container only when viewport height is
              // too tight to keep header, footer, and a readable body visible.
              final narrowExtra = constraints.maxWidth < 260
                  ? 56.0 * textScale
                  : 0.0;
              final minPinnedHeight = 120.0 + 215.0 * textScale + narrowExtra;
              final useUnifiedScroll =
                  constraints.maxHeight.isFinite &&
                  constraints.maxHeight < minPinnedHeight;

              if (useUnifiedScroll) {
                return SingleChildScrollView(
                  key: const ValueKey('update_dialog_unified_scroll'),
                  padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      header,
                      const SizedBox(height: 12),
                      body,
                      const SizedBox(height: 16),
                      actions,
                    ],
                  ),
                );
              }

              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
                    child: header,
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      key: const ValueKey('update_dialog_body_scroll'),
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                      child: body,
                    ),
                  ),
                  Divider(height: 1, thickness: 1, color: c.line),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                    child: actions,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
