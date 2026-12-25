import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/course_pack.dart';
import '../../models/exercise_catalog.dart';
import '../../models/training_intent.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_record.dart';
import '../../services/api_client.dart';
import '../../services/checkin_parser.dart';
import '../../services/environment_service.dart';
import '../../services/health_connect_service.dart';
import '../../services/local_store.dart';
import '../../services/update_service.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/brand_mark.dart';
import '../../widgets/coach_companion.dart';
import '../../widgets/kimo_floating_chat.dart';
import '../../widgets/editorial_widgets.dart';
import '../../widgets/interaction_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../../widgets/plan_thinking_sheet.dart';
import '../../widgets/update_dialog.dart';
import '../../widgets/voice_record_sheet.dart';
import '../account/account_screen.dart';
import '../course_packs/course_packs_screen.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../history/history_screen.dart';
import '../plan/plan_screen.dart';
import '../summary/summary_screen.dart';
import '../workout/workout_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    this.date,
    this.onLogout,
    this.environmentService,
    this.healthService,
    this.initialHealthSnapshot,
    this.apiClient,
    this.voiceInputService,
    this.updateService,
    this.autoCheckUpdate = true,
    this.autoUpdateCooldown = const Duration(seconds: 60),
    this.store,
    this.embeddedInShell = false,
    this.onSwitchTab,
  });

  final DateTime? date;
  final Future<void> Function()? onLogout;
  final EnvironmentService? environmentService;
  final HealthConnectService? healthService;
  final HealthSnapshot? initialHealthSnapshot;
  final ApiClient? apiClient;
  final VoiceInputService? voiceInputService;
  final UpdateService? updateService;
  final bool autoCheckUpdate;
  final Duration autoUpdateCooldown;
  final FitRelayStore? store;
  final bool embeddedInShell;
  final ValueChanged<int>? onSwitchTab;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final _controller = TextEditingController();
  bool _keyboard = false;
  bool _loading = false;
  bool _environmentLoading = true;
  bool _healthLoading = false;
  int? _selectedMinutes;
  int _selectedEnergy = 3;
  final Set<String> _avoidedFocus = {};
  List<WorkoutRecord> _records = const [];
  List<WorkoutCoursePack> _coursePacks = const [];
  late final List<WorkoutCoursePack> _starterPacks = buildStarterCoursePacks();
  ActiveWorkoutSession? _activeSession;
  TrainingIntent? _lastIntent;
  EnvironmentSnapshot? _environment;
  String? _environmentError;
  HealthConnectStatus _healthStatus = HealthConnectStatus.unavailable;
  HealthSnapshot? _healthSnapshot;
  CoachGreetingResult? _coachGreeting;
  String? _lastGreetingCacheKey;
  bool _greetingFetching = false;
  int _mascotTapCount = 0;

  late final EnvironmentService _environmentService =
      widget.environmentService ?? LiveEnvironmentService();
  late final HealthConnectService _healthService =
      widget.healthService ?? const MethodChannelHealthConnectService();
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late final ApiClient _apiClient =
      widget.apiClient ?? ApiClient(store: _store);
  late final VoiceInputService _voiceInputService =
      widget.voiceInputService ?? const MethodChannelVoiceInputService();
  late final UpdateService _updateService =
      widget.updateService ?? UpdateService(baseUrl: _apiClient.baseUrl);
  bool _wasPaused = false;
  bool _checkingAutoUpdate = false;
  bool _updateDialogVisible = false;
  DateTime? _lastUpdateCheckAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.initialHealthSnapshot != null) {
      _healthSnapshot = widget.initialHealthSnapshot;
      _healthStatus = const HealthConnectStatus(
        availability: HealthConnectAvailability.available,
        granted: true,
        grantedAll: true,
      );
    }
    FitRelayStore.revision.addListener(_onStoreChanged);
    _restore();
    if (widget.autoCheckUpdate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _checkForUpdateSilently();
        }
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _wasPaused = true;
    } else if (state == AppLifecycleState.resumed) {
      _loadHealthData();
      if (widget.autoCheckUpdate && _wasPaused) {
        _wasPaused = false;
        _checkForUpdateSilently(fromResume: true);
      }
    }
  }

  Future<void> _checkForUpdateSilently({bool fromResume = false}) async {
    if (_checkingAutoUpdate || _updateDialogVisible) return;
    final lastCheck = _lastUpdateCheckAt;
    if (fromResume &&
        lastCheck != null &&
        DateTime.now().difference(lastCheck) < widget.autoUpdateCooldown) {
      return;
    }
    _checkingAutoUpdate = true;
    try {
      final result = await _updateService.checkForUpdate();
      if (result != null) {
        _lastUpdateCheckAt = DateTime.now();
      }
      if (!mounted || result == null || !result.hasUpdate) return;
      _updateDialogVisible = true;
      try {
        await showUpdateDialog(
          context,
          result: result,
          updateService: _updateService,
        );
      } finally {
        _updateDialogVisible = false;
      }
    } catch (_) {
      // Silent background check: ignore offline/transient failures and allow retry.
    } finally {
      _checkingAutoUpdate = false;
    }
  }

  void _onStoreChanged() {
    if (!mounted) return;
    _loadLocalState();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    FitRelayStore.revision.removeListener(_onStoreChanged);
    _controller.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    await Future.wait([
      _loadLocalState(),
      _loadEnvironment(),
      _loadHealthData(),
    ]);
    if (_store.hasRemoteSync) {
      unawaited(_store.syncWithRemote());
    }
    unawaited(_refreshCoachGreeting());
  }

  CoachGreetingResult _localGreetingForNow() {
    final today = widget.date ?? DateTime.now();
    final latest = _records.firstOrNull;
    final hasToday = latest != null && _isSameDay(latest.completedAt, today);
    final daysSince = latest == null
        ? null
        : today.difference(latest.completedAt).inDays.clamp(0, 365);
    final top = _topLiftFromRecord(latest);
    final lastNote = latest != null &&
            (latest.selfNote?.trim().isNotEmpty ?? false)
        ? latest.selfNote!.trim()
        : null;
    final sleepMinutes = _healthSnapshot?.sleep?.totalMinutes;
    return buildLocalCoachGreeting(
      localHour: today.hour,
      hasTodayWorkout: hasToday,
      daysSinceLastWorkout: daysSince,
      weather: _environment?.weatherLabel,
      sleepMinutes: sleepMinutes,
      lastSelfNote: lastNote,
      topExercise: top?.$1,
      topLoadKg: top?.$2,
    );
  }

  (String, double)? _topLiftFromRecord(WorkoutRecord? record) {
    if (record == null || record.setLogs.isEmpty) return null;
    CompletedSetLog? best;
    for (final log in record.setLogs) {
      if (log.loadKg <= 0) continue;
      if (best == null || log.loadKg > best.loadKg) best = log;
    }
    if (best == null) return null;
    final name = best.exerciseName.isNotEmpty
        ? best.exerciseName
        : exerciseNameForSlug(best.exerciseSlug);
    return (name, best.loadKg);
  }

  Future<void> _refreshCoachGreeting() async {
    if (_greetingFetching) return;
    final today = widget.date ?? DateTime.now();
    final latest = _records.firstOrNull;
    final hasToday = latest != null && _isSameDay(latest.completedAt, today);
    final bucket = today.hour ~/ 4;
    final sleepMin = _healthSnapshot?.sleep?.totalMinutes;
    final sleepBucket = sleepMin == null ? 'none' : '${sleepMin ~/ 60}';
    final noteKey = latest?.selfNote?.trim() ?? '';
    final cacheKey =
        '${today.year}-${today.month}-${today.day}_b${bucket}_${latest?.id ?? "none"}_${hasToday ? 1 : 0}_${sleepBucket}_${noteKey.hashCode}';

    if (_lastGreetingCacheKey == cacheKey && _coachGreeting != null) return;
    _lastGreetingCacheKey = cacheKey;

    final cached = await _store.loadCachedCoachGreeting(cacheKey);
    if (cached != null && mounted) {
      final parsed = CoachGreetingResult.fromJson(cached);
      if (parsed.greeting.isNotEmpty) {
        setState(() => _coachGreeting = parsed);
        return;
      }
    }

    if (!_store.hasRemoteSync && widget.apiClient == null) return;
    _greetingFetching = true;
    try {
      final daysSince = latest == null
          ? null
          : today.difference(latest.completedAt).inDays.clamp(0, 365);
      final top = _topLiftFromRecord(latest);
      final healthCtx = _healthSnapshot?.hasAnyData == true
          ? _healthSnapshot!.toApiContext()
          : null;
      final lastWorkout = latest == null
          ? null
          : <String, dynamic>{
              if (latest.planTitle != null && latest.planTitle!.isNotEmpty)
                'title': latest.planTitle,
              'completed_sets': latest.completedSets,
              if (latest.moodTag != null && latest.moodTag!.isNotEmpty)
                'mood_tag': latest.moodTag,
              if (latest.selfNote != null && latest.selfNote!.isNotEmpty)
                'self_note': latest.selfNote,
              if (top != null) 'top_exercise': top.$1,
              if (top != null) 'top_load_kg': top.$2,
            };
      final result = await _apiClient.fetchCoachGreeting(
        localHour: today.hour,
        hasTodayWorkout: hasToday,
        daysSinceLastWorkout: daysSince,
        weather: _environment?.weatherLabel,
        healthContext: healthCtx,
        lastWorkout: lastWorkout,
      );
      if (!mounted) return;
      setState(() => _coachGreeting = result);
      if (result.source == 'ai') {
        await _store.saveCachedCoachGreeting(cacheKey, result.toJson());
      }
    } finally {
      _greetingFetching = false;
    }
  }

  Future<void> _loadHealthData({bool forceRead = false}) async {
    if (widget.initialHealthSnapshot != null && !forceRead) return;
    final cached = await _healthService.cachedSummary();
    if (mounted && cached != null && _healthSnapshot == null) {
      setState(() => _healthSnapshot = cached);
    }
    final status = await _healthService.getStatus();
    if (!mounted) return;
    setState(() => _healthStatus = status);
    if (!status.isAvailable || !status.granted) return;

    setState(() => _healthLoading = true);
    try {
      final fresh = await _healthService.readRecentSummary();
      if (!mounted) return;
      if (fresh != null) setState(() => _healthSnapshot = fresh);
    } finally {
      if (mounted) setState(() => _healthLoading = false);
    }
  }

  Future<void> _connectHealthData() async {
    HapticFeedback.selectionClick();
    final granted = await _healthService.requestPermissions();
    if (!mounted) return;
    await _loadHealthData(forceRead: true);
    if (!mounted) return;
    if (granted || _healthStatus.granted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已连接 Android 健康，正在同步最近数据')),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('尚未开启健康数据读取权限'),
          action: SnackBarAction(
            label: '去授权',
            onPressed: _healthService.openSettings,
          ),
        ),
      );
    }
  }

  Future<void> _loadLocalState() async {
    final results = await Future.wait([
      _store.loadRecords(),
      _store.loadActiveSession(),
      _store.loadLastIntent(),
      _store.loadCoursePacks(),
    ]);
    if (!mounted) return;
    setState(() {
      _records = results[0] as List<WorkoutRecord>;
      _activeSession = results[1] as ActiveWorkoutSession?;
      _lastIntent = results[2] as TrainingIntent?;
      _coursePacks = results[3] as List<WorkoutCoursePack>;
      if (_controller.text.isEmpty && _lastIntent != null) {
        _controller.text = _lastIntent!.rawText;
        _selectedMinutes = _lastIntent!.availableMinutes;
        _selectedEnergy = _lastIntent!.energyLevel;
      }
    });
    unawaited(_refreshCoachGreeting());
  }

  Future<void> _loadRecords() => _loadLocalState();

  Future<void> _loadEnvironment() async {
    final cached = await _environmentService.cached();
    if (mounted && cached != null) setState(() => _environment = cached);
    await _refreshEnvironment(showError: cached == null);
  }

  Future<void> _refreshEnvironment({bool showError = true}) async {
    if (mounted) {
      setState(() {
        _environmentLoading = true;
        _environmentError = null;
      });
    }
    try {
      final snapshot = await _environmentService.refresh();
      if (!mounted) return;
      setState(() => _environment = snapshot);
    } catch (error) {
      if (!mounted) return;
      final message = error is EnvironmentException
          ? error.message
          : '位置与天气更新失败';
      setState(() => _environmentError = message);
      if (showError) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('$message，点击顶部位置可重试。')),
        );
      }
    } finally {
      if (mounted) setState(() => _environmentLoading = false);
    }
  }

  Future<void> _startVoiceCheckIn() async {
    HapticFeedback.selectionClick();
    final transcript = await showVoiceRecordSheet(
      context,
      apiClient: _apiClient,
      voiceService: _voiceInputService,
      prompt: '说说今天有多少时间、状态如何、想练哪里',
    );
    if (!mounted) return;
    if (transcript != null && transcript.trim().isNotEmpty) {
      final parsed = CheckInParser.parse(transcript);
      setState(() {
        _controller.text = transcript;
        _selectedMinutes = parsed.availableMinutes;
        _selectedEnergy = parsed.energyLevel;
        _avoidedFocus
          ..clear()
          ..addAll(parsed.avoidedFocus);
        _keyboard = true;
      });
    } else {
      setState(() => _keyboard = true);
    }
  }

  Future<void> _generate({String? rawTextOverride, int? minutesOverride}) async {
    if (_loading) return;
    HapticFeedback.selectionClick();
    final targetMinutes = minutesOverride ?? _selectedMinutes ?? 40;
    final rawText = (rawTextOverride ?? _controller.text).trim().isNotEmpty
        ? (rawTextOverride ?? _controller.text).trim()
        : (_lastIntent?.rawText.isNotEmpty == true
              ? _lastIntent!.rawText
              : '今天有 $targetMinutes 分钟，状态还行，想练全身。');

    setState(() => _loading = true);
    try {
      final result = await showPlanThinkingSheet(
        context,
        minutes: targetMinutes,
        energyLevel: _selectedEnergy,
        healthSnapshot: _healthSnapshot,
        recentWorkoutCount: _records.length,
        task: () => _apiClient.generatePlanResult(
          rawText,
          overrideMinutes: minutesOverride ?? _selectedMinutes,
          overrideEnergy: _selectedEnergy,
          avoidedFocus: _avoidedFocus.isEmpty ? null : _avoidedFocus.toList(),
          healthSnapshot: _healthSnapshot,
        ),
      );
      if (!mounted) return;
      setState(() => _loading = false);
      if (result == null) return;

      switch (result) {
        case StopGuidanceResult(:final message):
          await showDialog<void>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('今天先休息'),
              content: Text(message),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('知道了'),
                ),
              ],
            ),
          );
        case WorkoutPlanResult(:final plan):
          final parsed = CheckInParser.parse(
            rawText,
            overrideMinutes: minutesOverride ?? _selectedMinutes,
            overrideEnergy: _selectedEnergy,
            overrideAvoided: _avoidedFocus.isEmpty
                ? null
                : _avoidedFocus.toList(),
          );
          await _store.saveLastIntent(
            TrainingIntent(
              rawText: rawText,
              summary: parsed.toSummaryText(),
              availableMinutes: parsed.availableMinutes,
              energyLevel: parsed.energyLevel,
              wantedFocus: parsed.wantedFocus,
              avoidedFocus: parsed.avoidedFocus,
              updatedAtMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );
          if (!mounted) return;
          await Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => PlanScreen(plan: plan, store: _store),
            ),
          );
          await _loadRecords();
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.message)));
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('计划生成失败，请稍后重试')));
    }
  }

  Future<void> _resumeActiveSession() async {
    final session = _activeSession;
    if (session == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WorkoutScreen(
          plan: session.plan,
          resumeSession: session,
          store: _store,
        ),
      ),
    );
    await _loadRecords();
  }

  Future<void> _discardActiveSession() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃未完成的训练？'),
        content: const Text('放弃后将清空当前恢复进度。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('放弃'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _store.clearActiveSession();
      await _loadRecords();
    }
  }

  Future<void> _openRecord(WorkoutRecord record) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SummaryScreen.fromRecord(record, store: _store),
      ),
    );
    await _loadRecords();
  }

  Future<void> _launchCoursePack(
    WorkoutCoursePack pack, {
    required bool startImmediately,
  }) async {
    HapticFeedback.selectionClick();
    final presets = await _store.loadExercisePresets();
    final capabilities = await _store.loadCapabilities();
    if (!mounted) return;
    final plan = pack.toWorkoutPlan(
      presets: presets,
      capabilities: capabilities,
    );
    if (!pack.isBuiltIn) {
      unawaited(_store.recordCoursePackUsed(pack.id));
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => startImmediately
            ? WorkoutScreen(plan: plan, store: _store)
            : PlanScreen(plan: plan, store: _store),
      ),
    );
    await _loadRecords();
  }

  @override
  Widget build(BuildContext context) {
    final today = widget.date ?? DateTime.now();
    final latest = _records.firstOrNull;
    final todayRecord = latest != null && _isSameDay(latest.completedAt, today)
        ? latest
        : null;
    final hasTodayRecord = todayRecord != null;
    final dateLabel = homeDateLabel(today);
    final locationLabel =
        _environment?.locationLabel ??
        (_environmentLoading ? '定位中…' : '定位未更新');
    final weatherLabel =
        _environment?.weatherLabel ??
        (_environmentLoading ? '天气同步中' : '天气未更新');
    final humidityLabel = _environment?.humidityLabel ?? '湿度 --';

    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 34),
          children: [
            // Clean Consumer Header
            StaggeredEntrance(
              index: 0,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const BrandMark(
                    size: 28,
                    showTile: true,
                    animateEntrance: true,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          dateLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.colors.muted,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 260),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          layoutBuilder: (currentChild, previousChildren) =>
                              Stack(
                                alignment: Alignment.centerLeft,
                                children: [
                                  ...previousChildren,
                                  ?currentChild,
                                ],
                              ),
                          child: Text(
                            hasTodayRecord ? '今天练完了。' : '今天怎么练？',
                            key: ValueKey(hasTodayRecord),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.colors.text,
                              fontSize: 22,
                              height: 1.18,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  TactilePress(
                    haptic: true,
                    pressedScale: 0.92,
                    child: Semantics(
                      button: true,
                      label: '个人中心',
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: context.colors.panel,
                          shape: BoxShape.circle,
                          border: Border.all(color: context.colors.line),
                        ),
                        child: Material(
                          color: Colors.transparent,
                          shape: const CircleBorder(),
                          child: InkWell(
                            onTap: () async {
                              if (widget.embeddedInShell &&
                                  widget.onSwitchTab != null) {
                                widget.onSwitchTab!(3);
                                return;
                              }
                              await Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => AccountScreen(
                                    onLogout: widget.onLogout ?? () async {},
                                    healthService: _healthService,
                                    updateService: _updateService,
                                    store: _store,
                                  ),
                                ),
                              );
                              if (mounted) {
                                await _loadHealthData();
                              }
                            },
                            customBorder: const CircleBorder(),
                            child: SizedBox(
                              width: 40,
                              height: 40,
                              child: Icon(
                                Icons.person_outline_rounded,
                                size: 20,
                                color: context.colors.text,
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
            const SizedBox(height: 10),
            // Inline Environment Metadata Row
            StaggeredEntrance(
              index: 1,
              child: Align(
                alignment: Alignment.centerLeft,
                child: TactilePress(
                  pressedScale: 0.97,
                  child: InkWell(
                onTap: _refreshEnvironment,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Icon(
                        Icons.location_on_outlined,
                        size: 13,
                        color: context.colors.muted,
                      ),
                      Text(
                        locationLabel,
                        style: TextStyle(
                          color: context.colors.text,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      ),
                      Text(
                        '·',
                        style: TextStyle(
                          color: context.colors.lineStrong,
                          fontSize: 12,
                        ),
                      ),
                      Text(
                        weatherLabel,
                        style: TextStyle(
                          color: context.colors.muted,
                          fontSize: 12,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      ),
                      Text(
                        '·',
                        style: TextStyle(
                          color: context.colors.lineStrong,
                          fontSize: 12,
                        ),
                      ),
                      Text(
                        humidityLabel,
                        style: TextStyle(
                          color: context.colors.muted,
                          fontSize: 12,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
                ),
              ),
            ),
            if (_environmentError != null) ...[
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: Text(
                  '$_environmentError · 点击上方标签重试',
                  style: TextStyle(color: context.colors.amber, fontSize: 11),
                ),
              ),
            ],
            if (hasTodayRecord) ...[
              const SizedBox(height: 10),
              Text(
                '本次训练已记录，随时可以回看复盘。',
                style: TextStyle(color: context.colors.muted, fontSize: 14),
              ),
            ],
            const SizedBox(height: 14),
            StaggeredEntrance(
              index: 1,
              child: _CoachCompanionBanner(
                result: _coachGreeting ?? _localGreetingForNow(),
                tapCount: _mascotTapCount,
                onTap: () {
                  setState(() => _mascotTapCount++);
                  showKimoChatSheet(
                    context,
                    store: _store,
                    apiClient: _apiClient,
                  );
                },
              ),
            ),
            const SizedBox(height: 14),
            // Health Connect Overview Card (visible when available or seeded)
            StaggeredEntrance(
              index: 2,
              child: SmoothReveal(
                child: (_healthStatus.isAvailable &&
                        _healthStatus.granted &&
                        _healthSnapshot != null &&
                        _healthSnapshot!.hasAnyData)
                    ? Padding(
                        key: const ValueKey('health_overview'),
                        padding: const EdgeInsets.only(bottom: 14),
                        child: _HealthOverviewCard(
                          snapshot: _healthSnapshot!,
                          loading: _healthLoading,
                          onRefresh: () => _loadHealthData(forceRead: true),
                        ),
                      )
                    : (_healthStatus.isAvailable && !_healthStatus.granted)
                    ? Padding(
                        key: const ValueKey('health_prompt'),
                        padding: const EdgeInsets.only(bottom: 14),
                        child: TactilePress(
                          haptic: true,
                          child: _HealthConnectPromptCard(
                            onConnect: _connectHealthData,
                          ),
                        ),
                      )
                    : const SizedBox.shrink(key: ValueKey('health_empty')),
              ),
            ),
            SmoothReveal(
              child: _activeSession != null
                  ? Padding(
                      key: const ValueKey('resume_session'),
                      padding: const EdgeInsets.only(bottom: 14),
                      child: TactilePress(
                        haptic: true,
                        child: _ResumeSessionCard(
                          session: _activeSession!,
                          onResume: _resumeActiveSession,
                          onDiscard: _discardActiveSession,
                        ),
                      ),
                    )
                  : const SizedBox.shrink(key: ValueKey('no_resume_session')),
            ),
            StaggeredEntrance(
              index: 3,
              child: SmoothReveal(
                child: hasTodayRecord
                    ? TactilePress(
                        key: const ValueKey('today_record_wrap'),
                        haptic: true,
                        child: _TodayRecord(
                          sets: todayRecord.completedSets,
                          seconds: todayRecord.durationSeconds,
                          onOpen: () => _openRecord(todayRecord),
                        ),
                      )
                    : _keyboard
                    ? KeyedSubtree(
                        key: const ValueKey('checkin_card'),
                        child: _CheckInCard(
                          controller: _controller,
                          loading: _loading,
                          selectedMinutes: _selectedMinutes,
                          selectedEnergy: _selectedEnergy,
                          avoidedFocus: _avoidedFocus,
                          onMinutesChanged: (minutes) =>
                              setState(() => _selectedMinutes = minutes),
                          onEnergyChanged: (energy) =>
                              setState(() => _selectedEnergy = energy),
                          onToggleAvoid: (code) => setState(() {
                            if (!_avoidedFocus.add(code)) {
                              _avoidedFocus.remove(code);
                            }
                          }),
                          onVoice: _startVoiceCheckIn,
                          onClose: () => setState(() => _keyboard = false),
                          onGenerate: _generate,
                        ),
                      )
                    : Column(
                        key: const ValueKey('planner_console'),
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _PlannerConsoleCard(
                            loading: _loading,
                            selectedMinutes: _selectedMinutes ?? 40,
                            onMinutesChanged: (m) =>
                                setState(() => _selectedMinutes = m),
                            onVoice: _startVoiceCheckIn,
                            onKeyboard: () => setState(() => _keyboard = true),
                            onGenerate: () => _generate(
                              minutesOverride: _selectedMinutes ?? 40,
                            ),
                          ),
                          if (_lastIntent != null) ...[
                            const SizedBox(height: 12),
                            TactilePress(
                              haptic: true,
                              child: _ReuseIntentStrip(
                                intent: _lastIntent!,
                                loading: _loading,
                                onReuse: () => _generate(
                                  rawTextOverride: _lastIntent!.rawText,
                                  minutesOverride:
                                      _lastIntent!.availableMinutes,
                                ),
                                onEdit: () => setState(() => _keyboard = true),
                              ),
                            ),
                          ],
                        ],
                      ),
              ),
            ),
            const SizedBox(height: 20),
            // Flat 2-Column Hairline Quick Actions
            StaggeredEntrance(
              index: 4,
              child: Container(
                decoration: BoxDecoration(
                  border: Border.symmetric(
                    horizontal: BorderSide(color: context.colors.line),
                  ),
                ),
                child: IntrinsicHeight(
                  child: Row(
                    children: [
                      Expanded(
                        child: TactilePress(
                          haptic: true,
                          child: _QuickActionCard(
                            icon: Icons.menu_book_outlined,
                            iconColor: context.colors.text,
                            iconBg: Colors.transparent,
                            title: '动作库',
                            subtitle: '${exerciseCatalog.length} 个标准动作',
                            onTap: () => Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) =>
                                    ExerciseLibraryScreen(store: _store),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Container(width: 1, color: context.colors.line),
                      Expanded(
                        child: TactilePress(
                          haptic: true,
                          child: _QuickActionCard(
                            icon: hasTodayRecord
                                ? Icons.refresh_rounded
                                : Icons.bolt_rounded,
                            iconColor: context.colors.accent,
                            iconBg: Colors.transparent,
                            title: hasTodayRecord ? '重新开练' : '快速开练',
                            subtitle: hasTodayRecord ? '另生成一份安排' : '60 分钟 · 全身',
                            onTap: () => _generate(minutesOverride: 60),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 26),
            StaggeredEntrance(
              index: 5,
              child: Builder(
                builder: (context) {
                  final usingCustom = _coursePacks.isNotEmpty;
                  final displayPacks = usingCustom
                      ? _coursePacks.take(4).toList()
                      : _starterPacks.take(4).toList();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      EditorialSectionHeader(
                        title: '课程包',
                        trailing: TextButton(
                          onPressed: () async {
                            if (widget.embeddedInShell &&
                                widget.onSwitchTab != null) {
                              widget.onSwitchTab!(1);
                              return;
                            }
                            await Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                builder: (_) =>
                                    CoursePacksScreen(store: _store),
                              ),
                            );
                            await _loadRecords();
                          },
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            minimumSize: const Size(0, 36),
                          ),
                          child: const Text(
                            '管理全部  →',
                            style: TextStyle(fontSize: 13),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      StackedCardDeck(
                        itemCount: displayPacks.length,
                        collapsedCardHeight: 74,
                        expandedItemSpacing: 8,
                        stackPeekOffset: 9,
                        collapsedHint: '展开叠卡',
                        expandedHint: '收起叠卡',
                        itemBuilder: (context, index, expanded) =>
                            _HomeCoursePackCard(
                              pack: displayPacks[index],
                              depth: index,
                              expanded: expanded,
                              onTap: expanded
                                  ? () => _launchCoursePack(
                                      displayPacks[index],
                                      startImmediately: false,
                                    )
                                  : null,
                              onStart: () => _launchCoursePack(
                                displayPacks[index],
                                startImmediately: true,
                              ),
                            ),
                      ),
                      if (!usingCustom) ...[
                        const SizedBox(height: 4),
                        Text(
                          '练完可在复盘页保存为个人课程包，也可点「管理全部」新建',
                          style: TextStyle(
                            color: context.colors.muted,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 26),
            StaggeredEntrance(
              index: 6,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  EditorialSectionHeader(
                    title: '最近训练',
                    trailing: TextButton(
                      onPressed: _records.isEmpty
                          ? null
                          : () {
                              if (widget.embeddedInShell &&
                                  widget.onSwitchTab != null) {
                                widget.onSwitchTab!(2);
                                return;
                              }
                              Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => HistoryScreen(
                                    records: _records,
                                    store: _store,
                                  ),
                                ),
                              );
                            },
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        minimumSize: const Size(0, 36),
                      ),
                      child: const Text(
                        '查看全部  →',
                        style: TextStyle(fontSize: 13),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TactilePress(
                    enabled: latest != null,
                    haptic: true,
                    child: _LastSession(
                      record: latest,
                      onOpen: latest == null ? null : () => _openRecord(latest),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeCoursePackCard extends StatelessWidget {
  const _HomeCoursePackCard({
    required this.pack,
    required this.depth,
    required this.expanded,
    required this.onTap,
    required this.onStart,
  });

  final WorkoutCoursePack pack;
  final int depth;
  final bool expanded;
  final VoidCallback? onTap;
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final volumeLabel = pack.strengthSets > 0
        ? '${pack.strengthSets} 组'
        : '${pack.cardioMinutes} 分钟有氧';
    final cardSurface = expanded || depth == 0 ? c.panel : c.panelSoft;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: cardSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: depth == 0 && !expanded ? c.lineStrong : c.cardBorder,
          width: depth == 0 && !expanded ? 1.0 : 0.85,
        ),
        boxShadow: c.isDark
            ? null
            : [
                BoxShadow(
                  color: const Color(0x0D1F1C18),
                  blurRadius: 10,
                  offset: Offset(0, depth == 0 ? 3 : 2),
                ),
              ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              pack.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                                color: c.text,
                              ),
                            ),
                          ),
                          if (pack.isBuiltIn) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: c.accentSoft,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                '推荐',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: c.accent,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${pack.exercises.length} 个动作 · $volumeLabel · 约 ${pack.estimatedMinutes} 分钟',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: c.muted,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                TactilePress(
                  haptic: true,
                  child: OutlinedButton(
                    onPressed: onStart,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.accent,
                      side: BorderSide(
                        color: c.accent.withValues(alpha: 0.45),
                      ),
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    child: const Text('开练'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CoachCompanionBanner extends StatelessWidget {
  const _CoachCompanionBanner({
    required this.result,
    required this.tapCount,
    required this.onTap,
  });

  final CoachGreetingResult result;
  final int tapCount;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        CoachCompanionAvatar(
          mood: result.mood,
          size: 50,
          triggerKey: tapCount,
          onTap: onTap,
        ),
        const SizedBox(width: 10),
        Expanded(
          child: GestureDetector(
            onTap: onTap,
            child: HandDrawnSpeechCard(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: c.accentSoft,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          result.tag,
                          style: TextStyle(
                            color: c.accent,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Kimo',
                        style: TextStyle(
                          color: c.muted,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '聊聊 ›',
                        style: TextStyle(
                          color: c.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  SmoothReveal(
                    child: Text(
                      result.greeting,
                      key: ValueKey(result.greeting),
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
          ),
        ),
      ],
    );
  }
}

class _HealthOverviewCard extends StatelessWidget {
  const _HealthOverviewCard({
    required this.snapshot,
    required this.loading,
    required this.onRefresh,
  });

  final HealthSnapshot snapshot;
  final bool loading;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final sleepProgress = snapshot.sleep != null
        ? (snapshot.sleep!.totalMinutes / 480.0).clamp(0.0, 1.0)
        : 0.0;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 4, 0, 4),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: context.colors.indigo, width: 2.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.favorite_outline_rounded,
                size: 16,
                color: context.colors.indigo,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '身体与恢复',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: context.colors.text,
                  ),
                ),
              ),
              InkWell(
                onTap: loading ? null : onRefresh,
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: loading
                      ? SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: context.colors.indigo,
                          ),
                        )
                      : Icon(
                          Icons.refresh_rounded,
                          size: 18,
                          color: context.colors.muted,
                        ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              border: Border.symmetric(
                horizontal: BorderSide(color: context.colors.line),
              ),
            ),
            child: Column(
              children: [
                IntrinsicHeight(
                  child: Row(
                    children: [
                      Expanded(
                        child: _HealthMiniTile(
                          icon: Icons.bedtime_outlined,
                          iconColor: context.colors.indigo,
                          label: '昨晚睡眠',
                          value: snapshot.sleep != null
                              ? snapshot.sleep!.formattedDuration
                              : '暂无',
                          barValue: snapshot.sleep != null ? sleepProgress : null,
                        ),
                      ),
                      Container(width: 1, color: context.colors.line),
                      Expanded(
                        child: _HealthMiniTile(
                          icon: Icons.directions_run_rounded,
                          iconColor: context.colors.accent,
                          label: '近 7 天运动',
                          value:
                              '${snapshot.workoutsLast7DaysCount} 次 · ${snapshot.workoutsLast7DaysMinutes} 分',
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: context.colors.line),
                IntrinsicHeight(
                  child: Row(
                    children: [
                      Expanded(
                        child: _HealthMiniTile(
                          icon: Icons.directions_walk_rounded,
                          iconColor: context.colors.sage,
                          label: '今日步数',
                          value: snapshot.stepsToday != null
                              ? '${snapshot.stepsToday} 步'
                              : '暂无',
                        ),
                      ),
                      Container(width: 1, color: context.colors.line),
                      Expanded(
                        child: _HealthMiniTile(
                          icon: Icons.monitor_heart_outlined,
                          iconColor: context.colors.danger,
                          label: '静息心率',
                          value: snapshot.restingHeartRateBpm != null
                              ? '${snapshot.restingHeartRateBpm} bpm'
                              : '暂无',
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            snapshot.recoveryHint,
            style: TextStyle(
              fontSize: 12,
              color: context.colors.muted,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }
}

class _HealthMiniTile extends StatelessWidget {
  const _HealthMiniTile({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
    this.barValue,
  });

  final IconData icon;
  final Color iconColor;
  final String label;
  final String value;
  final double? barValue;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 13, color: iconColor),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: context.colors.muted,
                fontSize: 11,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            style: TextStyle(
              color: context.colors.text,
              fontSize: 15,
              fontWeight: FontWeight.w800,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ),
        if (barValue != null) ...[
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(1.5),
            child: LinearProgressIndicator(
              value: barValue!.clamp(0.0, 1.0),
              minHeight: 3,
              backgroundColor: context.colors.indigoBorder.withValues(
                alpha: 0.5,
              ),
              color: context.colors.indigo,
            ),
          ),
        ],
      ],
    ),
  );
}

class _HealthConnectPromptCard extends StatelessWidget {
  const _HealthConnectPromptCard({required this.onConnect});

  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onConnect,
    borderRadius: BorderRadius.circular(6),
    child: Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 0, 10),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: context.colors.indigo, width: 2.5),
          bottom: BorderSide(color: context.colors.line),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.favorite_outline_rounded,
            size: 18,
            color: context.colors.indigo,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '连接 Android 健康',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: context.colors.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '自动感知最近运动、睡眠与恢复状态',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: context.colors.muted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: context.colors.indigo,
              borderRadius: BorderRadius.circular(6),
            ),
            child: const Text(
              '授权',
              style: TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _PlannerConsoleCard extends StatelessWidget {
  const _PlannerConsoleCard({
    required this.loading,
    required this.selectedMinutes,
    required this.onMinutesChanged,
    required this.onVoice,
    required this.onKeyboard,
    required this.onGenerate,
  });

  final bool loading;
  final int selectedMinutes;
  final ValueChanged<int> onMinutesChanged;
  final VoidCallback onVoice;
  final VoidCallback onKeyboard;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.only(top: 16, bottom: 4),
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: context.colors.line)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              '今日安排',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: context.colors.text,
                letterSpacing: -0.2,
              ),
            ),
            const Spacer(),
            TextButton(
              onPressed: onKeyboard,
              style: TextButton.styleFrom(
                foregroundColor: context.colors.muted,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: const Size(0, 32),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('补充状态', style: TextStyle(fontSize: 13)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        // Readout + inertia wheel picker for natural duration selection
        Row(
          children: [
            Text(
              '可用时长',
              style: TextStyle(
                color: context.colors.muted,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 6),
            RollingDigitText(
              '$selectedMinutes',
              style: TextStyle(
                color: context.colors.accent,
                fontSize: 17,
                fontWeight: FontWeight.w800,
                fontFeatures: AppTextStyles.tabular,
              ),
            ),
            const SizedBox(width: 3),
            Text(
              '分钟',
              style: TextStyle(
                color: context.colors.accent,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const Spacer(),
            Text(
              '左右轻划选时长',
              style: TextStyle(
                color: context.colors.muted,
                fontSize: 11,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        InertiaWheelPicker(
          values: const [15, 20, 25, 30, 35, 40, 45, 50, 60, 75, 90],
          selectedValue: selectedMinutes,
          unitLabel: '分钟',
          height: 68,
          itemExtent: 58,
          onChanged: onMinutesChanged,
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: TactilePress(
                haptic: true,
                enabled: !loading,
                child: FilledButton(
                  onPressed: loading ? null : onGenerate,
                  style: FilledButton.styleFrom(
                    backgroundColor: context.colors.accent,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: context.colors.lineStrong,
                    minimumSize: const Size.fromHeight(52),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                  child: loading
                      ? const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('生成今日计划'),
                ),
              ),
            ),
            const SizedBox(width: 10),
            TactilePress(
              haptic: true,
              enabled: !loading,
              pressedScale: 0.92,
              child: Semantics(
                button: true,
                label: '语音输入',
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: context.colors.panelSoft,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: context.colors.line),
                    ),
                    child: Material(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                      child: InkWell(
                        onTap: loading ? null : onVoice,
                        borderRadius: BorderRadius.circular(8),
                        child: Center(
                          child: Icon(
                            Icons.mic_rounded,
                            size: 22,
                            color: context.colors.accent,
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
      ],
    ),
  );
}

class _QuickActionCard extends StatelessWidget {
  const _QuickActionCard({
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      child: Row(
        children: [
          Icon(icon, size: 20, color: iconColor),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: context.colors.text,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.colors.muted,
                    fontSize: 11,
                    fontFeatures: AppTextStyles.tabular,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

String homeDateLabel(DateTime date) {
  const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  return '${date.month}月${date.day}日 · ${weekdays[date.weekday - 1]}';
}

class _CheckInCard extends StatelessWidget {
  const _CheckInCard({
    required this.controller,
    required this.loading,
    required this.selectedMinutes,
    required this.selectedEnergy,
    required this.avoidedFocus,
    required this.onMinutesChanged,
    required this.onEnergyChanged,
    required this.onToggleAvoid,
    required this.onVoice,
    required this.onClose,
    required this.onGenerate,
  });

  final TextEditingController controller;
  final bool loading;
  final int? selectedMinutes;
  final int selectedEnergy;
  final Set<String> avoidedFocus;
  final ValueChanged<int> onMinutesChanged;
  final ValueChanged<int> onEnergyChanged;
  final ValueChanged<String> onToggleAvoid;
  final VoidCallback onVoice;
  final VoidCallback onClose;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 16),
    decoration: BoxDecoration(
      border: Border.symmetric(
        horizontal: BorderSide(color: context.colors.line),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              '今天的状态',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
            ),
            Row(
              children: [
                IconButton(
                  onPressed: onVoice,
                  tooltip: '语音输入',
                  icon: Icon(
                    Icons.mic_rounded,
                    color: context.colors.accent,
                    size: 20,
                  ),
                ),
                TextButton(onPressed: onClose, child: const Text('收起')),
              ],
            ),
          ],
        ),
        TextField(
          controller: controller,
          maxLines: 3,
          decoration: InputDecoration(
            hintText: '例如：今天 40 分钟，状态一般，不想练腿',
            filled: true,
            fillColor: context.colors.panelSoft,
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '可用时间',
          style: TextStyle(
            color: context.colors.muted,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [25, 40, 60, 75].map((min) {
            return ChoiceChip(
              label: Text('$min 分'),
              visualDensity: VisualDensity.compact,
              selected: selectedMinutes == min,
              onSelected: (_) => onMinutesChanged(min),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),
        Text(
          '精力与避开部位',
          style: TextStyle(
            color: context.colors.muted,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ChoiceChip(
              label: const Text('偏累'),
              visualDensity: VisualDensity.compact,
              selected: selectedEnergy <= 2,
              onSelected: (_) => onEnergyChanged(2),
            ),
            ChoiceChip(
              label: const Text('正常'),
              visualDensity: VisualDensity.compact,
              selected: selectedEnergy == 3,
              onSelected: (_) => onEnergyChanged(3),
            ),
            ChoiceChip(
              label: const Text('很好'),
              visualDensity: VisualDensity.compact,
              selected: selectedEnergy >= 4,
              onSelected: (_) => onEnergyChanged(4),
            ),
            FilterChip(
              label: const Text('不练腿'),
              visualDensity: VisualDensity.compact,
              selected: avoidedFocus.contains('legs'),
              onSelected: (_) => onToggleAvoid('legs'),
            ),
            FilterChip(
              label: const Text('不做有氧'),
              visualDensity: VisualDensity.compact,
              selected: avoidedFocus.contains('cardio'),
              onSelected: (_) => onToggleAvoid('cardio'),
            ),
          ],
        ),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: loading ? null : onGenerate,
          style: FilledButton.styleFrom(
            backgroundColor: context.colors.accent,
            foregroundColor: Colors.white,
          ),
          child: Text(loading ? '正在生成…' : '生成计划  →'),
        ),
      ],
    ),
  );
}

class _ResumeSessionCard extends StatelessWidget {
  const _ResumeSessionCard({
    required this.session,
    required this.onResume,
    required this.onDiscard,
  });

  final ActiveWorkoutSession session;
  final VoidCallback onResume;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(14, 10, 0, 12),
    decoration: BoxDecoration(
      border: Border(
        left: BorderSide(color: context.colors.accent, width: 2.5),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '继续未完成训练',
                style: TextStyle(
                  color: context.colors.accent,
                  fontWeight: FontWeight.w800,
                  fontSize: 13,
                ),
              ),
            ),
            TextButton(
              onPressed: onDiscard,
              style: TextButton.styleFrom(
                foregroundColor: context.colors.muted,
                minimumSize: const Size(0, 30),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('放弃', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          '${session.plan.title} · 已完成 ${session.completedSets} 组',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 16,
            color: context.colors.text,
            fontFeatures: AppTextStyles.tabular,
          ),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: onResume,
          style: FilledButton.styleFrom(
            backgroundColor: context.colors.accent,
            foregroundColor: Colors.white,
          ),
          child: const Text('继续训练  →'),
        ),
      ],
    ),
  );
}

class _ReuseIntentStrip extends StatelessWidget {
  const _ReuseIntentStrip({
    required this.intent,
    required this.loading,
    required this.onReuse,
    required this.onEdit,
  });

  final TrainingIntent intent;
  final bool loading;
  final VoidCallback onReuse;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 10),
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: context.colors.line)),
    ),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '上次安排',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: context.colors.muted,
                ),
              ),
              Text(
                intent.summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.text,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        TextButton(
          onPressed: onEdit,
          style: TextButton.styleFrom(minimumSize: const Size(44, 36)),
          child: const Text('修改', style: TextStyle(fontSize: 13)),
        ),
        TextButton(
          onPressed: loading ? null : onReuse,
          style: TextButton.styleFrom(
            foregroundColor: context.colors.accent,
            minimumSize: const Size(44, 36),
          ),
          child: const Text('复用', style: TextStyle(fontSize: 13)),
        ),
      ],
    ),
  );
}

class _TodayRecord extends StatelessWidget {
  const _TodayRecord({
    required this.sets,
    required this.seconds,
    required this.onOpen,
  });
  final int sets;
  final int seconds;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => InkWell(
    key: const Key('today_record'),
    onTap: onOpen,
    child: Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 0, 14),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: context.colors.sage, width: 2.5),
          bottom: BorderSide(color: context.colors.line),
        ),
      ),
      child: Row(
        children: [
          Icon(Icons.check_circle_rounded, color: context.colors.sage, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '今日训练已完成',
                  style: TextStyle(
                    color: context.colors.sage,
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${_durationLabel(seconds)} · $sets 个有效组',
                  style: TextStyle(
                    color: context.colors.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    fontFeatures: AppTextStyles.tabular,
                  ),
                ),
              ],
            ),
          ),
          Icon(Icons.chevron_right_rounded, color: context.colors.sage),
        ],
      ),
    ),
  );
}

class _LastSession extends StatelessWidget {
  const _LastSession({required this.record, required this.onOpen});

  final WorkoutRecord? record;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    if (record == null) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: context.colors.line)),
        ),
        child: Text(
          '还没有训练记录。完成第一次训练后，这里会显示真实数据。',
          style: TextStyle(color: context.colors.muted, fontSize: 14, height: 1.5),
        ),
      );
    }
    final value = record!;
    final muscles = value.completedSetsByExercise.keys
        .map(muscleForExercise)
        .where((m) => m != '有氧' && m != '全身')
        .toSet();
    final subtitle = value.headline?.trim().isNotEmpty == true
        ? value.headline!
        : muscles.isNotEmpty
        ? '覆盖：${muscles.take(4).join('、')}'
        : '点击查看本次训练复盘';

    return InkWell(
      onTap: onOpen,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          border: Border.symmetric(
            horizontal: BorderSide(color: context.colors.line),
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 44,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '${value.completedAt.day}',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: context.colors.text,
                      fontFeatures: AppTextStyles.tabular,
                      height: 1.05,
                    ),
                  ),
                  Text(
                    '${value.completedAt.month}月',
                    style: TextStyle(
                      color: context.colors.muted,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    value.planTitle ?? '训练记录',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                      color: context.colors.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${_durationLabel(value.durationSeconds)} · ${value.completedSets} 组 · ${value.completedSetsByExercise.length} 个动作',
                    style: TextStyle(
                      color: context.colors.muted,
                      fontSize: 12,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.colors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: context.colors.muted),
          ],
        ),
      ),
    );
  }
}

bool _isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _durationLabel(int seconds) =>
    seconds < 60 ? '不足 1 分钟' : '${seconds ~/ 60} 分钟';
