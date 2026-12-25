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
    builder: (_) =>
        _UpdateDialog(result: result, updateService: updateService),
  );
}

enum _UpdatePhase { idle, downloading, permissionRequired, error }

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
  bool _resumingInstall = false;
  String? _cachedApkPath;
  String? _error;

  AppUpdateRelease get _release => widget.result.latest;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        _phase == _UpdatePhase.permissionRequired &&
        !_resumingInstall) {
      _maybeResumeInstall();
    }
  }

  Future<void> _maybeResumeInstall() async {
    _resumingInstall = true;
    try {
      final allowed = await widget.updateService.canInstallPackages();
      if (!mounted || !allowed || _phase != _UpdatePhase.permissionRequired) {
        return;
      }
      await _retryInstallCached();
    } finally {
      _resumingInstall = false;
    }
  }

  Future<void> _startDownload() async {
    _cancelled = false;
    setState(() {
      _phase = _UpdatePhase.downloading;
      _received = 0;
      _total = _release.apkSizeBytes;
      _error = null;
    });
    try {
      final installResult = await widget.updateService.downloadAndInstall(
        _release,
        onProgress: (received, total) {
          if (!mounted || _cancelled) return;
          setState(() {
            _received = received;
            _total = total;
          });
        },
        isCancelled: () => _cancelled,
      );
      if (!mounted) return;
      _cachedApkPath = installResult.apkPath;
      if (installResult.status == UpdateInstallStatus.permissionRequired) {
        setState(() => _phase = _UpdatePhase.permissionRequired);
      } else {
        Navigator.of(context).pop();
      }
    } on PlatformException catch (error) {
      if (!mounted || _cancelled) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _error = error.message ?? '无法启动安装界面，请改用浏览器下载。';
      });
    } catch (error) {
      if (!mounted || _cancelled) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _error = error.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _retryInstallCached() async {
    final path = _cachedApkPath;
    if (path == null) {
      await _startDownload();
      return;
    }
    try {
      final status = await widget.updateService.installCachedApk(
        path,
        expectedSha256: _release.apkSha256,
      );
      if (!mounted) return;
      if (status == UpdateInstallStatus.launched) {
        Navigator.of(context).pop();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _error = error.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _openBrowser() async {
    final url = _release.downloadUrl.isNotEmpty
        ? _release.downloadUrl
        : _release.fallbackUrl;
    if (url.isEmpty) return;
    try {
      await widget.updateService.openDownloadInBrowser(url);
    } catch (_) {}
  }

  Future<void> _skip() async {
    await widget.updateService.skipVersion(_release.versionCode);
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  String _formatBytes(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final progress = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : null;
    final percent = progress != null ? (progress * 100).round() : null;

    return PopScope(
      canPop: _phase != _UpdatePhase.downloading,
      child: AlertDialog(
        title: Text(
          _phase == _UpdatePhase.downloading
              ? '正在下载更新…'
              : _phase == _UpdatePhase.permissionRequired
              ? '需要安装权限'
              : '发现新版本',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: c.accentSoft,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: c.accentBorder),
                  ),
                  child: Text(
                    'v${_release.versionName} · Build ${effectiveBuildNumber(_release.versionCode)}',
                    style: TextStyle(
                      color: c.accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _release.formattedSize,
                  style: TextStyle(
                    color: c.muted,
                    fontSize: 12,
                    fontFeatures: AppTextStyles.tabular,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_phase == _UpdatePhase.idle) ...[
              Text(
                _release.userFacingNotes,
                style: TextStyle(
                  color: c.text,
                  fontSize: 14,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '当前版本：${widget.result.current.displayLabel}',
                style: TextStyle(
                  color: c.muted,
                  fontSize: 12,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ] else if (_phase == _UpdatePhase.downloading) ...[
              LinearProgressIndicator(
                value: progress,
                minHeight: 3,
                backgroundColor: c.line,
                color: c.accent,
              ),
              const SizedBox(height: 10),
              Text(
                _total > 0
                    ? '${_formatBytes(_received)} / ${_formatBytes(_total)} MB  (${percent ?? 0}%)'
                    : '已下载 ${_formatBytes(_received)} MB',
                style: TextStyle(
                  color: c.muted,
                  fontSize: 13,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ] else if (_phase == _UpdatePhase.permissionRequired) ...[
              Text(
                '安装包已下载完成。请在系统设置中允许「随练」安装未知来源应用，返回后点击下方按钮即可继续安装。',
                style: TextStyle(
                  color: c.text,
                  fontSize: 14,
                  height: 1.5,
                ),
              ),
            ] else ...[
              Text(
                _error ?? '更新失败，请稍后重试或改用浏览器下载。',
                style: TextStyle(
                  color: c.danger,
                  fontSize: 14,
                  height: 1.5,
                ),
              ),
            ],
          ],
        ),
        actions: switch (_phase) {
          _UpdatePhase.idle => [
            TextButton(
              onPressed: _skip,
              child: Text(
                '忽略此版本',
                style: TextStyle(color: c.muted),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('暂不更新'),
            ),
            FilledButton(
              onPressed: _startDownload,
              style: FilledButton.styleFrom(
                minimumSize: const Size(96, 42),
              ),
              child: const Text('立即更新'),
            ),
          ],
          _UpdatePhase.downloading => [
            TextButton(
              onPressed: () {
                _cancelled = true;
                Navigator.of(context).pop();
              },
              child: const Text('取消'),
            ),
          ],
          _UpdatePhase.permissionRequired => [
            TextButton(
              onPressed: _openBrowser,
              child: const Text('改用浏览器下载'),
            ),
            FilledButton(
              onPressed: _retryInstallCached,
              style: FilledButton.styleFrom(
                minimumSize: const Size(128, 42),
              ),
              child: const Text('已授权，立即安装'),
            ),
          ],
          _UpdatePhase.error => [
            TextButton(
              onPressed: _openBrowser,
              child: const Text('改用浏览器下载'),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: _startDownload,
              style: FilledButton.styleFrom(
                minimumSize: const Size(76, 42),
              ),
              child: const Text('重试'),
            ),
          ],
        },
      ),
    );
  }
}
