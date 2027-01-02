import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/coach_memory.dart';
import '../../models/exercise_preferences.dart';
import '../../models/user_profile.dart';
import '../../services/account_preferences.dart';
import '../../services/api_client.dart';
import '../../services/environment_service.dart';
import '../../services/health_connect_service.dart';
import '../../services/local_store.dart';
import '../../services/update_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/update_dialog.dart';
import '../course_packs/course_packs_screen.dart';
import '../exercise_library/exercise_library_screen.dart';

class AccountScreen extends StatefulWidget {
  const AccountScreen({
    super.key,
    required this.onLogout,
    this.store,
    this.apiClient,
    this.updateService,
    this.healthService,
    this.requestWeatherLocationAccess,
  });

  final Future<void> Function() onLogout;
  final FitRelayStore? store;
  final ApiClient? apiClient;
  final UpdateService? updateService;
  final HealthConnectService? healthService;
  final Future<void> Function()? requestWeatherLocationAccess;

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen>
    with WidgetsBindingObserver {
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late final UpdateService _updateService =
      widget.updateService ?? UpdateService();
  late final HealthConnectService _healthService =
      widget.healthService ?? const MethodChannelHealthConnectService();

  UserProfile? _profile;
  List<CoachMemory> _memories = const [];
  ExercisePreferences _exercisePrefs = const ExercisePreferences();
  int _coursePackCount = 0;
  String _maskedApiKey = '未设置';
  String _versionLabel = '当前版本';
  bool _checkingUpdate = false;
  HealthConnectStatus _healthStatus = HealthConnectStatus.unavailable;
  HealthSnapshot? _healthSnapshot;
  bool _syncingHealth = false;
  bool _authorizingHealth = false;
  bool _healthCloudSharingEnabled = false;
  bool _savingHealthCloudSharing = false;
  int _healthCloudSharingSeq = 0;
  int _loadedAccountEpoch = AccountPreferences.currentEpoch;
  bool _weatherSyncEnabled = false;
  bool _savingWeatherSync = false;
  int _weatherSyncSeq = 0;
  int _loadSeq = 0;
  bool _loggingOut = false;
  int _healthLoadSeq = 0;

  bool get _isHealthFullyGranted =>
      _healthStatus.isAvailable &&
      _healthStatus.granted &&
      _healthStatus.grantedAll;

  bool get _isHealthPartial =>
      _healthStatus.isAvailable &&
      _healthStatus.granted &&
      !_healthStatus.grantedAll;

  bool get _isHealthPendingAccountConsent =>
      _healthStatus.isAvailable &&
      !_healthStatus.granted &&
      _healthStatus.needsAccountConsent;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FitRelayStore.revision.addListener(_handleStoreRevision);
    _load();
    unawaited(_loadVersion());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FitRelayStore.revision.removeListener(_handleStoreRevision);
    super.dispose();
  }

  void _handleStoreRevision() {
    if (mounted) _load();
  }

