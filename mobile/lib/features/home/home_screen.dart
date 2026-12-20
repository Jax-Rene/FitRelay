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
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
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
    this.store,
  });

  final DateTime? date;
  final Future<void> Function()? onLogout;
  final EnvironmentService? environmentService;
  final ApiClient? apiClient;
  final VoiceInputService? voiceInputService;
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

  @override
  void initState() {
    super.initState();
    FitRelayStore.revision.addListener(_onStoreChanged);
    _restore();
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
          SnackBar(
            content: Text('$message，点击状态栏可重试。'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _environmentLoading = false);
    }
  }

  Future<void> _startVoiceCheckIn() async {
    HapticFeedback.selectionClick();
    final result = await _voiceInputService.listen(
      prompt: '说说今天有多少时间、状态如何、想练哪里',
    );
    if (!mounted) return;
    if (result.hasText) {
      final parsed = CheckInParser.parse(result.transcript!);
      setState(() {
        _controller.text = result.transcript!;
        _selectedMinutes = parsed.availableMinutes;
        _selectedEnergy = parsed.energyLevel;
        _avoidedFocus
          ..clear()
          ..addAll(parsed.avoidedFocus);
        _keyboard = true;
      });
    } else {
      setState(() => _keyboard = true);
      if (result.errorMessage != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(result.errorMessage!)),
        );
      }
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.message),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _loading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('计划生成失败，请稍后重试'),
          behavior: SnackBarBehavior.floating,
        ),
      );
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
        (_environmentLoading ? '正在定位…' : '定位未更新');
    final weatherLabel =
        _environment?.weatherLabel ??
        (_environmentLoading ? '天气同步中…' : '天气未更新');
    final humidityLabel = _environment?.humidityLabel ?? '湿度 --';
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        dateLabel,
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Semantics(
                        container: true,
                        label: _environment == null ? '环境信息更新中' : '环境信息已更新',
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _StatusPill(
                              icon: Icons.location_on_outlined,
                              label: locationLabel,
                              onTap: _refreshEnvironment,
                            ),
                            _StatusPill(
                              icon: _weatherIcon(weatherLabel),
                              label: weatherLabel,
                              onTap: _refreshEnvironment,
                            ),
                            _StatusPill(
                              icon: Icons.water_drop_outlined,
                              label: humidityLabel,
                              onTap: _refreshEnvironment,
                            ),
                          ],
                        ),
                      ),
                      if (_environmentError != null) ...[
                        const SizedBox(height: 6),
                        Text(
                          '$_environmentError · 点击上方重试',
                          style: const TextStyle(
                            color: AppColors.orange,
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                Semantics(
                  button: true,
                  label: '个人中心',
                  child: Material(
                    color: AppColors.panelSoft,
                    shape: const CircleBorder(),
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
                        width: 48,
                        height: 48,
                        child: Center(child: Icon(Icons.person_rounded)),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Text(
              hasTodayRecord ? '今天练得不错。' : '今天怎么练？',
              style: Theme.of(context).textTheme.displaySmall,
            ),
            const SizedBox(height: 8),
            Text(
              hasTodayRecord ? '把这次状态留给下一次训练。' : '告诉我时间和状态，剩下的交给 AI。',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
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
              _KeyboardEntry(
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
              _VoiceEntry(
                loading: _loading,
                onVoice: _startVoiceCheckIn,
                onKeyboard: () => setState(() => _keyboard = true),
              ),
              if (_lastIntent != null) ...[
                const SizedBox(height: 12),
                _ReuseIntentCard(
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
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: _QuickActionCard(
                    icon: Icons.grid_view_rounded,
                    color: AppColors.violet,
                    title: '动作库',
                    subtitle: '查看标准演示',
                    onTap: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => const ExerciseLibraryScreen(),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _QuickActionCard(
                    icon: hasTodayRecord
                        ? Icons.restart_alt_rounded
                        : Icons.play_arrow_rounded,
                    color: AppColors.lime,
                    title: hasTodayRecord ? '重新开练' : '快速开练',
                    subtitle: hasTodayRecord ? '重新生成今天的计划' : '60 分钟 · 全身',
                    onTap: _generate,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 30),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  '上一次训练',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                ),
                TextButton.icon(
                  onPressed: _records.isEmpty
                      ? null
                      : () => Navigator.of(context).push<void>(
                          MaterialPageRoute(
                            builder: (_) => HistoryScreen(records: _records),
                          ),
                        ),
                  label: const Text('查看历史'),
                  icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                ),
              ],
            ),
            const SizedBox(height: 14),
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

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.icon, required this.label, this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: onTap != null,
    label: '$label，点击刷新',
    child: Material(
      color: AppColors.panel,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: AppColors.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: AppColors.muted),
              const SizedBox(width: 5),
              Text(
                label,
                style: const TextStyle(color: AppColors.muted, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _QuickActionCard extends StatelessWidget {
  const _QuickActionCard({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.panel,
    borderRadius: BorderRadius.circular(20),
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.all(15),
        decoration: BoxDecoration(
          border: Border.all(color: AppColors.line),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: color.withValues(alpha: .14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 21),
            ),
            const SizedBox(height: 18),
            Text(title, style: const TextStyle(fontWeight: FontWeight.w900)),
            const SizedBox(height: 3),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.muted, fontSize: 11),
            ),
          ],
        ),
      ),
    ),
  );
}

String homeDateLabel(DateTime date) {
  const weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
  return '${date.month} 月 ${date.day} 日 · ${weekdays[date.weekday - 1]}';
}

class _VoiceEntry extends StatelessWidget {
  const _VoiceEntry({
    required this.loading,
    required this.onVoice,
    required this.onKeyboard,
  });

  final bool loading;
  final VoidCallback onVoice;
  final VoidCallback onKeyboard;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    borderRadius: BorderRadius.circular(28),
    clipBehavior: Clip.antiAlias,
    child: Ink(
      height: 236,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFE4FF67), AppColors.lime, AppColors.limeDeep],
        ),
      ),
      child: Stack(
        children: [
          const Positioned(right: -38, bottom: -58, child: _HeroRings()),
          Positioned.fill(
            child: InkWell(
              onTap: loading ? null : onVoice,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(
                              0xFF11130D,
                            ).withValues(alpha: .1),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: const Text(
                            'AI COACH · 约 20 秒',
                            style: TextStyle(
                              color: Color(0xFF29340E),
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              letterSpacing: .4,
                            ),
                          ),
                        ),
                        const Spacer(),
                        Semantics(
                          button: true,
                          label: '切换到键盘输入',
                          child: Material(
                            color: const Color(
                              0xFF11130D,
                            ).withValues(alpha: .1),
                            shape: const CircleBorder(),
                            child: IconButton(
                              onPressed: onKeyboard,
                              tooltip: '键盘输入',
                              color: const Color(0xFF25300C),
                              icon: const Icon(Icons.keyboard_alt_outlined),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const Spacer(),
                    Container(
                      width: 54,
                      height: 54,
                      decoration: const BoxDecoration(
                        color: Color(0xFF11130D),
                        shape: BoxShape.circle,
                      ),
                      child: loading
                          ? const Padding(
                              padding: EdgeInsets.all(16),
                              child: CircularProgressIndicator(
                                color: AppColors.lime,
                                strokeWidth: 2.5,
                              ),
                            )
                          : const Icon(
                              Icons.auto_awesome_rounded,
                              color: AppColors.lime,
                              size: 31,
                            ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      loading ? '正在理解你的状态…' : '快速生成今天计划',
                      style: const TextStyle(
                        color: Color(0xFF11130D),
                        fontSize: 23,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -.4,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      '基于你的资料生成，也可先补充状态',
                      style: TextStyle(
                        color: Color(0xFF46541E),
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _HeroRings extends StatelessWidget {
  const _HeroRings();

  @override
  Widget build(BuildContext context) => Container(
    width: 170,
    height: 170,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(
        color: const Color(0xFF11130D).withValues(alpha: .12),
        width: 26,
      ),
    ),
    child: Container(
      margin: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: const Color(0xFF11130D).withValues(alpha: .12),
          width: 16,
        ),
      ),
    ),
  );
}

class _KeyboardEntry extends StatelessWidget {
  const _KeyboardEntry({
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
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: AppColors.panel,
      borderRadius: BorderRadius.circular(22),
      border: Border.all(color: AppColors.line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              '说说今天的状态',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            Row(
              children: [
                IconButton(
                  onPressed: onVoice,
                  tooltip: '语音输入',
                  icon: const Icon(
                    Icons.mic_none_rounded,
                    color: AppColors.lime,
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
            border: InputBorder.none,
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          '可用时间',
          style: TextStyle(color: AppColors.muted, fontSize: 11),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [25, 40, 60, 75].map((min) {
            return ChoiceChip(
              label: Text('$min 分'),
              selected: selectedMinutes == min,
              onSelected: (_) => onMinutesChanged(min),
            );
          }).toList(),
        ),
        const SizedBox(height: 10),
        const Text(
          '精力与避开部位',
          style: TextStyle(color: AppColors.muted, fontSize: 11),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ChoiceChip(
              label: const Text('偏累'),
              selected: selectedEnergy <= 2,
              onSelected: (_) => onEnergyChanged(2),
            ),
            ChoiceChip(
              label: const Text('正常'),
              selected: selectedEnergy == 3,
              onSelected: (_) => onEnergyChanged(3),
            ),
            ChoiceChip(
              label: const Text('很好'),
              selected: selectedEnergy >= 4,
              onSelected: (_) => onEnergyChanged(4),
            ),
            FilterChip(
              label: const Text('不练腿'),
              selected: avoidedFocus.contains('legs'),
              onSelected: (_) => onToggleAvoid('legs'),
            ),
            FilterChip(
              label: const Text('不做有氧'),
              selected: avoidedFocus.contains('cardio'),
              onSelected: (_) => onToggleAvoid('cardio'),
            ),
          ],
        ),
        const SizedBox(height: 14),
        FilledButton(
          onPressed: loading ? null : onGenerate,
          child: Text(loading ? '正在生成…' : '理解并生成计划  →'),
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
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: const Color(0xFF1F2716),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: AppColors.lime.withValues(alpha: .65)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.play_circle_fill_rounded, color: AppColors.lime),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                '继续未完成训练',
                style: TextStyle(
                  color: AppColors.lime,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            TextButton(
              onPressed: onDiscard,
              child: const Text(
                '放弃',
                style: TextStyle(color: AppColors.muted, fontSize: 12),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '${session.plan.title} · 已完成 ${session.completedSets} 组',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: onResume,
          child: const Text('继续训练  →'),
        ),
      ],
    ),
  );
}

class _ReuseIntentCard extends StatelessWidget {
  const _ReuseIntentCard({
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
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: AppColors.panel,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: AppColors.line),
    ),
    child: Row(
      children: [
        const Icon(Icons.history_rounded, color: AppColors.lime, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '复用上次训练意图',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 2),
              Text(
                intent.summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppColors.muted, fontSize: 11),
              ),
            ],
          ),
        ),
        TextButton(onPressed: onEdit, child: const Text('修改')),
        TextButton(
          onPressed: loading ? null : onReuse,
          child: const Text('直接开练'),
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
    borderRadius: BorderRadius.circular(22),
    child: Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFF1B2116),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: const Color(0xFF3F4925)),
      ),
      child: Row(
        children: [
          const Icon(Icons.check_circle, color: AppColors.lime, size: 38),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '今日训练已完成',
                  style: TextStyle(
                    color: AppColors.lime,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 5),
                Text('${_durationLabel(seconds)} · $sets 个有效组'),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, color: AppColors.muted),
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
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: AppColors.panel,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.line),
        ),
        child: const Text(
          '还没有训练记录。完成第一次训练后，这里会显示真实数据。',
          style: TextStyle(color: AppColors.muted),
        ),
      );
    }
    final value = record!;
    final muscles = value.completedSetsByExercise.keys
        .map(muscleForExercise)
        .where((m) => m != '有氧' && m != '全身')
        .toSet();
    final headlineText = value.headline?.trim().isNotEmpty == true
        ? value.headline!
        : muscles.isNotEmpty
        ? '主要覆盖：${muscles.take(4).join('、')}，点击查看完整复盘。'
        : '点击查看本次训练总结。';
    return InkWell(
      onTap: onOpen,
      borderRadius: BorderRadius.circular(16),
      child: Column(
        children: [
          Row(
            children: [
              SizedBox(
                width: 48,
                child: Column(
                  children: [
                    Text(
                      '${value.completedAt.day}'.padLeft(2, '0'),
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      '${value.completedAt.month} 月',
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${value.planTitle ?? '训练记录'} · ${_durationLabel(value.durationSeconds)}',
                      style: const TextStyle(fontWeight: FontWeight.w900),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${value.completedSets} 个有效组 · ${value.completedSetsByExercise.length} 个动作',
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF182014),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.check_circle_outline_rounded,
                  color: AppColors.lime,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    headlineText,
                    style: const TextStyle(fontSize: 11),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

bool _isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

String _durationLabel(int seconds) =>
    seconds < 60 ? '不足 1 分钟' : '${seconds ~/ 60} 分钟';

IconData _weatherIcon(String label) {
  if (label.contains('雨')) return Icons.umbrella_outlined;
  if (label.contains('雪')) return Icons.ac_unit_rounded;
  if (label.contains('云') || label.contains('雾')) {
    return Icons.cloud_outlined;
  }
  return Icons.wb_sunny_outlined;
}
