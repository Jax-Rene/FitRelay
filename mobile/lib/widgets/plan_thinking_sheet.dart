import 'dart:async';

import 'package:flutter/material.dart';

import '../models/workout_plan.dart';
import '../services/health_connect_service.dart';
import '../theme/app_theme.dart';
import 'brand_mark.dart';

/// Displays an honest, non-trapping loading sheet while a workout plan is
/// generated. Shows real elapsed time and offers an instant offline fallback
/// if network generation takes longer than 5 seconds.
Future<PlanGenerationResult?> showPlanThinkingSheet(
  BuildContext context, {
  required Future<PlanGenerationResult> Function() task,
  Future<PlanGenerationResult> Function()? fallbackTask,
  required int minutes,
  required int energyLevel,
  String? requestText,
  HealthSnapshot? healthSnapshot,
  int recentWorkoutCount = 0,
}) {
  return showModalBottomSheet<PlanGenerationResult>(
    context: context,
    isDismissible: true,
    enableDrag: true,
    isScrollControlled: true,
    builder: (context) => _PlanThinkingSheet(
      task: task,
      fallbackTask: fallbackTask,
      requestText: requestText,
      minutes: minutes,
      energyLevel: energyLevel,
      healthSnapshot: healthSnapshot,
      recentWorkoutCount: recentWorkoutCount,
    ),
  );
}

class _PlanThinkingSheet extends StatefulWidget {
  const _PlanThinkingSheet({
    required this.task,
    this.fallbackTask,
    required this.requestText,
    required this.minutes,
    required this.energyLevel,
    required this.healthSnapshot,
    required this.recentWorkoutCount,
  });

  final Future<PlanGenerationResult> Function() task;
  final Future<PlanGenerationResult> Function()? fallbackTask;
  final String? requestText;
  final int minutes;
  final int energyLevel;
  final HealthSnapshot? healthSnapshot;
  final int recentWorkoutCount;

  @override
  State<_PlanThinkingSheet> createState() => _PlanThinkingSheetState();
}

class _PlanThinkingSheetState extends State<_PlanThinkingSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _orbController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  int _elapsedSeconds = 0;
  bool _completed = false;
  bool _resolved = false;
  String? _summaryLine;
  Object? _error;
  Timer? _elapsedTimer;
  Timer? _closeTimer;

  @override
  void initState() {
    super.initState();
    _startWorkflow();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _orbController.stop();
    } else if (!_orbController.isAnimating) {
      _orbController.repeat(reverse: true);
    }
  }

  void _startWorkflow() {
    _elapsedTimer?.cancel();
    _elapsedSeconds = 0;
    _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted || _completed || _resolved) {
        timer.cancel();
        return;
      }
      setState(() => _elapsedSeconds++);
    });
    unawaited(_executeTask());
  }

  Future<void> _executeTask() async {
    try {
      final result = await widget.task();
      if (!mounted || _resolved) return;
      _completeWith(result);
    } catch (error) {
      if (!mounted || _resolved) return;
      _elapsedTimer?.cancel();
      setState(() => _error = error);
    }
  }

  Future<void> _useOfflineNow() async {
    final fallback = widget.fallbackTask;
    if (fallback == null || _resolved) return;
    AppHaptics.selection();
    try {
      final result = await fallback();
      if (!mounted || _resolved) return;
      _completeWith(result);
    } catch (error) {
      if (!mounted || _resolved) return;
      setState(() => _error = error);
    }
  }

  void _completeWith(PlanGenerationResult result) {
    _resolved = true;
    _elapsedTimer?.cancel();
    setState(() {
      _completed = true;
      _summaryLine = switch (result) {
        WorkoutPlanResult(:final plan) =>
          '已准备好「${plan.title}」· ${plan.exercises.length} 个动作',
        StopGuidanceResult() => '检测到身体不适风险，已切换休息建议',
      };
    });
    final delay = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 260);
    _closeTimer = Timer(delay, () {
      if (mounted) Navigator.of(context).pop(result);
    });
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    _closeTimer?.cancel();
    _orbController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final energyLabel = widget.energyLevel <= 2
        ? '偏累'
        : widget.energyLevel >= 4
        ? '很好'
        : '正常';
    final contextSummary = [
      '${widget.minutes} 分钟',
      '状态$energyLabel',
      if (widget.healthSnapshot?.sleep != null)
        '睡眠 ${widget.healthSnapshot!.sleep!.formattedDuration}',
      if (widget.recentWorkoutCount > 0)
        '参考近 ${widget.recentWorkoutCount} 次记录',
    ].join(' · ');

    final showOfflineShortcut =
        !_completed &&
        _error == null &&
        widget.fallbackTask != null &&
        _elapsedSeconds >= 5;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 6, 22, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                AnimatedBuilder(
                  animation: _orbController,
                  builder: (context, child) {
                    final t = _orbController.value;
                    return Container(
                      width: 48,
                      height: 48,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _completed ? c.sageSoft : c.accentSoft,
                        boxShadow: [
                          BoxShadow(
                            color: (_completed ? c.sage : c.accent).withValues(
                              alpha: 0.14 + 0.14 * t,
                            ),
                            blurRadius: 10 + 8 * t,
                            spreadRadius: 1 + 2 * t,
                          ),
                        ],
                      ),
                      child: child,
                    );
                  },
                  child: _completed
                      ? Icon(Icons.check_rounded, color: c.sage, size: 26)
                      : const BrandMark(size: 24, showTile: false),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _error != null
                            ? '生成遇到问题'
                            : _completed
                            ? '今日方案已就绪'
                            : '正在编排今日计划…',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: c.text,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        _error != null
                            ? '你可以重试，或直接用离线方案开练'
                            : _completed
                            ? (_summaryLine ?? contextSummary)
                            : _elapsedSeconds > 0
                            ? '已用 $_elapsedSeconds 秒 · 通常需要 6–12 秒'
                            : '正在结合你的时间与恢复状态…',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: c.muted,
                          fontFeatures: AppTextStyles.tabular,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (widget.requestText?.trim().isNotEmpty ?? false) ...[
              const SizedBox(height: 12),
              Text(
                '“${widget.requestText!.trim()}”',
                key: const ValueKey('plan_request_text'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.45,
                  color: c.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: c.panelSoft,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: c.line),
              ),
              child: Row(
                children: [
                  if (!_completed && _error == null) ...[
                    SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: c.accent,
                      ),
                    ),
                    const SizedBox(width: 12),
                  ] else if (_completed) ...[
                    Icon(Icons.check_circle_rounded, color: c.sage, size: 18),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: Text(
                      contextSummary,
                      style: TextStyle(
                        color: c.textSecondary,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: c.dangerSoft,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Text(
                  _error.toString().replaceFirst('Exception: ', ''),
                  style: TextStyle(color: c.danger, fontSize: 13),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  if (widget.fallbackTask != null) ...[
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _useOfflineNow,
                        child: const Text('离线开练'),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ] else ...[
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('关闭'),
                      ),
                    ),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: FilledButton(
                      onPressed: () {
                        setState(() => _error = null);
                        _startWorkflow();
                      },
                      child: const Text('重试'),
                    ),
                  ),
                ],
              ),
            ] else if (showOfflineShortcut) ...[
              const SizedBox(height: 14),
              OutlinedButton(
                onPressed: _useOfflineNow,
                child: const Text('先用离线计划开练'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