  bool _tabActive = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    final becameActive = active && !_tabActive;
    _tabActive = active;
    // Permissions or per-account consent can change in a different tab.
    if (becameActive) {
      unawaited(_refreshHealthData());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshHealthData());
    }
  }

  Future<void> _refreshHealthData({bool showFeedback = false}) async {
    if (_loggingOut) return;
    final epoch = AccountPreferences.currentEpoch;
    final requestSeq = ++_healthLoadSeq;
    if (showFeedback && mounted) {
      setState(() => _syncingHealth = true);
    }
    try {
      HealthConnectStatus status;
      try {
        status = await _healthService.getStatus();
      } catch (_) {
        status = HealthConnectStatus.unavailable;
      }
      if (!mounted ||
          _loggingOut ||
          epoch != AccountPreferences.currentEpoch ||
          requestSeq != _healthLoadSeq) {
        return;
      }

      if (!status.isAvailable || !status.granted) {
        setState(() {
          _healthStatus = status;
          _healthSnapshot = null;
        });
        if (showFeedback) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                status.needsAccountConsent
                    ? '本设备已开启健康权限，需确认允许当前账号读取'
                    : status.isAvailable
                    ? '尚未开启健康数据读取权限'
                    : '当前设备暂不支持 Health Connect',
              ),
              action: status.isAvailable
                  ? SnackBarAction(
                      label: status.needsAccountConsent ? '允许读取' : '去授权',
                      onPressed: status.needsAccountConsent
                          ? () => unawaited(_authorizeHealth())
                          : () => unawaited(_healthService.openSettings()),
                    )
                  : null,
            ),
          );
        }
        return;
      }

      // Clear previous snapshot if permissions narrowed so revoked metrics
      // never linger while fresh authorized metrics are being read.
      final previousStatus = _healthStatus;
      final narrowed =
          previousStatus.granted &&
          !status.grantedAll &&
          (previousStatus.grantedAll ||
              (previousStatus.grantedPermissions?.any(
                    (permission) => !status.allowsPermission(permission),
                  ) ??
                  false));
      setState(() {
        _healthStatus = status;
        if (narrowed) _healthSnapshot = null;
      });

      HealthSnapshot? snapshot;
      try {
        snapshot = await _healthService.readRecentSummary();
      } catch (_) {
        snapshot = null;
      }
      if (!mounted ||
          _loggingOut ||
          epoch != AccountPreferences.currentEpoch ||
          requestSeq != _healthLoadSeq) {
        return;
      }

      final freshSnapshot = (snapshot != null && snapshot.hasAnyData)
          ? snapshot
          : null;
      setState(() {
        _healthStatus = status;
        _healthSnapshot = freshSnapshot;
      });
      if (showFeedback) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              freshSnapshot != null ? '已同步最新健康数据' : '暂时没有可读取的已授权健康记录',
            ),
          ),
        );
      }
    } finally {
      if (showFeedback && mounted) {
        setState(() => _syncingHealth = false);
      }
    }
  }

  // An unavailable version channel must not delay the privacy controls.
  Future<void> _loadVersion() async {
    final version = await _updateService.currentVersion();
    if (mounted) setState(() => _versionLabel = version?.displayLabel ?? '开发版');
  }

  Future<void> _load() async {
    if (_loggingOut) return;
    final epoch = AccountPreferences.currentEpoch;
    final requestSeq = ++_loadSeq;
    final sharingSeq = _healthCloudSharingSeq;
    final weatherSeq = _weatherSyncSeq;
    final healthFuture = _refreshHealthData();
    final results = await Future.wait([
      _store.loadProfile(),
      _store.loadMemories(),
      SharedPreferences.getInstance(),
      _store.loadExercisePreferences(),
      _store.loadCoursePacks(),
      _store.loadWeatherSyncEnabled(),
      _store.loadHealthCloudSharingEnabled(),
    ]);
    if (!mounted ||
        _loggingOut ||
        epoch != AccountPreferences.currentEpoch ||
        requestSeq != _loadSeq) {
      return;
    }
    final prefs = results[2] as SharedPreferences;
    final masked = prefs.getString(AccountIdentity.keyHint) ?? '已登录';
    setState(() {
      final accountChanged = epoch != _loadedAccountEpoch;
      _loadedAccountEpoch = epoch;
      _profile = results[0] as UserProfile;
      _memories = results[1] as List<CoachMemory>;
      _maskedApiKey = masked;
      _exercisePrefs = results[3] as ExercisePreferences;
      _coursePackCount = (results[4] as List).length;
      if (accountChanged) {
        _savingWeatherSync = false;
        _weatherSyncSeq++;
      }
      if (accountChanged ||
          (!_savingWeatherSync && weatherSeq == _weatherSyncSeq)) {
        _weatherSyncEnabled = results[5] as bool;
      }
      if (accountChanged ||
          (!_savingHealthCloudSharing &&
              sharingSeq == _healthCloudSharingSeq)) {
        _healthCloudSharingEnabled = results[6] as bool;
      }
    });
    await healthFuture;
  }

  Future<void> _toggleHealthCloudSharing(bool next) async {
    if (_loggingOut || _savingHealthCloudSharing) return;
    final epoch = _loadedAccountEpoch;
    if (epoch != AccountPreferences.currentEpoch) {
      unawaited(_load());
      return;
    }
    AppHaptics.selection();
    _savingHealthCloudSharing = true;
    final opSeq = ++_healthCloudSharingSeq;
    try {
      var saved = false;
      try {
        saved = await _store.saveHealthCloudSharingEnabled(
          next,
          expectedEpoch: epoch,
        );
      } catch (_) {}
      if (!mounted || _loggingOut) return;
      if (epoch != AccountPreferences.currentEpoch) {
        unawaited(_load());
        return;
      }
      if (saved) {
        setState(() => _healthCloudSharingEnabled = next);
        return;
      }
      var persisted = _healthCloudSharingEnabled;
      try {
        persisted = await _store.loadHealthCloudSharingEnabled();
      } catch (_) {}
      if (!mounted || _loggingOut || epoch != AccountPreferences.currentEpoch) {
        return;
      }
      setState(() => _healthCloudSharingEnabled = persisted);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('设置保存失败，请重试')));
    } finally {
      if (opSeq == _healthCloudSharingSeq) _savingHealthCloudSharing = false;
    }
  }

  Future<void> _requestWeatherLocationAccess() =>
      widget.requestWeatherLocationAccess?.call() ??
      LiveEnvironmentService.ensureLocationAccess(requestPermission: true);

  Future<void> _toggleWeatherSync(bool next) async {
    if (_loggingOut || _savingWeatherSync) return;
    final epoch = _loadedAccountEpoch;
    if (epoch != AccountPreferences.currentEpoch) {
      unawaited(_load());
      return;
    }
    AppHaptics.selection();
    _savingWeatherSync = true;
    final opSeq = ++_weatherSyncSeq;
    bool stale() {
      if (_loggingOut || opSeq != _weatherSyncSeq) return true;
      if (epoch == AccountPreferences.currentEpoch) return false;
      if (_loadedAccountEpoch != AccountPreferences.currentEpoch) {
        unawaited(_load());
      }
      return true;
    }

    try {
      if (next) {
        try {
          await _requestWeatherLocationAccess();
        } catch (error) {
          if (!mounted || stale()) return;
          final message = error is EnvironmentException
              ? error.message
              : '定位权限不可用，已保持关闭';
          setState(() => _weatherSyncEnabled = false);
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(message)));
          return;
        }
        if (!mounted || stale()) return;
      }

      var saved = false;
      try {
        saved = await _store.saveWeatherSyncEnabled(next, expectedEpoch: epoch);
      } catch (_) {}
      if (!mounted || stale()) return;
      if (saved) {
        setState(() => _weatherSyncEnabled = next);
        return;
      }
      var persisted = _weatherSyncEnabled;
      try {
        persisted = await _store.loadWeatherSyncEnabled();
      } catch (_) {}
      if (!mounted || stale()) return;
      setState(() => _weatherSyncEnabled = persisted);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('设置保存失败，请重试')));
    } finally {
      if (opSeq == _weatherSyncSeq) _savingWeatherSync = false;
    }
  }

  Future<void> _authorizeHealth() async {
    if (_authorizingHealth || _loggingOut) return;
    _authorizingHealth = true;
    try {
      await authorizeHealthConnectWithConsent(
        context: context,
        healthService: _healthService,
        onRefresh: _refreshHealthData,
        getCurrentStatus: () => _healthStatus,
        isStale: () => _loggingOut,
      );
    } finally {
      _authorizingHealth = false;
    }
  }

  Future<void> _syncHealthNow() async {
    if (_syncingHealth) return;
    await _refreshHealthData(showFeedback: true);
  }

  Future<void> _checkForUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final result = await _updateService.checkForUpdate(ignoreSkipped: true);
      if (!mounted) return;
      if (result == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('当前环境暂不支持自动检查更新')));
        return;
      }
      if (result.hasUpdate) {
        await showUpdateDialog(
          context,
          result: result,
          updateService: _updateService,
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('当前已是最新版本（${result.current.displayLabel}）')),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.toString().replaceFirst('Exception: ', '')),
        ),
      );
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _editProfile() async {
    if (_loggingOut) return;
    final epoch = _loadedAccountEpoch;
    final current = _profile ?? UserProfile();

    final saved = await showModalBottomSheet<UserProfile>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.colors.panel,
      builder: (_) => _ProfileEditorSheet(initialProfile: current),
    );
    if (saved == null ||
        !mounted ||
        _loggingOut ||
        epoch != AccountPreferences.currentEpoch) {
      return;
    }
    await _store.saveProfile(saved);
    await _load();
  }

  Future<void> _addOrEditMemory([CoachMemory? existing]) async {
    final result = await showCoachMemoryDialog(context, existing: existing);
    if (result == null) return;
    await _store.saveMemory(result);
    if (!mounted) return;
    await _load();
  }

  Future<void> _exportJson() async {
    final jsonText = await _store.exportAllAsJson();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('导出训练数据'),
        content: SizedBox(
          width: double.maxFinite,
          height: 260,
          child: SingleChildScrollView(
            child: SelectableText(
              jsonText,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: jsonText));
              if (!dialogContext.mounted) return;
              Navigator.pop(dialogContext);
              if (!mounted) return;
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('训练数据已复制到剪贴板')));
            },
            child: const Text('复制内容'),
          ),
        ],
      ),
    );
  }

  Future<void> _clearData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空全部训练数据？'),
        content: const Text('将删除所有训练历史、动作能力、教练记忆和当前恢复进度，操作不可撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text('确认清空', style: TextStyle(color: context.colors.danger)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _store.clearAllData(keepLogin: true);
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已清空训练数据')));
  }

  ({String label, Color fg, Color bg}) _healthBadge(BuildContext context) {
    final c = context.colors;
    if (_healthStatus.availability == HealthConnectAvailability.unavailable) {
      return (label: '不可用', fg: c.muted, bg: c.panelSoft);
    }
    if (_healthStatus.availability ==
        HealthConnectAvailability.updateRequired) {
      return (label: '需更新', fg: c.amber, bg: c.amberSoft);
    }
    if (_isHealthPendingAccountConsent) {
      return (label: '待当前账号确认', fg: c.amber, bg: c.amberSoft);
    }
    if (!_healthStatus.granted) {
      return (label: '未授权', fg: c.muted, bg: c.panelSoft);
    }
    if (_isHealthPartial) {
      return (label: '部分授权', fg: c.amber, bg: c.amberSoft);
    }
    return (label: '已授权', fg: c.sage, bg: c.sageSoft);
  }

  String _healthSubtitle() {
    if (_healthStatus.availability == HealthConnectAvailability.unavailable) {
      return '当前设备未安装或不支持 Health Connect';
    }
    if (_healthStatus.availability ==
        HealthConnectAvailability.updateRequired) {
      return '需要更新 Health Connect 应用以启用同步';
    }
    if (_isHealthPendingAccountConsent) {
      return '本设备已授予系统健康权限，但当前账号尚未开启读取；确认后仅同步当前已授权数据';
    }
    if (!_healthStatus.granted) {
      return '未开启读取权限。授权后可同步睡眠、运动、步数与静息心率';
    }
    final snapshot = _healthSnapshot;
    final parts = <String>[
      if (snapshot?.sleep != null) '睡眠 ${snapshot!.sleep!.formattedDuration}',
      if (snapshot != null && snapshot.workoutsLast7DaysCount > 0)
        '近 7 天运动 ${snapshot.workoutsLast7DaysCount} 次',
      if (snapshot?.stepsToday != null) '今日 ${snapshot!.stepsToday} 步',
      if (snapshot?.restingHeartRateBpm != null)
        '静息心率 ${snapshot!.restingHeartRateBpm} bpm',
      if (snapshot?.activeCaloriesToday != null)
        '活动消耗 ${snapshot!.activeCaloriesToday} kcal',
    ];
    if (_isHealthPartial) {
      return parts.isEmpty
          ? '已开启部分读取权限，当前无已授权的新记录，可点击补充授权'
          : '已开启部分权限 · ${parts.join(' · ')}';
    }
    return parts.isEmpty ? '已授权，暂无近期可读取记录' : parts.join(' · ');
  }

  String _healthCloudSharingSubtitle() {
    const detail =
        '随练服务器及 AI 服务会收到已授权的睡眠、运动统计、步数、静息心率、活动热量摘要，不含运动名称，用于教练问候与训练计划。';
    if (!_healthCloudSharingEnabled) return '已关闭，健康数据仅在本机使用。开启后，$detail';
    if (_healthStatus.isAvailable && _healthStatus.granted) {
      return '已开启，$detail';
    }
    final reason = !_healthStatus.isAvailable
        ? '当前设备无法使用 Health Connect'
        : _isHealthPendingAccountConsent
        ? '当前账号尚未确认健康读取权限'
        : '尚未完成当前账号健康授权';
    return '已开启，暂未生效。$reason，暂不发送。生效后，$detail';
  }

  Widget _healthActions() {
    const padding = EdgeInsets.symmetric(horizontal: 12, vertical: 8);
    const gap = 10.0;
    final syncLabel = _syncingHealth ? '同步中…' : '立即同步';
    final sync = _syncingHealth ? null : _syncHealthNow;
    const settingsLabel = '健康管理设置';
    Widget outlined(String label, VoidCallback? onPressed) => TactilePress(
      haptic: true,
      enabled: onPressed != null,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(48),
          padding: padding,
        ),
        child: Text(label, textAlign: TextAlign.center),
      ),
    );

    final settings = outlined(settingsLabel, _healthService.openSettings);
    if (!_healthStatus.isAvailable) return settings;

    final primaryLabel = _isHealthFullyGranted
        ? syncLabel
        : _isHealthPartial
        ? '补充授权'
        : _isHealthPendingAccountConsent
        ? '允许当前账号读取'
        : '授权读取健康数据';
    final primaryAction = _isHealthFullyGranted ? sync : _authorizeHealth;
    final primary = TactilePress(
      haptic: true,
      enabled: primaryAction != null,
      child: FilledButton(
        onPressed: primaryAction,
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(48),
          padding: padding,
        ),
        child: Text(primaryLabel, textAlign: TextAlign.center),
      ),
    );
    final secondary = _isHealthPartial ? outlined(syncLabel, sync) : settings;

    return LayoutBuilder(
      builder: (context, constraints) {
        final theme = Theme.of(context);
        final available =
            (constraints.maxWidth - gap) / 2 - padding.horizontal - 4;
        bool fits(String label, ButtonStyle? style) =>
            AppTextStyles.singleLineWidth(
              context,
              label,
              style?.textStyle?.resolve({}) ?? const TextStyle(fontSize: 16),
            ) <=
            available;
        final twoUp =
            fits(primaryLabel, theme.filledButtonTheme.style) &&
            fits(
              _isHealthPartial ? syncLabel : settingsLabel,
              theme.outlinedButtonTheme.style,
            );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (twoUp)
              Row(
                children: [
                  Expanded(child: primary),
                  const SizedBox(width: gap),
                  Expanded(child: secondary),
                ],
              )
            else ...[
              primary,
              const SizedBox(height: gap),
              secondary,
            ],
            if (_isHealthPartial) ...[const SizedBox(height: gap), settings],
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => TrainingViewport(
    singlePane: true,
    child: LayoutBuilder(
      builder: (context, box) => _page(
        context,
        ((box.maxWidth - MediaQuery.paddingOf(context).horizontal - 760) / 2)
            .clamp(0.0, double.infinity),
      ),
    ),
  );

  _AccountGroup? _expanded;

  Widget _page(BuildContext context, double inset) {
    final c = context.colors;
    final profile = _profile;
    final divider = Divider(height: 1, color: c.line, indent: 34);
    Widget group(_AccountGroup section, String value, WidgetBuilder details) {
      final open = _expanded == section;
      return _SettingsDisclosure(
        section: section,
        value: value,
        expanded: open,
        details: details,
        onTap: () => setState(() => _expanded = open ? null : section),
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('个人中心')),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(inset + 20, 10, inset + 20, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StaggeredEntrance(
                index: 0,
                child: _ProfilePoster(
                  header: AccountProfileHeader(
                    subtitle: profile == null
                        ? '完善身高体重与训练偏好，推荐更贴合你'
                        : '${profile.sex} · ${profile.heightCm} cm · ${profile.weightKg} kg · ${profile.experience}',
                    onEdit: _editProfile,
                  ),
                  shortcuts: [
                    (
                      title: '我的课程包',
                      count: _coursePackCount,
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => CoursePacksScreen(
                            store: _store,
                            apiClient: widget.apiClient,
                          ),
                        ),
                      ),
                    ),
                    (
                      title: '常做动作',
                      count: _exercisePrefs.frequentCount,
                      onTap: () => _openExercises('frequent'),
                    ),
                    (
                      title: '不喜欢的动作',
                      count: _exercisePrefs.dislikedCount,
                      onTap: () => _openExercises('disliked'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              StaggeredEntrance(
                index: 1,
                child: Column(
                  children: [
                    group(
                      _AccountGroup.memory,
                      '${_memories.length} 条',
                      _memoryDetails,
                    ),
                    divider,
                    group(
                      _AccountGroup.health,
                      '${_healthBadge(context).label}  ·  天气${_weatherSyncEnabled ? '已开启' : '已关闭'}',
                      _healthDetails,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              StaggeredEntrance(
                index: 2,
                child: Column(
                  children: [
                    const _AppearancePicker(),
                    divider,
                    _SettingsRow(
                      icon: Icons.system_update_alt_rounded,
                      title: '检查更新',
                      value: _versionLabel,
                      trailing: _checkingUpdate
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              Icons.chevron_right_rounded,
                              color: c.muted,
                              size: 20,
                            ),
                      onTap: _checkingUpdate ? null : _checkForUpdate,
                    ),
                    divider,
                    group(_AccountGroup.privacy, '导出与清空', _privacyDetails),
                    divider,
                    group(_AccountGroup.connection, '访问密钥', _connectionDetails),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openExercises(String filter) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ExerciseLibraryScreen(
          initialPreferenceFilter: filter,
          store: _store,
        ),
      ),
    );
  }

  Widget _healthDetails(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.favorite_outline_rounded, size: 20, color: c.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Wrap the status badge below the full title
                  // on narrow/large-text screens instead of
                  // truncating the product name.
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'Android Health Connect',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: context.colors.text,
                        ),
                      ),
                      Builder(
                        builder: (context) {
                          final badge = _healthBadge(context);
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: badge.bg,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              badge.label,
                              style: TextStyle(
                                color: badge.fg,
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _healthSubtitle(),
                    style: TextStyle(
                      color: context.colors.muted,
                      fontSize: 12,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _healthActions(),
        const SizedBox(height: 12),
        Divider(height: 1, color: context.colors.line),
        SwitchListTile(
          key: const ValueKey('health_cloud_sharing_switch'),
          contentPadding: EdgeInsets.zero,
          thumbColor: WidgetStateProperty.resolveWith((s) {
            final base = s.contains(WidgetState.selected)
                ? c.onAccent
                : c.textSecondary;
            return s.contains(WidgetState.disabled)
                ? base.withValues(alpha: 0.5)
                : base;
          }),
          trackColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected)
                ? (s.contains(WidgetState.disabled)
                      ? c.accent.withValues(alpha: 0.45)
                      : c.accent)
                : c.panelSoft,
          ),
          trackOutlineColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected)
                ? Colors.transparent
                : (s.contains(WidgetState.disabled)
                      ? c.muted.withValues(alpha: 0.5)
                      : c.muted),
          ),
          title: Text(
            '让在线教练参考健康摘要',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          subtitle: Text(
            _healthCloudSharingSubtitle(),
            style: TextStyle(color: c.muted, fontSize: 12, height: 1.4),
          ),
          value: _healthCloudSharingEnabled,
          onChanged: _loggingOut ? null : _toggleHealthCloudSharing,
        ),
        Divider(height: 1, color: c.line),
        SwitchListTile(
          key: const ValueKey('weather_sync_switch'),
          contentPadding: EdgeInsets.zero,
          title: Text(
            '本地天气参考',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: context.colors.text,
            ),
          ),
          subtitle: Text(
            '用大致位置查询天气。在线教练只会收到天气，不含坐标。关闭后清除缓存。',
            style: TextStyle(color: context.colors.muted, fontSize: 12),
          ),
          value: _weatherSyncEnabled,
          onChanged: _loggingOut ? null : _toggleWeatherSync,
        ),
      ],
    );
  }

  Widget _memoryDetails(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _memories.isEmpty
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  '暂无长期记忆。偏好、身体限制或训练习惯都可以添加，删除后立即不参与后续计划。',
                  style: TextStyle(
                    color: context.colors.muted,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
              )
            : Column(
                children: [
                  for (var i = 0; i < _memories.length; i++) ...[
                    if (i > 0) Divider(height: 1, color: context.colors.line),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        children: [
                          Text(
                            _memories[i].type.label,
                            style: TextStyle(
                              color: context.colors.accent,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _memories[i].content,
                              style: TextStyle(
                                fontSize: 13,
                                color: context.colors.text,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '编辑记忆',
                            icon: Icon(
                              Icons.edit_outlined,
                              size: 17,
                              color: context.colors.muted,
                            ),
                            onPressed: () => _addOrEditMemory(_memories[i]),
                          ),
                          IconButton(
                            tooltip: '删除记忆',
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              size: 17,
                              color: context.colors.danger,
                            ),
                            onPressed: () async {
                              await _store.deleteMemory(_memories[i].id);
                              await _load();
                            },
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _addOrEditMemory(),
            icon: const Icon(Icons.add_rounded, size: 19),
            label: const Text('添加记忆'),
          ),
        ),
      ],
    );
  }

  Widget _privacyDetails(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsRow(
          title: '导出训练数据',
          subtitle: '包含资料、记忆、训练记录和动作能力',
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: context.colors.muted,
          ),
          onTap: _exportJson,
        ),
        Divider(height: 1, color: context.colors.line),
        _SettingsRow(
          title: '清空全部训练数据',
          titleColor: context.colors.danger,
          subtitle: '重置历史、记忆与恢复进度',
          trailing: Icon(
            Icons.chevron_right_rounded,
            color: context.colors.danger,
          ),
          onTap: _clearData,
        ),
        Divider(height: 1, color: context.colors.line),
        const _SettingsRow(
          title: '隐私说明',
          subtitle:
              '开启天气后，天气服务会收到大致位置。在线教练只会收到天气，不含坐标。健康数据默认仅在本机使用。开启在线健康摘要后，随练服务器及 AI 服务会收到不含运动名称的摘要。语音仅用于即时转写，不保存录音。',
        ),
      ],
    );
  }

  Widget _connectionDetails(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingsRow(title: '当前访问密钥', subtitle: _maskedApiKey),
        Divider(height: 1, color: context.colors.line),
        _SettingsRow(
          title: '服务端地址',
          subtitle: widget.apiClient?.baseUrl ?? _updateService.baseUrl,
        ),
        const SizedBox(height: 6),
        OutlinedButton(
          onPressed: _loggingOut
              ? null
              : () async {
                  setState(() => _loggingOut = true);
                  try {
                    await widget.onLogout();
                    if (context.mounted) {
                      Navigator.of(context).popUntil((route) => route.isFirst);
                    }
                  } finally {
                    if (mounted) {
                      setState(() => _loggingOut = false);
                    }
                  }
                },
          child: const Text('退出并更换访问密钥'),
        ),
      ],
    );
  }
}

enum _AccountGroup {
  memory('教练记忆', Icons.auto_awesome_outlined),
  health('健康与天气', Icons.monitor_heart_outlined),
  privacy('数据与隐私', Icons.shield_outlined),
  connection('账号与连接', Icons.key_outlined);

  const _AccountGroup(this.title, this.icon);
  final String title;
  final IconData icon;
}

class _SettingsDisclosure extends StatefulWidget {
  const _SettingsDisclosure({
    required this.section,
    required this.value,
    required this.expanded,
    required this.details,
    required this.onTap,
  });
  final _AccountGroup section;
  final String value;
  final bool expanded;
  final WidgetBuilder details;
  final VoidCallback onTap;

  @override
  State<_SettingsDisclosure> createState() => _SettingsDisclosureState();
}

class _SettingsDisclosureState extends State<_SettingsDisclosure> {
  bool _revealOnOpen = false;

  // Only scroll on an explicit open. Health updates or adding a memory must
  // not pull an already open group away from the user's reading position.
  void _reveal() {
    if (!mounted || !widget.expanded || !_revealOnOpen) return;
    _revealOnOpen = false;
    final box = context.findRenderObject() as RenderBox;
    final viewport = RenderAbstractViewport.of(box);
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    if (top >= 0 && top + box.size.height <= viewport.paintBounds.height) {
      return;
    }
    Scrollable.ensureVisible(
      context,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppMotion.short,
      curve: AppMotion.standard,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppMotion.short;
    final expanded = widget.expanded;
    final body = expanded
        ? Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: widget.details(context),
          )
        : const SizedBox(width: double.infinity);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: expanded,
          child: _SettingsRow(
            title: widget.section.title,
            icon: widget.section.icon,
            value: expanded ? null : widget.value,
            trailing: AnimatedRotation(
              duration: duration,
              turns: expanded ? .5 : 0,
              child: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 20,
                color: expanded ? c.accent : c.muted,
              ),
            ),
            onTap: () {
              _revealOnOpen = !expanded;
              widget.onTap();
              if (_revealOnOpen && duration == Duration.zero) {
                WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
              }
            },
          ),
        ),
        if (duration == Duration.zero)
          body
        else
          AnimatedSize(
            duration: duration,
            alignment: Alignment.topCenter,
            curve: AppMotion.standard,
            onEnd: _reveal,
            child: body,
          ),
      ],
    );
  }
}

