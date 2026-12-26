import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/update_dialog.dart';

class _FakeUpdatePlatform implements UpdatePlatform {
  _FakeUpdatePlatform(this.version);
  final AppVersionInfo? version;
  final List<String> openedExternalUrls = <String>[];

  @override
  Future<AppVersionInfo?> getAppVersion() async => version;

  @override
  Future<String?> getUpdateCacheDir() async => '/fake/cache';

  @override
  Future<bool> canInstallPackages() async => false;

  @override
  Future<UpdateInstallStatus> installApk(
    String path, {
    String expectedSha256 = '',
  }) async {
    return UpdateInstallStatus.permissionRequired;
  }

  @override
  Future<void> openExternalUrl(String url) async {
    openedExternalUrls.add(url);
  }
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

class _FakeUpdateService extends UpdateService {
  _FakeUpdateService({
    super.client,
    AppVersionInfo? currentVersion = const AppVersionInfo(
      versionName: '1.0.0',
      versionCode: 2001,
    ),
  }) : super(
         baseUrl: 'https://api.test',
         platform: _FakeUpdatePlatform(currentVersion),
       );

  int downloadCalls = 0;
  void Function()? startInstall;
  int canInstallCalls = 0;
  int installCachedCalls = 0;
  int? skippedVersionCode;
  String? lastInstallPath;
  String? lastInstallSha256;
  final List<String> openedUrls = [];

  Future<UpdateInstallResult> Function(
    AppUpdateRelease release,
    void Function(int received, int total) onProgress,
    bool Function()? isCancelled,
  )?
  onDownloadAndInstall;

  Future<bool> Function()? onCanInstallPackages;
  Future<UpdateInstallStatus> Function(String path, String expectedSha256)?
  onInstallCachedApk;
  Future<void> Function(String url)? onOpenDownloadInBrowser;

  @override
  Future<UpdateInstallResult> downloadAndInstall(
    AppUpdateRelease release, {
    required void Function(int received, int total) onProgress,
    bool Function()? isCancelled,
    void Function()? onInstallStarted,
  }) {
    startInstall = onInstallStarted;
    downloadCalls++;
    final handler = onDownloadAndInstall;
    if (handler != null) {
      return handler(release, onProgress, isCancelled);
    }
    return Future.value(
      const UpdateInstallResult(
        status: UpdateInstallStatus.launched,
        apkPath: '/fake/cache/FitRelay-2025.apk',
      ),
    );
  }

  @override
  Future<bool> canInstallPackages() {
    canInstallCalls++;
    final handler = onCanInstallPackages;
    if (handler != null) return handler();
    return Future.value(false);
  }

  @override
  Future<UpdateInstallStatus> installCachedApk(
    String path, {
    String expectedSha256 = '',
  }) {
    installCachedCalls++;
    lastInstallPath = path;
    lastInstallSha256 = expectedSha256;
    final handler = onInstallCachedApk;
    if (handler != null) return handler(path, expectedSha256);
    return Future.value(UpdateInstallStatus.launched);
  }

  @override
  Future<void> openDownloadInBrowser(String url) {
    openedUrls.add(url);
    final handler = onOpenDownloadInBrowser;
    if (handler != null) return handler(url);
    return Future.value();
  }

