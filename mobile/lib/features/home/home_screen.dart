import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/exercise_catalog.dart';
import '../../models/training_intent.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_record.dart';
import '../../services/api_client.dart';
import '../../services/checkin_parser.dart';
import '../../services/environment_service.dart';
import '../../services/local_store.dart';
import '../../services/update_service.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/brand_mark.dart';
import '../../widgets/editorial_widgets.dart';
import '../../widgets/update_dialog.dart';
import '../../widgets/voice_record_sheet.dart';
import '../account/account_screen.dart';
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
    this.apiClient,
    this.voiceInputService,
    this.updateService,
    this.autoCheckUpdate = true,
    this.store,
  });

  final DateTime? date;
  final Future<void> Function()? onLogout;
  final EnvironmentService? environmentService;
  final ApiClient? apiClient;
  final VoiceInputService? voiceInputService;
  final UpdateService? updateService;
  final bool autoCheckUpdate;
  final FitRelayStore? store;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _controller = TextEditingController();
  bool _keyboard = false;
  bool _loading = false;
  bool _environmentLoading = true;
  int? _selectedMinutes;
  int _selectedEnergy = 3;
  final Set<String> _avoidedFocus = {};
  List<WorkoutRecord> _records = const [];
  ActiveWorkoutSession? _activeSession;
  TrainingIntent? _lastIntent;
  EnvironmentSnapshot? _environment;
  String? _environmentError;

  late final EnvironmentService _environmentService =
      widget.environmentService ?? LiveEnvironmentService();
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late final ApiClient _apiClient =
      widget.apiClient ?? ApiClient(store: _store);
  late final VoiceInputService _voiceInputService =
      widget.voiceInputService ?? const MethodChannelVoiceInputService();
  late final UpdateService _updateService =
      widget.updateService ?? UpdateService(baseUrl: _apiClient.baseUrl);
  bool _updateChecked = false;

  @override
  void initState() {
    super.initState();
    FitRelayStore.revision.addListener(_onStoreChanged);
    _restore();
    if (widget.autoCheckUpdate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_updateChecked) {
          _updateChecked = true;
          _checkForUpdateSilently();
        }
      });
    }
  }

  Future<void> _checkForUpdateSilently() async {
    try {
      final result = await _updateService.checkForUpdate();
      if (!mounted || result == null || !result.hasUpdate) return;
      await showUpdateDialog(
        context,
        result: result,
        updateService: _updateService,
      );
    } catch (_) {
      // Silent background check: ignore offline/transient failures.
    }
  }

  void _onStoreChanged() {
    if (!mounted) return;
    _loadLocalState();
  }

  @override
  void dispose() {
    FitRelayStore.revision.removeListener(_onStoreChanged);
    _controller.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    await Future.wait([_loadLocalState(), _loadEnvironment()]);
  }

  Future<void> _loadLocalState() async {
    final results = await Future.wait([
      _store.loadRecords(),
      _store.loadActiveSession(),
      _store.loadLastIntent(),
    ]);
    if (!mounted) return;
    setState(() {
      _records = results[0] as List<WorkoutRecord>;
      _activeSession = results[1] as ActiveWorkoutSession?;
      _lastIntent = results[2] as TrainingIntent?;
      if (_controller.text.isEmpty && _lastIntent != null) {
        _controller.text = _lastIntent!.rawText;
        _selectedMinutes = _lastIntent!.availableMinutes;
        _selectedEnergy = _lastIntent!.energyLevel;
      }
    });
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
    HapticFeedback.selectionClick();
    final rawText = (rawTextOverride ?? _controller.text).trim().isNotEmpty
        ? (rawTextOverride ?? _controller.text).trim()
        : (_lastIntent?.rawText.isNotEmpty == true
              ? _lastIntent!.rawText
              : '今天有 ${minutesOverride ?? _selectedMinutes ?? 60} 分钟，状态还行，想练全身。');
    setState(() => _loading = true);
    try {
      final result = await _apiClient.generatePlanResult(
        rawText,
        overrideMinutes: minutesOverride ?? _selectedMinutes,
        overrideEnergy: _selectedEnergy,
        avoidedFocus: _avoidedFocus.isEmpty ? null : _avoidedFocus.toList(),
      );
      if (!mounted) return;
      setState(() => _loading = false);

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
            MaterialPageRoute<void>(builder: (_) => PlanScreen(plan: plan)),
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
      MaterialPageRoute(builder: (_) => SummaryScreen.fromRecord(record)),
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
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
          children: [
            // Editorial Masthead
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                const BrandMark(size: 26, showTile: false),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    dateLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.text,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.1,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Semantics(
                  button: true,
                  label: '个人中心',
                  child: Material(
                    color: Colors.transparent,
                    shape: const CircleBorder(
                      side: BorderSide(color: AppColors.lineStrong),
                    ),
                    child: InkWell(
                      onTap: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => AccountScreen(
                            onLogout: widget.onLogout ?? () async {},
                          ),
                        ),
                      ),
                      customBorder: const CircleBorder(),
                      child: const SizedBox(
                        width: 40,
                        height: 40,
                        child: Icon(
                          Icons.person_outline_rounded,
                          size: 19,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: const BoxDecoration(
                border: Border.symmetric(
                  horizontal: BorderSide(color: AppColors.line),
                ),
              ),
              child: InkWell(
                onTap: _refreshEnvironment,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          locationLabel,
                          style: const TextStyle(
                            color: AppColors.muted,
                            fontSize: 12,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                        const Text(
                          '·',
                          style: TextStyle(
                            color: AppColors.lineStrong,
                            fontSize: 12,
                          ),
                        ),
                        Text(
                          weatherLabel,
                          style: const TextStyle(
                            color: AppColors.muted,
                            fontSize: 12,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                        const Text(
                          '·',
                          style: TextStyle(
                            color: AppColors.lineStrong,
                            fontSize: 12,
                          ),
                        ),
                        Text(
                          humidityLabel,
                          style: const TextStyle(
                            color: AppColors.muted,
                            fontSize: 12,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                      ],
                    ),
                    if (_environmentError != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        '$_environmentError · 点击重试',
                        style: const TextStyle(
                          color: AppColors.amber,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 26),
            Text(
              hasTodayRecord ? '今天练完了。' : '今天怎么练？',
              style: const TextStyle(
                color: AppColors.text,
                fontSize: 32,
                height: 1.15,
                fontWeight: FontWeight.w800,
                letterSpacing: -1.0,
              ),
            ),
            if (hasTodayRecord) ...[
              const SizedBox(height: 6),
              const Text(
                '本次训练已保存到本机，随时可以再看复盘。',
                style: TextStyle(color: AppColors.muted, fontSize: 14),
              ),
            ],
            const SizedBox(height: 20),
            if (_activeSession != null) ...[
              _ResumeSessionCard(
                session: _activeSession!,
                onResume: _resumeActiveSession,
                onDiscard: _discardActiveSession,
              ),
              const SizedBox(height: 14),
            ],
            if (hasTodayRecord)
              _TodayRecord(
                sets: todayRecord.completedSets,
                seconds: todayRecord.durationSeconds,
                onOpen: () => _openRecord(todayRecord),
              )
            else if (_keyboard)
              _CheckInCard(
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
                  if (!_avoidedFocus.add(code)) _avoidedFocus.remove(code);
                }),
                onVoice: _startVoiceCheckIn,
                onClose: () => setState(() => _keyboard = false),
                onGenerate: _generate,
              )
            else ...[
              _ObsidianSessionConsole(
                loading: _loading,
                selectedMinutes: _selectedMinutes ?? 40,
                onMinutesChanged: (m) => setState(() => _selectedMinutes = m),
                onVoice: _startVoiceCheckIn,
                onKeyboard: () => setState(() => _keyboard = true),
                onGenerate: () =>
                    _generate(minutesOverride: _selectedMinutes ?? 40),
              ),
              if (_lastIntent != null) ...[
                const SizedBox(height: 12),
                _ReuseIntentStrip(
                  intent: _lastIntent!,
                  loading: _loading,
                  onReuse: () => _generate(
                    rawTextOverride: _lastIntent!.rawText,
                    minutesOverride: _lastIntent!.availableMinutes,
                  ),
                  onEdit: () => setState(() => _keyboard = true),
                ),
              ],
            ],
            const SizedBox(height: 24),
            // Hairline Utility Index
            Container(
              decoration: const BoxDecoration(
                border: Border.symmetric(
                  horizontal: BorderSide(color: AppColors.line),
                ),
              ),
              child: Column(
                children: [
                  _IndexNavRow(
                    index: '01',
                    title: '动作库',
                    subtitle: '${exerciseCatalog.length} 个标准动作',
                    onTap: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => const ExerciseLibraryScreen(),
                      ),
                    ),
                  ),
                  const Divider(height: 1, color: AppColors.line),
                  _IndexNavRow(
                    index: '02',
                    title: hasTodayRecord ? '重新开练' : '快速开练',
                    subtitle: hasTodayRecord ? '另生成一份安排' : '60 分钟 · 全身',
                    onTap: () => _generate(minutesOverride: 60),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 30),
            EditorialSectionHeader(
              title: '最近训练',
              trailing: TextButton(
                onPressed: _records.isEmpty
                    ? null
                    : () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => HistoryScreen(records: _records),
                        ),
                      ),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: const Size(0, 36),
                ),
                child: const Text('查看全部  →', style: TextStyle(fontSize: 13)),
              ),
            ),
            const SizedBox(height: 10),
            _LastSession(
              record: latest,
              onOpen: latest == null ? null : () => _openRecord(latest),
            ),
          ],
        ),
      ),
    );
  }
}

class _ObsidianSessionConsole extends StatelessWidget {
  const _ObsidianSessionConsole({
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
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(14),
    child: Container(
      color: AppColors.obsidian,
      child: Stack(
        children: [
          const Positioned(
            right: -18,
            top: -16,
            child: BrandSlashWatermark(size: 138, opacity: 0.055),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const CadenceSlashBar(width: 4, height: 11),
                    const SizedBox(width: 7),
                    const Text(
                      '今日安排',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: Colors.white70,
                        letterSpacing: 0.8,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: onKeyboard,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white70,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('补充状态', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Container(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: IntrinsicHeight(
                    child: Row(
                      children: [
                        for (var i = 0; i < 3; i++) ...[
                          if (i > 0)
                            const VerticalDivider(
                              width: 1,
                              thickness: 1,
                              color: Colors.white12,
                            ),
                          Expanded(
                            child: _DurationCell(
                              minutes: const [25, 40, 60][i],
                              selected: selectedMinutes == const [25, 40, 60][i],
                              onTap: () =>
                                  onMinutesChanged(const [25, 40, 60][i]),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: FilledButton(
                        onPressed: loading ? null : onGenerate,
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.accent,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: AppColors.obsidianLine,
                          minimumSize: const Size.fromHeight(50),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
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
                    const SizedBox(width: 10),
                    Semantics(
                      button: true,
                      label: '语音输入',
                      child: SizedBox(
                        width: 50,
                        height: 50,
                        child: OutlinedButton(
                          onPressed: loading ? null : onVoice,
                          style: OutlinedButton.styleFrom(
                            padding: EdgeInsets.zero,
                            backgroundColor: AppColors.obsidianSurface,
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white24),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          child: const Icon(Icons.mic_none_rounded, size: 21),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _DurationCell extends StatelessWidget {
  const _DurationCell({
    required this.minutes,
    required this.selected,
    required this.onTap,
  });

  final int minutes;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? Colors.white.withValues(alpha: 0.08) : Colors.transparent,
    child: InkWell(
      onTap: onTap,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 12, 6, 14),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '$minutes',
                    maxLines: 1,
                    style: TextStyle(
                      color: selected ? Colors.white : Colors.white54,
                      fontSize: 28,
                      height: 1.05,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.8,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '分钟',
                  maxLines: 1,
                  style: TextStyle(
                    color: selected ? Colors.white70 : Colors.white38,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          if (selected)
            Container(height: 3, width: double.infinity, color: AppColors.accent),
        ],
      ),
    ),
  );
}

class _IndexNavRow extends StatelessWidget {
  const _IndexNavRow({
    required this.index,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final String index;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 2),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              child: Text(
                index,
                style: const TextStyle(
                  color: AppColors.muted,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppColors.text,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  color: AppColors.muted,
                  fontSize: 12,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ),
            const SizedBox(width: 8),
            const Text(
              '→',
              style: TextStyle(
                color: AppColors.text,
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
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
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: AppColors.panel,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: AppColors.line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Row(
              children: [
                CadenceSlashBar(width: 4, height: 12),
                SizedBox(width: 7),
                Text(
                  '今天的状态',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                ),
              ],
            ),
            Row(
              children: [
                IconButton(
                  onPressed: onVoice,
                  tooltip: '语音输入',
                  icon: const Icon(
                    Icons.mic_none_rounded,
                    color: AppColors.accent,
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
          decoration: const InputDecoration(
            hintText: '例如：今天 40 分钟，状态一般，不想练腿',
            filled: true,
            fillColor: AppColors.panelSoft,
          ),
        ),
        const SizedBox(height: 14),
        const Text(
          '可用时间',
          style: TextStyle(
            color: AppColors.muted,
            fontSize: 11,
            fontWeight: FontWeight.w700,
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
        const Text(
          '精力与避开部位',
          style: TextStyle(
            color: AppColors.muted,
            fontSize: 11,
            fontWeight: FontWeight.w700,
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
    padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
    decoration: const BoxDecoration(
      color: AppColors.panel,
      border: Border(
        left: BorderSide(color: AppColors.accent, width: 3),
        top: BorderSide(color: AppColors.line),
        right: BorderSide(color: AppColors.line),
        bottom: BorderSide(color: AppColors.line),
      ),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '继续未完成训练',
                style: TextStyle(
                  color: AppColors.accent,
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                  letterSpacing: 0.4,
                ),
              ),
            ),
            TextButton(
              onPressed: onDiscard,
              style: TextButton.styleFrom(
                foregroundColor: AppColors.muted,
                minimumSize: const Size(0, 30),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('放弃', style: TextStyle(fontSize: 12)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '${session.plan.title} · 已完成 ${session.completedSets} 组',
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 16,
            color: AppColors.text,
            fontFeatures: AppTextStyles.tabular,
          ),
        ),
        const SizedBox(height: 14),
        FilledButton(onPressed: onResume, child: const Text('继续训练  →')),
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
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: const BoxDecoration(
      border: Border.symmetric(horizontal: BorderSide(color: AppColors.line)),
    ),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '上次安排',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppColors.muted,
                ),
              ),
              Text(
                intent.summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.text,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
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
            foregroundColor: AppColors.accent,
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
  Widget build(BuildContext context) => Material(
    key: const Key('today_record'),
    color: AppColors.sageSoft,
    child: InkWell(
      onTap: onOpen,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
        decoration: const BoxDecoration(
          border: Border(
            left: BorderSide(color: AppColors.sage, width: 3.5),
            top: BorderSide(color: AppColors.sageBorder),
            right: BorderSide(color: AppColors.sageBorder),
            bottom: BorderSide(color: AppColors.sageBorder),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '今日训练已完成',
                    style: TextStyle(
                      color: AppColors.sage,
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${_durationLabel(seconds)} · $sets 个有效组',
                    style: const TextStyle(
                      color: AppColors.text,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                ],
              ),
            ),
            const Text(
              '→',
              style: TextStyle(
                color: AppColors.sage,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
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
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 20),
        decoration: const BoxDecoration(
          border: Border.symmetric(
            horizontal: BorderSide(color: AppColors.line),
          ),
        ),
        child: const Text(
          '还没有训练记录。完成第一次训练后，这里会显示真实数据。',
          style: TextStyle(color: AppColors.muted, fontSize: 14, height: 1.5),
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

    return Material(
      color: AppColors.panel,
      child: InkWell(
        onTap: onOpen,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: const BoxDecoration(
            border: Border.symmetric(
              horizontal: BorderSide(color: AppColors.line),
            ),
          ),
          child: IntrinsicHeight(
            child: Row(
              children: [
                SizedBox(
                  width: 44,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        '${value.completedAt.day}'.padLeft(2, '0'),
                        style: const TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: AppColors.text,
                          fontFeatures: AppTextStyles.tabular,
                          height: 1.05,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${value.completedAt.month}月',
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
                const VerticalDivider(
                  width: 22,
                  thickness: 1,
                  color: AppColors.line,
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        value.planTitle ?? '训练记录',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: AppColors.text,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${_durationLabel(value.durationSeconds)} · ${value.completedSets} 组 · ${value.completedSetsByExercise.length} 个动作',
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                const Text(
                  '→',
                  style: TextStyle(color: AppColors.muted, fontSize: 16),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

bool _isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _durationLabel(int seconds) =>
    seconds < 60 ? '不足 1 分钟' : '${seconds ~/ 60} 分钟';