class _AppearancePicker extends StatelessWidget {
  const _AppearancePicker();

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final label = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.contrast_rounded, size: 21, color: c.text),
        const SizedBox(width: 13),
        Text(
          '外观模式',
          style: TextStyle(
            color: c.text,
            fontWeight: FontWeight.w700,
            fontSize: 15,
          ),
        ),
      ],
    );
    final picker = ValueListenableBuilder<ThemeMode>(
      valueListenable: AppThemeController.mode,
      builder: (context, mode, _) => Container(
        decoration: BoxDecoration(
          color: c.panelSoft,
          borderRadius: BorderRadius.circular(24),
        ),
        padding: const EdgeInsets.all(3),
        child: Wrap(
          children: [
            for (final option in const [
              (mode: ThemeMode.dark, label: '深色'),
              (mode: ThemeMode.light, label: '浅色'),
              (mode: ThemeMode.system, label: '跟随系统'),
            ])
              Semantics(
                selected: mode == option.mode,
                button: true,
                child: TactilePress(
                  haptic: true,
                  child: AnimatedContainer(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : AppMotion.short,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(22),
                      color: mode == option.mode ? c.text : Colors.transparent,
                    ),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(22),
                        onTap: () => AppThemeController.setMode(option.mode),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Text(
                            option.label,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: mode == option.mode
                                  ? c.background
                                  : c.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: double.infinity,
          child: Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [label, picker],
          ),
        ),
      ),
    );
  }
}

typedef _ProfileShortcut = ({String title, int count, VoidCallback onTap});

class _ProfilePoster extends StatelessWidget {
  const _ProfilePoster({required this.header, required this.shortcuts});
  final Widget header;
  final List<_ProfileShortcut> shortcuts;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(16),
    child: Stack(
      children: [
        Positioned.fill(
          child: ColoredBox(
            color: const Color(0xFF101010),
            child: Align(
              alignment: Alignment.centerRight,
              child: FractionallySizedBox(
                widthFactor: .78,
                heightFactor: 1,
                child: Image.asset(
                  'assets/today/cover.webp',
                  fit: BoxFit.cover,
                  alignment: const Alignment(.1, -.6),
                  excludeFromSemantics: true,
                ),
              ),
            ),
          ),
        ),
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  Color(0xFF101010),
                  Color(0xFA101010),
                  Color(0x40101010),
                  Color(0x20101010),
                ],
                stops: [0, .22, .69, 1],
              ),
            ),
          ),
        ),
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x22000000),
                  Color(0x40101010),
                  Color(0xED101010),
                  Color(0xFF101010),
                ],
                stops: [0, .36, .82, 1],
              ),
            ),
          ),
        ),
        Material(
          color: Colors.transparent,
          child: LayoutBuilder(
            builder: (context, box) {
              final tall =
                  box.maxWidth >= 640 &&
                  MediaQuery.sizeOf(context).height >= 930;
              return Column(
                children: [
                  Padding(
                    padding: tall
                        ? const EdgeInsets.fromLTRB(28, 28, 28, 0)
                        : const EdgeInsets.fromLTRB(16, 18, 12, 0),
                    child: header,
                  ),
                  SizedBox(height: tall ? 106 : 34),
                  Padding(
                    padding: EdgeInsets.fromLTRB(8, 0, 8, tall ? 18 : 10),
                    child: _ProfileLinks(shortcuts: shortcuts),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    ),
  );
}

class _ProfileLinks extends StatelessWidget {
  const _ProfileLinks({required this.shortcuts});
  final List<_ProfileShortcut> shortcuts;
  static const _labelStyle = TextStyle(
    color: Colors.white,
    fontSize: 12,
    fontWeight: FontWeight.w600,
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final space = (box.maxWidth - shortcuts.length + 1) / shortcuts.length;
      final stacked = shortcuts.any(
        (item) =>
            AppTextStyles.singleLineWidth(context, item.title, _labelStyle) +
                8 >
            space,
      );
      if (stacked) {
        return Column(
          children: [for (final item in shortcuts) _link(item, stacked: true)],
        );
      }
      return Row(
        children: [
          for (int i = 0; i < shortcuts.length; i++) ...[
            if (i > 0)
              const SizedBox(
                height: 34,
                child: VerticalDivider(color: Colors.white24, width: 1),
              ),
            Expanded(child: _link(shortcuts[i], stacked: false)),
          ],
        ],
      );
    },
  );

  Widget _link(_ProfileShortcut item, {required bool stacked}) {
    final label = Text(item.title, style: _labelStyle);
    final number = Text(
      '${item.count}',
      style: TextStyle(
        fontSize: stacked ? 17 : 28,
        height: 1.12,
        fontWeight: FontWeight.w900,
        fontStyle: FontStyle.italic,
        color: Colors.white,
        fontFeatures: AppTextStyles.tabular,
      ),
    );
    final content = stacked
        ? Row(
            children: [
              Expanded(child: label),
              number,
              const SizedBox(width: 6),
              const Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: Colors.white70,
              ),
            ],
          )
        : Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(width: 14),
                  Flexible(
                    child: FittedBox(fit: BoxFit.scaleDown, child: number),
                  ),
                  const Padding(
                    padding: EdgeInsets.only(top: 3, left: 2),
                    child: Icon(
                      Icons.arrow_outward_rounded,
                      size: 12,
                      color: Colors.white70,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              label,
            ],
          );
    return Semantics(
      button: true,
      label: '${item.title}，${item.count} 个',
      child: TactilePress(
        haptic: true,
        child: InkWell(
          onTap: item.onTap,
          borderRadius: BorderRadius.circular(12),
          child: ExcludeSemantics(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: stacked ? 10 : 3,
                vertical: 8,
              ),
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}

class AccountProfileHeader extends StatelessWidget {
  const AccountProfileHeader({
    super.key,
    required this.subtitle,
    required this.onEdit,
  });

  final String subtitle;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    const regularTitleStyle = TextStyle(
      fontSize: 17,
      fontWeight: FontWeight.w800,
      color: Colors.white,
      shadows: [Shadow(blurRadius: 8, color: Colors.black)],
    );
    const subtitleStyle = TextStyle(
      color: Colors.white,
      shadows: [Shadow(blurRadius: 8, color: Colors.black)],
      fontSize: 12,
      fontFeatures: AppTextStyles.tabular,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final editStyle =
            Theme.of(context).textButtonTheme.style?.textStyle?.resolve({}) ??
            const TextStyle(fontSize: 14, fontWeight: FontWeight.w600);
        double width(String text, TextStyle style) =>
            AppTextStyles.singleLineWidth(context, text, style);
        const title = '我的训练档案';
        final editWidth = (width('编辑', editStyle) + 24).clamp(
          48.0,
          double.infinity,
        );
        final available = constraints.maxWidth - 42 - 14 - 8 - editWidth;
        final compact =
            width(title, regularTitleStyle) > available ||
            width(subtitle, subtitleStyle) > available;
        final heading = Text(
          title,
          style: compact
              ? regularTitleStyle.copyWith(fontSize: 15)
              : regularTitleStyle,
        );
        final details = Text(
          compact
              ? AppTextStyles.groupedLines(
                  context,
                  subtitle.split(' · '),
                  subtitleStyle,
                  constraints.maxWidth,
                )
              : subtitle,
          style: subtitleStyle,
        );
        final row = Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(compact ? 9 : 12),
              child: Image.asset(
                'assets/branding/fitrelay.png',
                key: const ValueKey('account_app_icon'),
                width: compact ? 32 : 42,
                height: compact ? 32 : 42,
                excludeFromSemantics: true,
              ),
            ),
            SizedBox(width: compact ? 8 : 14),
            Expanded(
              child: compact
                  ? FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: heading,
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [heading, const SizedBox(height: 3), details],
                    ),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: onEdit,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                backgroundColor: Colors.black54,
                shape: const StadiumBorder(
                  side: BorderSide(color: Colors.white30),
                ),
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 6 : 12,
                  vertical: 4,
                ),
                visualDensity: VisualDensity.standard,
                tapTargetSize: MaterialTapTargetSize.padded,
                minimumSize: const Size(48, 32),
              ),
              child: const Text('编辑'),
            ),
          ],
        );
        if (!compact) return row;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [row, const SizedBox(height: 6), details],
        );
      },
    );
  }
}