  @override
  Future<void> skipVersion(int versionCode) async {
    skippedVersionCode = versionCode;
  }
}

UpdateCheckResult _sampleResult({String? notes}) {
  return UpdateCheckResult(
    current: const AppVersionInfo(versionName: '1.0.0', versionCode: 2001),
    latest: AppUpdateRelease(
      versionCode: 2025,
      versionName: '1.0.25',
      releaseNotes:
          notes ??
          '1. 优化训练计划生成速度与语音输入稳定度。\n'
              '2. 适配大字体与小屏显示，修复更新弹窗信息超出边界问题。\n'
              '3. 改进安装权限引导，未授权返回时清晰提示并支持复用已下载安装包。\n'
              '4. 修复若干已知偶发崩溃问题，提升后台切换后的恢复体验。\n'
              '5. 优化深浅色主题对比度与触控区域，便于单手操作。',
      apkSizeBytes: 79586918, // 75.9 MB
      apkSha256: 'deadbeef',
      downloadUrl: 'https://api.test/v1/app/download',
      fallbackUrl: 'https://example.test/FitRelay.apk',
    ),
    hasUpdate: true,
  );
}

Future<void> _pumpDialogHost(
  WidgetTester tester, {
  required Size size,
  required double textScale,
  required ThemeData theme,
  required UpdateCheckResult result,
  required UpdateService updateService,
  EdgeInsets safePadding = EdgeInsets.zero,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          padding: safePadding,
          viewPadding: safePadding,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              key: const ValueKey('open_update_dialog_btn'),
              onPressed: () => showUpdateDialog(
                context,
                result: result,
                updateService: updateService,
              ),
              child: const Text('打开更新'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('open_update_dialog_btn')));
  await tester.pumpAndSettle();
}

Rect _dialogCardRect(WidgetTester tester) {
  final cardFinder = find
      .descendant(of: find.byType(Dialog), matching: find.byType(Material))
      .first;
  return tester.getRect(cardFinder);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.dismissPendingUpdate();
  });

  testWidgets(
    'HomeScreen non-modal update banner wraps full version at 320dp 180% in light and dark themes',
    (tester) async {
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        ActiveWorkoutCoordinator.instance.dismissPendingUpdate();
        tester.view.physicalSize = const Size(320, 711);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final client = MockClient((request) async {
          return http.Response(
            jsonEncode({
              'version_code': 2025,
              'version_name': '1.0.25',
              'release_notes': '适配大字号更新提示',
              'apk_size_bytes': 79586918,
              'apk_sha256': 'a' * 64,
              'download_url': 'https://api.test/v1/app/download',
              'fallback_url':
                  'https://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-latest.apk',
            }),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });
        final service = _FakeUpdateService(client: client);

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(1.8),
                padding: const EdgeInsets.only(top: 28, bottom: 24),
                viewPadding: const EdgeInsets.only(top: 28, bottom: 24),
              ),
              child: child!,
            ),
            home: HomeScreen(
              key: ValueKey(theme.brightness),
              date: DateTime(2026, 12, 20),
              environmentService: _NoopEnvironmentService(),
              updateService: service,
              autoUpdateCooldown: Duration.zero,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final bannerFinder = find.textContaining('发现新版本 v1.0.25');
        expect(bannerFinder, findsOneWidget);
        // Must stay non-modal on HomeScreen load.
        expect(find.text('立即更新'), findsNothing);

        final bannerText = tester.widget<Text>(bannerFinder);
        expect(bannerText.overflow, isNot(TextOverflow.ellipsis));
        expect(bannerText.maxLines, isNull);
        final rect = tester.getRect(bannerFinder);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320.01));
      }
    },
  );

  testWidgets(
    'UpdateDialog keeps size, version, notes, and actions inside bounds at 320dp 180% (light & dark) and normal screens',
    (tester) async {
      final longNotes = List.generate(
        8,
        (i) => '更新项 ${i + 1}：优化大字号与窄屏排版细节，保证正文可滚动且按钮可达。',
      ).join('\n');

      for (final theme in [AppTheme.light, AppTheme.dark]) {
        final downloadCompleter = Completer<UpdateInstallResult>();
        void Function(int received, int total)? progressSink;
        final service = _FakeUpdateService()
          ..onDownloadAndInstall = (release, onProgress, isCancelled) {
            progressSink = onProgress;
            return downloadCompleter.future;
          };

        await _pumpDialogHost(
          tester,
          size: const Size(320, 711),
          textScale: 1.8,
          safePadding: const EdgeInsets.only(top: 28, bottom: 24),
          theme: theme,
          result: _sampleResult(notes: longNotes),
          updateService: service,
        );

        expect(tester.takeException(), isNull);
        final cardRect = _dialogCardRect(tester);
        expect(cardRect.left, greaterThanOrEqualTo(0));
        expect(cardRect.right, lessThanOrEqualTo(320.01));

        // Version badge and 75.9 MB must wrap cleanly inside the dialog card.
        final versionRect = tester.getRect(
          find.text('v1.0.25 · Build\u00A025'),
        );
        final sizeRect = tester.getRect(find.text('75.9 MB'));
        expect(versionRect.right, lessThanOrEqualTo(cardRect.right + 0.01));
        expect(sizeRect.left, greaterThanOrEqualTo(cardRect.left - 0.01));
        expect(sizeRect.right, lessThanOrEqualTo(cardRect.right + 0.01));

        // Body scrolls independently while actions stay pinned and reachable.
        final bodyScroll = find.byKey(
          const ValueKey('update_dialog_body_scroll'),
        );
        expect(bodyScroll, findsOneWidget);
        final primaryBtn = tester.widget<FilledButton>(
          find.byKey(const ValueKey('update_primary_action')),
        );
        final palette = theme.extension<AppPalette>()!;
        expect(primaryBtn.style!.backgroundColor!.resolve({}), palette.accent);
        expect(
          primaryBtn.style!.foregroundColor!.resolve({}),
          palette.onAccent,
        );

        final skipRect = tester.getRect(find.text('忽略此版本'));
        final primaryRect = tester.getRect(
          find.byKey(const ValueKey('update_primary_action')),
        );
        expect(skipRect.bottom, lessThanOrEqualTo(cardRect.bottom + 0.01));
        expect(primaryRect.bottom, lessThanOrEqualTo(cardRect.bottom + 0.01));

        await tester.scrollUntilVisible(
          find.text('当前版本：v1.0.0 (Build\u00A01)'),
          100,
          scrollable: find.descendant(
            of: bodyScroll,
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        final currentRect = tester.getRect(
          find.text('当前版本：v1.0.0 (Build\u00A01)'),
        );
        expect(currentRect.overlaps(skipRect), isFalse);
        expect(currentRect.overlaps(primaryRect), isFalse);

        // Start download and verify size & progress stay inside the dialog card.
        await tester.tap(find.text('立即更新'));
        await tester.pump();
        progressSink?.call(25 * 1024 * 1024, 79586918);
        await tester.pump();
        expect(tester.takeException(), isNull);
        final downloadingCard = _dialogCardRect(tester);
        final downloadingSizeRect = tester.getRect(find.text('75.9 MB'));
        final progressTextRect = tester.getRect(
          find.textContaining('25.0 / 75.9 MB'),
        );
        expect(
          downloadingSizeRect.right,
          lessThanOrEqualTo(downloadingCard.right + 0.01),
        );
        expect(
          progressTextRect.right,
          lessThanOrEqualTo(downloadingCard.right + 0.01),
        );

        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
      }

      // Normal 390x844 phone at 1.0x text scale renders cleanly without overflow.
      await _pumpDialogHost(
        tester,
        size: const Size(390, 844),
        textScale: 1.0,
        theme: AppTheme.light,
        result: _sampleResult(),
        updateService: _FakeUpdateService(),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('发现新版本'), findsOneWidget);
      expect(find.text('v1.0.25 · Build\u00A025'), findsOneWidget);
      expect(find.text('75.9 MB'), findsOneWidget);
      expect(find.text('当前版本：v1.0.0 (Build\u00A01)'), findsOneWidget);
      expect(find.text('立即更新'), findsOneWidget);
    },
  );

  testWidgets(
    'UpdateDialog avoids body/action overlap on ultra-narrow and very short screens',
    (tester) async {
      final downloadCompleter = Completer<UpdateInstallResult>();
      final service = _FakeUpdateService()
        ..onDownloadAndInstall = (_, _, _) => downloadCompleter.future;

      await _pumpDialogHost(
        tester,
        size: const Size(280, 360),
        textScale: 1.8,
        theme: AppTheme.dark,
        result: _sampleResult(),
        updateService: service,
      );

      expect(tester.takeException(), isNull);
      final unifiedScroll = find.byKey(
        const ValueKey('update_dialog_unified_scroll'),
      );
      expect(unifiedScroll, findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('立即更新'),
        80,
        scrollable: find.descendant(
          of: unifiedScroll,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();

      final currentRect = tester.getRect(
        find.text('当前版本：v1.0.0 (Build\u00A01)'),
      );
      final primaryRect = tester.getRect(find.text('立即更新'));
      expect(currentRect.overlaps(primaryRect), isFalse);

      await tester.tap(find.text('立即更新'));
      await tester.pump();
      expect(find.text('正在下载更新…'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Cancelling download ignores late progress and late completion after close',
    (tester) async {
      final downloadCompleter = Completer<UpdateInstallResult>();
      void Function(int received, int total)? progressSink;
      bool Function()? cancelCheck;
      final service = _FakeUpdateService()
        ..onDownloadAndInstall = (release, onProgress, isCancelled) {
          progressSink = onProgress;
          cancelCheck = isCancelled;
          return downloadCompleter.future;
        };

      await _pumpDialogHost(
        tester,
        size: const Size(360, 720),
        textScale: 1.0,
        theme: AppTheme.light,
        result: _sampleResult(),
        updateService: service,
      );

      await tester.tap(find.text('立即更新'));
      await tester.pump();
      progressSink?.call(10 * 1024 * 1024, 79586918);
      await tester.pump();
      expect(find.textContaining('10.0 / 75.9 MB'), findsOneWidget);
      expect(cancelCheck?.call(), isFalse);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(cancelCheck?.call(), isTrue);
      expect(find.byType(Dialog), findsNothing);
      expect(
        find.byKey(const ValueKey('open_update_dialog_btn')),
        findsOneWidget,
      );

      // Late callbacks after close must not throw or pop the host screen.
      progressSink?.call(79586918, 79586918);
      downloadCompleter.complete(
        const UpdateInstallResult(
          status: UpdateInstallStatus.launched,
          apkPath: '/fake/cache/FitRelay-2025.apk',
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('open_update_dialog_btn')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Permission flow handles Android 9 ungranted return, verifying state, cached APK reuse, single install launch, and explicit exit',
    (tester) async {
      Completer<bool>? permissionCompleter;
      var installStatus = UpdateInstallStatus.permissionRequired;
      final service = _FakeUpdateService()
        ..onDownloadAndInstall = (release, onProgress, isCancelled) async {
          return const UpdateInstallResult(
            status: UpdateInstallStatus.permissionRequired,
            apkPath: '/fake/cache/FitRelay-2025.apk',
          );
        }
        ..onCanInstallPackages = () {
          permissionCompleter = Completer<bool>();
          return permissionCompleter!.future;
        }
        ..onInstallCachedApk = (path, sha) async => installStatus;

      await _pumpDialogHost(
        tester,
        size: const Size(320, 711),
        textScale: 1.5,
        theme: AppTheme.light,
        result: _sampleResult(),
        updateService: service,
      );

      await tester.tap(find.text('立即更新'));
      await tester.pumpAndSettle();

      expect(service.downloadCalls, 1);
      expect(find.text('需要安装权限'), findsOneWidget);
      expect(find.text('继续安装'), findsOneWidget);
      expect(find.text('稍后'), findsOneWidget);
      expect(find.text('已授权，立即安装'), findsNothing);

      // Return from Android 9 settings without granting permission.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      // Verifying state is visible and primary button is disabled.
      expect(
        find.byKey(const ValueKey('update_verifying_banner')),
        findsOneWidget,
      );
      expect(find.text('正在验证…'), findsOneWidget);
      final busyButton = tester.widget<FilledButton>(
        find.byKey(const ValueKey('update_primary_action')),
      );
      expect(busyButton.onPressed, isNull);

      permissionCompleter!.complete(false);
      await tester.pumpAndSettle();
      expect(service.installCachedCalls, 0);
      expect(
        find.byKey(const ValueKey('update_permission_ungranted_notice')),
        findsOneWidget,
      );
      expect(find.text('继续安装'), findsOneWidget);

      // Tapping 继续安装 reuses the cached APK to reopen settings without re-downloading.
      await tester.tap(find.text('继续安装'));
      await tester.pumpAndSettle();
      expect(service.downloadCalls, 1);
      expect(service.installCachedCalls, 1);
      expect(service.lastInstallPath, '/fake/cache/FitRelay-2025.apk');
      expect(service.lastInstallSha256, 'deadbeef');

      // Now user grants permission and returns; duplicate resumes must only launch once.
      installStatus = UpdateInstallStatus.launched;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('正在验证…'), findsOneWidget);

      permissionCompleter!.complete(true);
      await tester.pumpAndSettle();
      expect(service.downloadCalls, 1);
      expect(service.installCachedCalls, 2);
      expect(find.byType(Dialog), findsNothing);

      // Explicit 稍后 exits cleanly from permissionRequired without launching install.
      await tester.tap(find.byKey(const ValueKey('open_update_dialog_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('立即更新'));
      await tester.pumpAndSettle();
      expect(find.text('稍后'), findsOneWidget);
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(service.installCachedCalls, 2);
    },
  );

  testWidgets(
    'Fast permission resume during downloadAndInstall or manual continue is never swallowed',
    (tester) async {
      // Case 1: resume arrives before downloadAndInstall completes with permissionRequired.
      final downloadCompleter = Completer<UpdateInstallResult>();
      final service1 = _FakeUpdateService()
        ..onDownloadAndInstall = ((_, _, _) => downloadCompleter.future)
        ..onCanInstallPackages = (() async => true)
        ..onInstallCachedApk = (_, _) async => UpdateInstallStatus.launched;

      await _pumpDialogHost(
        tester,
        size: const Size(360, 720),
        textScale: 1.0,
        theme: AppTheme.light,
        result: _sampleResult(),
        updateService: service1,
      );

      await tester.tap(find.text('立即更新'));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      downloadCompleter.complete(
        const UpdateInstallResult(
          status: UpdateInstallStatus.permissionRequired,
          apkPath: '/fake/cache/FitRelay-2025.apk',
        ),
      );
      await tester.pumpAndSettle();
      expect(service1.downloadCalls, 1);
      expect(service1.canInstallCalls, 1);
      expect(service1.installCachedCalls, 1);
      expect(find.byType(Dialog), findsNothing);

      // Case 2: resume arrives while manual 继续安装 is still awaiting installCachedApk.
      final manualInstallCompleter = Completer<UpdateInstallStatus>();
      var installAttempt = 0;
      final service2 = _FakeUpdateService()
        ..onDownloadAndInstall = ((_, _, _) async => const UpdateInstallResult(
          status: UpdateInstallStatus.permissionRequired,
          apkPath: '/fake/cache/FitRelay-2025.apk',
        ))
        ..onCanInstallPackages = (() async => true)
        ..onInstallCachedApk = (_, _) {
          installAttempt++;
          if (installAttempt == 1) return manualInstallCompleter.future;
          return Future.value(UpdateInstallStatus.launched);
        };

      await _pumpDialogHost(
        tester,
        size: const Size(360, 720),
        textScale: 1.0,
        theme: AppTheme.dark,
        result: _sampleResult(),
        updateService: service2,
      );

      await tester.tap(find.text('立即更新'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('继续安装'));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      manualInstallCompleter.complete(UpdateInstallStatus.permissionRequired);
      await tester.pumpAndSettle();

      expect(service2.downloadCalls, 1);
      expect(service2.canInstallCalls, 1);
      expect(service2.installCachedCalls, 2);
      expect(find.byType(Dialog), findsNothing);
    },
  );

  testWidgets(
    'Download errors and external browser fallback failures show readable feedback',
    (tester) async {
      final service = _FakeUpdateService()
        ..onDownloadAndInstall = (_, _, _) async {
          throw Exception('下载失败：Exception: HTTP 502');
        }
        ..onOpenDownloadInBrowser = (_) async {
          throw PlatformException(code: 'NO_BROWSER', message: '未找到可用浏览器');
        };

      await _pumpDialogHost(
        tester,
        size: const Size(360, 720),
        textScale: 1.0,
        theme: AppTheme.light,
        result: _sampleResult(),
        updateService: service,
      );

      await tester.tap(find.text('立即更新'));
      await tester.pumpAndSettle();
      expect(find.text('更新失败'), findsOneWidget);
      expect(find.text('下载失败：HTTP 502'), findsOneWidget);

      await tester.tap(find.text('改用浏览器下载'));
      await tester.pumpAndSettle();
      expect(service.openedUrls, ['https://api.test/v1/app/download']);
      expect(
        find.byKey(const ValueKey('update_browser_error_notice')),
        findsOneWidget,
      );
      expect(find.text('未找到可用浏览器'), findsOneWidget);

      // Retry button re-triggers download cleanly.
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(service.downloadCalls, 2);
    },
  );

  testWidgets(
    'Integrity failures hide browser fallback and raw details while HTTP 502 keeps browser fallback',
    (tester) async {
      var attempt = 0;
      final service = _FakeUpdateService()
        ..onDownloadAndInstall = (_, _, _) async {
          attempt++;
          if (attempt == 1) {
            throw PlatformException(
              code: 'SIGNATURE_MISMATCH',
              message: 'tampered /data/local/tmp/evil.apk https://evil.test',
            );
          }
          if (attempt == 2) {
            throw const UpdateIntegrityException('安装包完整性校验失败。');
          }
          throw Exception('下载失败（HTTP 502）');
        };

      await _pumpDialogHost(
        tester,
        size: const Size(360, 720),
        textScale: 1.0,
        theme: AppTheme.light,
        result: _sampleResult(),
        updateService: service,
      );

      // Platform SIGNATURE_MISMATCH hides browser bypass and sanitizes raw details.
      await tester.tap(find.text('立即更新'));
      await tester.pumpAndSettle();
      expect(find.text('更新失败'), findsOneWidget);
      expect(find.text('安装包签名校验失败，已阻止安装。'), findsOneWidget);
      expect(find.text('改用浏览器下载'), findsNothing);
      expect(find.textContaining('浏览器'), findsNothing);
      expect(find.textContaining('/data/'), findsNothing);
      expect(find.textContaining('evil.test'), findsNothing);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('关闭'), findsOneWidget);

      // Downloader UpdateIntegrityException also keeps browser bypass hidden.
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('安装包完整性校验失败。'), findsOneWidget);
      expect(find.text('改用浏览器下载'), findsNothing);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('关闭'), findsOneWidget);

      // Normal HTTP 502 restores the trusted browser fallback entry.
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(find.text('下载失败（HTTP 502）'), findsOneWidget);
      expect(find.text('改用浏览器下载'), findsOneWidget);
      expect(find.text('关闭'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();

      // Cached APK install failing native SIGNATURE_MISMATCH also hides browser fallback.
      final cachedService = _FakeUpdateService()
        ..onDownloadAndInstall = (_, _, _) async => const UpdateInstallResult(
          status: UpdateInstallStatus.permissionRequired,
          apkPath: '/fake/cache/FitRelay-2025.apk',
        );
      cachedService.onInstallCachedApk = (_, _) async {
        throw PlatformException(
          code: 'SIGNATURE_MISMATCH',
          message: 'cached /data/cache/FitRelay-2025.apk',
        );
      };
      await _pumpDialogHost(
        tester,
        size: const Size(360, 720),
        textScale: 1.0,
        theme: AppTheme.light,
        result: _sampleResult(),
        updateService: cachedService,
      );
      await tester.tap(find.text('立即更新'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('继续安装'));
      await tester.pumpAndSettle();
      expect(find.text('安装包签名校验失败，已阻止安装。'), findsOneWidget);
      expect(find.text('改用浏览器下载'), findsNothing);
      expect(find.textContaining('/data/'), findsNothing);
    },
  );

  testWidgets(
    'Legacy non-arm64 browser-only release shows browser download without fabricated size and validates URL',
    (tester) async {
      const officialV7aUrl =
          'https://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-armeabi-v7a.apk';
      const browserOnlyResult = UpdateCheckResult(
        current: AppVersionInfo(versionName: '1.0.34', versionCode: 1034),
        latest: AppUpdateRelease(
          versionCode: 1035,
          versionName: '1.0.35',
          releaseNotes: '修复更新校验流程',
          apkSizeBytes: 0,
          apkSha256: '',
          downloadUrl: '',
          fallbackUrl: officialV7aUrl,
        ),
        hasUpdate: true,
      );

      final fakeService = _FakeUpdateService(
        currentVersion: const AppVersionInfo(
          versionName: '1.0.34',
          versionCode: 1034,
        ),
      );

      await _pumpDialogHost(
        tester,
        size: const Size(320, 711),
        textScale: 1.6,
        theme: AppTheme.light,
        result: browserOnlyResult,
        updateService: fakeService,
      );

      expect(tester.takeException(), isNull);
      expect(find.textContaining('36'), findsNothing);
      expect(find.text('立即更新'), findsNothing);
      expect(find.text('浏览器下载'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('update_browser_only_notice')),
        findsOneWidget,
      );
      expect(fakeService.openedUrls, isEmpty);
      expect(fakeService.downloadCalls, 0);

      await tester.tap(find.text('浏览器下载'));
      await tester.pumpAndSettle();
      expect(fakeService.openedUrls, <String>[officialV7aUrl]);
      expect(fakeService.downloadCalls, 0);

      await tester.tap(find.text('暂不更新'));
      await tester.pumpAndSettle();

      // Untrusted fallback URL must still be rejected by UpdateService allowlist.
      final realPlatform = _FakeUpdatePlatform(
        const AppVersionInfo(versionName: '1.0.34', versionCode: 1034),
      );
      final realService = UpdateService(
        client: MockClient((_) async => http.Response('', 200)),
        baseUrl: 'https://api.test',
        platform: realPlatform,
      );
      const untrustedResult = UpdateCheckResult(
        current: AppVersionInfo(versionName: '1.0.34', versionCode: 1034),
        latest: AppUpdateRelease(
          versionCode: 1035,
          versionName: '1.0.35',
          releaseNotes: '测试非法兜底地址',
          apkSizeBytes: 0,
          apkSha256: '',
          downloadUrl: '',
          fallbackUrl: 'https://evil.example/FitRelay-armeabi-v7a.apk',
        ),
        hasUpdate: true,
      );

      await _pumpDialogHost(
        tester,
        size: const Size(360, 720),
        textScale: 1.0,
        theme: AppTheme.dark,
        result: untrustedResult,
        updateService: realService,
      );
      await tester.tap(find.text('浏览器下载'));
      await tester.pumpAndSettle();
      expect(realPlatform.openedExternalUrls, isEmpty);
      expect(
        find.byKey(const ValueKey('update_browser_error_notice')),
        findsOneWidget,
      );
      expect(find.textContaining('evil.example'), findsNothing);
    },
  );

  testWidgets(
    'Permission prompt stays concise without semicolons at 320dp 180% text scale',
    (tester) async {
      final service = _FakeUpdateService()
        ..onDownloadAndInstall = (_, _, _) async => const UpdateInstallResult(
          status: UpdateInstallStatus.permissionRequired,
          apkPath: '/fake/cache/FitRelay-2025.apk',
        );
      service.onCanInstallPackages = () async => false;

      await _pumpDialogHost(
        tester,
        size: const Size(320, 711),
        textScale: 1.8,
        safePadding: const EdgeInsets.only(top: 28, bottom: 24),
        theme: AppTheme.light,
        result: _sampleResult(),
        updateService: service,
      );

      await tester.tap(find.text('立即更新'));
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('已下载。允许随练安装此来源的应用，返回后由系统确认安装。'), findsOneWidget);
      expect(find.text('权限仍关闭。点「继续安装」可重新设置。'), findsOneWidget);
      expect(find.textContaining('；'), findsNothing);
      expect(find.textContaining(';'), findsNothing);

      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    },
  );

  testWidgets(
    'Shows non-cancellable verifying/installing state before installer handoff without locking fallback retry',
    (tester) async {
      // Byte progress alone does not mean the platform is installing.
      final fakeCompleter = Completer<UpdateInstallResult>();
      void Function(int received, int total)? progressSink;
      final fakeService = _FakeUpdateService()
        ..onDownloadAndInstall = (_, onProgress, _) {
          progressSink = onProgress;
          return fakeCompleter.future;
        };

      await _pumpDialogHost(
        tester,
        size: const Size(360, 720),
        textScale: 1.0,
        theme: AppTheme.light,
        result: _sampleResult(),
        updateService: fakeService,
      );

      await tester.tap(find.text('立即更新'));
      await tester.pump();
      progressSink?.call(50, 100);
      await tester.pump();
      expect(find.text('取消'), findsOneWidget);

      progressSink?.call(100, 100);
      await tester.pump();
      expect(find.text('取消'), findsOneWidget);
      progressSink?.call(0, 100);
      await tester.pump();
      expect(find.text('取消'), findsOneWidget);
      progressSink?.call(100, 100);
      fakeService.startInstall!();
      await tester.pump();
      expect(find.text('取消'), findsNothing);
      expect(find.text('正在校验安装包'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('update_verifying_install_banner')),
        findsOneWidget,
      );
      expect(find.text('正在请求系统安装…'), findsOneWidget);

      fakeCompleter.complete(
        const UpdateInstallResult(
          status: UpdateInstallStatus.permissionRequired,
          apkPath: '/fake/cache/FitRelay-2035.apk',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('需要安装权限'), findsOneWidget);
    },
  );

  testWidgets(
    'Version labels keep Build and number together at 320dp large text',
    (tester) async {
      final result = UpdateCheckResult(
        current: const AppVersionInfo(versionName: '1.0.7', versionCode: 2007),
        latest: _sampleResult(notes: '优化大字号排版。').latest,
        hasUpdate: true,
      );
      expect(result.current.displayLabel, 'v1.0.7 (Build 7)');

      // 1.0/1.2 hit the Ahem wrap boundary on Build; 1.8 verifies large text.
      for (final scale in [1.0, 1.2, 1.8]) {
        await _pumpDialogHost(
          tester,
          size: const Size(320, 711),
          textScale: scale,
          theme: AppTheme.light,
          result: result,
          updateService: _FakeUpdateService(),
        );
        expect(tester.takeException(), isNull);
        final cardRight = _dialogCardRect(tester).right + 0.01;
        for (final (label, intact) in [
          ('v1.0.25 · Build\u00A025', RegExp(r'Build\s?25')),
          ('当前版本：v1.0.7 (Build\u00A07)', RegExp(r'\(Build\s?7\)')),
        ]) {
          final finder = find.text(label);
          final text = tester.widget<Text>(finder);
          expect(text.maxLines, isNull);
          expect(text.overflow, isNot(TextOverflow.ellipsis));
          expect(tester.getRect(finder).right, lessThanOrEqualTo(cardRight));
          final p = tester.renderObject<RenderParagraph>(
            find.descendant(of: finder, matching: find.byType(RichText)),
          );
          expect(p.textScaler.scale(10), closeTo(10 * scale, 0.01));
          final lines = <int, StringBuffer>{};
          for (var i = 0; i < label.length; i++) {
            final b = p.getBoxesForSelection(
              TextSelection(baseOffset: i, extentOffset: i + 1),
            );
            if (b.isNotEmpty) {
              lines
                  .putIfAbsent(b.first.top.round(), StringBuffer.new)
                  .write(label[i]);
            }
          }
          final rendered = [for (final s in lines.values) s.toString().trim()];
          expect(rendered.any(intact.hasMatch), isTrue);
          expect(rendered.where(RegExp(r'^\d+\)?$').hasMatch), isEmpty);
        }
        // Close this route so the next text scale opens a fresh dialog.
        Navigator.of(tester.element(find.byType(Dialog))).pop();
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsNothing);
      }
    },
  );

  testWidgets(
    'Permission verification and cached install lock exit, back, and browser until settled, then allow exit on denial',
    (tester) async {
      Completer<bool>? permissionCompleter;
      Completer<UpdateInstallStatus>? installCompleter;
      Completer<void>? browserCompleter;
      final service = _FakeUpdateService()
        ..onDownloadAndInstall = (_, _, _) async => const UpdateInstallResult(
          status: UpdateInstallStatus.permissionRequired,
          apkPath: '/fake/cache/FitRelay-2025.apk',
        );
      service.onCanInstallPackages = () {
        permissionCompleter = Completer<bool>();
        return permissionCompleter!.future;
      };
      service.onInstallCachedApk = (_, _) {
        installCompleter = Completer<UpdateInstallStatus>();
        return installCompleter!.future;
      };
      service.onOpenDownloadInBrowser = (_) {
        browserCompleter = Completer<void>();
        return browserCompleter!.future;
      };

      TextButton textButton(String label) => tester.widget<TextButton>(
        find.ancestor(of: find.text(label), matching: find.byType(TextButton)),
      );
      PopScope dialogPopScope() => tester.widget<PopScope>(
        find
            .ancestor(
              of: find.byType(Dialog),
              matching: find.byWidgetPredicate((w) => w is PopScope),
            )
            .first,
      );

      await _pumpDialogHost(
        tester,
        size: const Size(360, 720),
        textScale: 1.0,
        theme: AppTheme.light,
        result: _sampleResult(),
        updateService: service,
      );

      await tester.tap(find.text('立即更新'));
      await tester.pumpAndSettle();
      expect(find.text('需要安装权限'), findsOneWidget);
      expect(dialogPopScope().canPop, isTrue);

      // 1. Suspended permission verification blocks 稍后, system back, and browser.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('正在验证…'), findsOneWidget);
      expect(textButton('稍后').onPressed, isNull);
      expect(textButton('改用浏览器下载').onPressed, isNull);
      expect(dialogPopScope().canPop, isFalse);

      await tester.tap(find.text('稍后'));
      await tester.tap(find.text('改用浏览器下载'));
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byType(Dialog), findsOneWidget);
      expect(service.openedUrls, isEmpty);

      // Completing with permission denied re-enables exit and browser actions.
      permissionCompleter!.complete(false);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('update_permission_ungranted_notice')),
        findsOneWidget,
      );
      expect(textButton('稍后').onPressed, isNotNull);
      expect(textButton('改用浏览器下载').onPressed, isNotNull);
      expect(dialogPopScope().canPop, isTrue);

      // 2. Suspended cached-APK install blocks 稍后, system back, and browser,
      //    including same-frame taps before rebuild.
      await tester.tap(find.text('继续安装'));
      await tester.tap(find.text('稍后'));
      await tester.tap(find.text('改用浏览器下载'));
      await tester.pump();
      expect(service.installCachedCalls, 1);
      expect(find.byType(Dialog), findsOneWidget);
      expect(service.openedUrls, isEmpty);
      expect(find.text('正在验证…'), findsOneWidget);
      expect(textButton('稍后').onPressed, isNull);
      expect(textButton('改用浏览器下载').onPressed, isNull);
      expect(dialogPopScope().canPop, isFalse);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byType(Dialog), findsOneWidget);

      installCompleter!.complete(UpdateInstallStatus.permissionRequired);
      await tester.pumpAndSettle();
      expect(textButton('稍后').onPressed, isNotNull);
      expect(textButton('改用浏览器下载').onPressed, isNotNull);
      expect(dialogPopScope().canPop, isTrue);

      // 3. Opening browser locks concurrent install (including same-frame tap
      //    and resume while in flight).
      await tester.tap(find.text('改用浏览器下载'));
      await tester.tap(find.text('继续安装'));
      await tester.pump();
      expect(service.openedUrls, hasLength(1));
      expect(service.installCachedCalls, 1);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const ValueKey('update_primary_action')),
            )
            .onPressed,
        isNull,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(service.canInstallCalls, 1);
      expect(service.installCachedCalls, 1);

      browserCompleter!.complete();
      await tester.pumpAndSettle();

      // 4. After another denied verification, user can exit via 稍后 cleanly.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(dialogPopScope().canPop, isFalse);
      permissionCompleter!.complete(false);
      await tester.pumpAndSettle();
      expect(dialogPopScope().canPop, isTrue);

      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    },
  );
}