// Owns its text controllers so they remain valid throughout keyboard dismissal
// and the bottom-sheet pop transition until the route finishes unmounting.
class _ProfileEditorSheet extends StatefulWidget {
  const _ProfileEditorSheet({required this.initialProfile});

  final UserProfile initialProfile;

  @override
  State<_ProfileEditorSheet> createState() => _ProfileEditorSheetState();
}

class _ProfileEditorSheetState extends State<_ProfileEditorSheet> {
  late String _sex;
  late String _experience;
  late String _limitation;
  late String _environment;
  late final TextEditingController _heightController;
  late final TextEditingController _weightController;
  late final TextEditingController _noteController;

  @override
  void initState() {
    super.initState();
    final current = widget.initialProfile;
    _sex = current.sex;
    _experience = current.experience;
    _limitation = current.limitation;
    _environment = current.defaultEnvironment;
    _heightController = TextEditingController(text: '${current.heightCm}');
    _weightController = TextEditingController(text: '${current.weightKg}');
    _noteController = TextEditingController(
      text: current.spokenIntroduction ?? '',
    );
  }

  @override
  void dispose() {
    _heightController.dispose();
    _weightController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  void _submit() {
    final current = widget.initialProfile;
    final height = (int.tryParse(_heightController.text) ?? current.heightCm)
        .clamp(120, 220);
    final weight = (int.tryParse(_weightController.text) ?? current.weightKg)
        .clamp(35, 200);
    final note = _noteController.text.trim();
    Navigator.pop(
      context,
      current.copyWith(
        sex: _sex,
        heightCm: height,
        weightKg: weight,
        experience: _experience,
        limitation: _limitation,
        defaultEnvironment: _environment,
        spokenIntroduction: note.isEmpty ? null : note,
        clearSpokenIntroduction: note.isEmpty,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 12, 22, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '编辑基础资料',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                children: ['男', '女'].map((value) {
                  return ChoiceChip(
                    label: Text(value),
                    selected: _sex == value,
                    onSelected: (_) => setState(() => _sex = value),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _heightController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: '身高 (cm)'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: _weightController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: '体重 (kg)'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '训练经验',
                style: TextStyle(color: context.colors.muted, fontSize: 12),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: ['刚开始', '练过一阵', '比较熟悉'].map((value) {
                  return ChoiceChip(
                    label: Text(value),
                    selected: _experience == value,
                    onSelected: (_) => setState(() => _experience = value),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              Text(
                '训练环境',
                style: TextStyle(color: context.colors.muted, fontSize: 12),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: ['商业健身房', '居家训练', '其他'].map((value) {
                  return ChoiceChip(
                    label: Text(value),
                    selected: _environment == value,
                    onSelected: (_) => setState(() => _environment = value),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              Text(
                '需要避开的部位',
                style: TextStyle(color: context.colors.muted, fontSize: 12),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: UserProfile.limitationOptions.map((value) {
                  return ChoiceChip(
                    label: Text(value),
                    selected: _limitation == value,
                    onSelected: (_) => setState(() => _limitation = value),
                  );
                }).toList(),
              ),
              const SizedBox(height: 8),
              // Show the actual tag-filtering effect and boundary for the selected limitation.
              Container(
                key: const ValueKey('profile_limitation_hint'),
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: context.colors.panelSoft,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: context.colors.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${_limitation.trim().isEmpty ? '暂无' : _limitation.trim()} · ${UserProfile.limitationDescriptionFor(_limitation)}',
                      style: TextStyle(
                        color: context.colors.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      UserProfile.limitationScopeNotice,
                      style: TextStyle(
                        color: context.colors.muted,
                        fontSize: 12,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _noteController,
                maxLines: 2,
                decoration: const InputDecoration(labelText: '目标与偏好备注'),
              ),
              const SizedBox(height: 16),
              FilledButton(onPressed: _submit, child: const Text('保存资料')),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.title,
    this.icon,
    this.subtitle,
    this.value,
    this.titleColor,
    this.trailing,
    this.onTap,
  });

  final String title;
  final IconData? icon;
  final String? subtitle;
  final String? value;
  final Color? titleColor;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 60),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 21, color: c.text),
              const SizedBox(width: 13),
            ],
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: titleColor ?? c.text,
                        ),
                      ),
                      if (value != null)
                        Text(
                          value!,
                          style: TextStyle(
                            color: c.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                    ],
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      subtitle!,
                      style: TextStyle(
                        color: c.textSecondary,
                        fontSize: 13,
                        height: 1.55,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
          ],
        ),
      ),
    );
    if (onTap == null) return content;
    return InkWell(onTap: onTap, child: content);
  }
}

Future<CoachMemory?> showCoachMemoryDialog(
  BuildContext context, {
  CoachMemory? existing,
}) {
  return showDialog<CoachMemory>(
    context: context,
    builder: (_) => _CoachMemoryDialog(existing: existing),
  );
}

class _CoachMemoryDialog extends StatefulWidget {
  const _CoachMemoryDialog({this.existing});

  final CoachMemory? existing;

  @override
  State<_CoachMemoryDialog> createState() => _CoachMemoryDialogState();
}

class _CoachMemoryDialogState extends State<_CoachMemoryDialog> {
  static const double _compactBodyMaxHeight = 230;

  late MemoryType _type;
  late final TextEditingController _controller;
  late bool _canSave;

  @override
  void initState() {
    super.initState();
    _type = widget.existing?.type ?? MemoryType.preference;
    _controller = TextEditingController(text: widget.existing?.content ?? '');
    _canSave = _controller.text.trim().isNotEmpty;
    _controller.addListener(_handleTextChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_handleTextChanged);
    _controller.dispose();
    super.dispose();
  }

  void _handleTextChanged() {
    final nextCanSave = _controller.text.trim().isNotEmpty;
    if (nextCanSave != _canSave) {
      setState(() => _canSave = nextCanSave);
    }
  }

  void _submit() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final existing = widget.existing;
    Navigator.pop(
      context,
      existing?.copyWith(type: _type, content: text, updatedAtMs: now) ??
          CoachMemory(
            id: 'mem_$now',
            type: _type,
            content: text,
            source: 'user',
            confidence: 1.0,
            status: 'confirmed',
            createdAtMs: now,
            updatedAtMs: now,
          ),
    );
  }

  String _hintFor(MemoryType type) => switch (type) {
    MemoryType.preference => '例如：偏好器械',
    MemoryType.constraint => '例如：膝盖不适',
    MemoryType.habit => '例如：习惯早练',
    MemoryType.context => '例如：居家训练',
    MemoryType.communication => '例如：回复简短',
  };

  Widget _buildTypeChips(AppPalette c) => Wrap(
    spacing: 6,
    runSpacing: 2,
    children: MemoryType.values.map((candidate) {
      final selected = _type == candidate;
      return ChoiceChip(
        label: Text(candidate.label),
        selected: selected,
        showCheckmark: false,
        materialTapTargetSize: MaterialTapTargetSize.padded,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        labelPadding: const EdgeInsets.symmetric(horizontal: 2),
        side: BorderSide(color: selected ? c.text : c.line),
        onSelected: (_) => setState(() => _type = candidate),
      );
    }).toList(),
  );

  Widget _buildCompactTypeSelector(
    AppPalette c,
    double menuMaxHeight,
  ) => Material(
    color: c.panelSoft,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(AppRadius.md),
      side: BorderSide(color: c.line),
    ),
    clipBehavior: Clip.antiAlias,
    child: PopupMenuButton<MemoryType>(
      key: const ValueKey('coach_memory_type_selector'),
      initialValue: _type,
      requestFocus: false,
      tooltip: '选择记忆类型',
      color: c.panel,
      offset: const Offset(0, -56),
      constraints: BoxConstraints(
        minWidth: 168,
        maxWidth: 240,
        maxHeight: menuMaxHeight,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: c.cardBorder),
      ),
      itemBuilder: (_) => MemoryType.values.map((candidate) {
        final selected = _type == candidate;
        return PopupMenuItem<MemoryType>(
          value: candidate,
          // Hiding the IME can replace the popup button with chips before
          // onSelected runs. Update the dialog from the menu item itself.
          onTap: () {
            if (mounted) setState(() => _type = candidate);
          },
          child: Semantics(
            selected: selected,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    candidate.label,
                    style: TextStyle(
                      color: selected ? c.text : c.textSecondary,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
                if (selected) ...[
                  const SizedBox(width: 12),
                  Icon(Icons.check_rounded, size: 18, color: c.accent),
                ],
              ],
            ),
          ),
        );
      }).toList(),
      child: Semantics(
        button: true,
        label: '记忆类型',
        value: _type.label,
        child: ExcludeSemantics(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  Text(
                    '类型',
                    style: TextStyle(
                      color: c.muted,
                      fontSize: 13.5,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _type.label,
                      style: TextStyle(
                        color: c.text,
                        fontSize: 14,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 20,
                    color: c.muted,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final isEditing = widget.existing != null;
    // Read keyboard insets before Dialog removes them so the popup menu stays
    // constrained above the soft keyboard.
    final mq = MediaQuery.of(context);
    final visibleHeight =
        mq.size.height - mq.viewInsets.bottom - mq.padding.top;
    final menuMaxHeight = (visibleHeight - 36).clamp(96.0, 264.0);
    const actionTextStyle = TextStyle(
      fontWeight: FontWeight.w600,
      fontSize: 15,
      height: 1.2,
    );

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      backgroundColor: c.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(color: c.cardBorder, width: 0.75),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
              child: Text(
                isEditing ? '编辑教练记忆' : '新增教练记忆',
                style: TextStyle(
                  color: c.text,
                  fontSize: 18,
                  height: 1.25,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            Flexible(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxHeight < _compactBodyMaxHeight;
                  return SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(18, 2, 18, compact ? 10 : 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (compact)
                          _buildCompactTypeSelector(c, menuMaxHeight)
                        else
                          _buildTypeChips(c),
                        SizedBox(height: compact ? 8 : 10),
                        TextField(
                          controller: _controller,
                          style: TextStyle(
                            color: c.text,
                            fontSize: 15,
                            height: 1.35,
                          ),
                          minLines: compact ? 1 : 2,
                          maxLines: compact ? 2 : 3,
                          autofocus: true,
                          scrollPadding: const EdgeInsets.symmetric(
                            vertical: 8,
                          ),
                          decoration: InputDecoration(
                            hintText: _hintFor(_type),
                            constraints: const BoxConstraints(minHeight: 48),
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: compact ? 8 : 10,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
            Divider(height: 1, color: c.line),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
              child: IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: TextButton(
                        onPressed: () => Navigator.pop(context),
                        style: TextButton.styleFrom(
                          foregroundColor: c.text,
                          backgroundColor: c.panelSoft,
                          side: BorderSide(color: c.line),
                          minimumSize: const Size(0, 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          tapTargetSize: MaterialTapTargetSize.padded,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                          textStyle: actionTextStyle,
                        ),
                        child: const Text('取消'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: _canSave ? _submit : null,
                        // Override global Size.fromHeight(54) so side-by-side
                        // actions fit inside narrow dialogs without overflow.
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(0, 48),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          tapTargetSize: MaterialTapTargetSize.padded,
                          textStyle: actionTextStyle.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        child: const Text('保存'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
