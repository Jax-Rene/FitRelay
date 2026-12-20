import 'dart:async';

import 'package:flutter/material.dart';

import '../models/workout_plan.dart';
import '../services/health_connect_service.dart';
import '../theme/app_theme.dart';
import 'brand_mark.dart';

/// Displays an animated deep-thinking reasoning timeline while a workout plan is generated.
Future<PlanGenerationResult?> showPlanThinkingSheet(
  BuildContext context, {
  required Future<PlanGenerationResult> Function() task,
  required int minutes,
  required int energyLevel,
  HealthSnapshot? healthSnapshot,
  int recentWorkoutCount = 0,
}) {
  return showModalBottomSheet<PlanGenerationResult>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    isScrollControlled: true,
    builder: (context) => _PlanThinkingSheet(
      task: task,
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
    required this.minutes,
    required this.energyLevel,
    required this.healthSnapshot,
    required this.recentWorkoutCount,
  });

  final Future<PlanGenerationResult> Function() task;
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

  int _activeStep = 0;
  int _detailTick = 0;
  bool _completed = false;
  String? _summaryLine;
  Object? _error;
  Timer? _stepTimer;
  Timer? _detailTimer;
  Timer? _closeTimer;

  static const _composingHints = [
    '平衡上/下肢推拉比例与核心激活',
    '根据近期训练历史校准参考重量',
    '控制总时长与组间休息节奏',
  ];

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
    _stepTimer = Timer.periodic(const Duration(milliseconds: 700), (timer) {
      if (!mounted || _completed) {
        timer.cancel();
        return;
      }
      if (_activeStep < 2) {
        setState(() => _activeStep++);
      } else {
        timer.cancel();
      }
    });
    _detailTimer = Timer.periodic(const Duration(milliseconds: 1100), (timer) {
      if (!mounted || _completed) {
        timer.cancel();
        return;
      }
      setState(() => _detailTick++);
    });

    unawaited(_executeTask());
  }

  Future<void> _executeTask() async {
    try {
      final result = await widget.task();
      if (!mounted) return;
      _stepTimer?.cancel();
      _detailTimer?.cancel();
      setState(() {
        _activeStep = 3;
        _completed = true;
        _summaryLine = switch (result) {
          WorkoutPlanResult(:final plan) =>
            '已生成「${plan.title}」· ${plan.exercises.length} 个动作',
          StopGuidanceResult() => '检测到身体不适风险，已切换休息建议',
        };
      });
      final delay = MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 420);
      _closeTimer = Timer(delay, () {
        if (mounted) Navigator.of(context).pop(result);
      });
    } catch (error) {
      if (!mounted) return;
      _stepTimer?.cancel();
      _detailTimer?.cancel();
      setState(() => _error = error);
    }
  }

  @override
  void dispose() {
    _stepTimer?.cancel();
    _detailTimer?.cancel();
    _closeTimer?.cancel();
    _orbController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final energyLabel = widget.energyLevel <= 2
        ? '偏累'
        : widget.energyLevel >= 4
        ? '精力充足'
        : '状态正常';
    final healthDetail = widget.healthSnapshot?.sleep != null
        ? '昨晚睡眠 ${widget.healthSnapshot!.sleep!.formattedDuration}'
        : widget.healthSnapshot?.stepsToday != null
        ? '今日步数 ${widget.healthSnapshot!.stepsToday}'
        : '未连接健康数据，按当前输入估算';
    final recordDetail = widget.recentWorkoutCount > 0
        ? '结合本机 ${widget.recentWorkoutCount} 次历史记录校准负荷'
        : '从保守可探索重量起点开始';

    final steps = [
      (
        title: '感知今日状态',
        detail: '${widget.minutes} 分钟 · $energyLabel · $healthDetail',
      ),
      (title: '评估恢复与能力', detail: recordDetail),
      (
        title: '教练深度编排中',
        detail: _composingHints[_detailTick % _composingHints.length],
      ),
      (title: '安全校验完成', detail: _summaryLine ?? '校验动作范围、时长与强度上限'),
    ];

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 8, 22, 26),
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
                        color: _completed
                            ? AppColors.sageSoft
                            : AppColors.accentSoft,
                        boxShadow: [
                          BoxShadow(
                            color:
                                (_completed ? AppColors.sage : AppColors.accent)
                                    .withValues(alpha: 0.14 + 0.16 * t),
                            blurRadius: 10 + 10 * t,
                            spreadRadius: 1 + 3 * t,
                          ),
                        ],
                      ),
                      child: child,
                    );
                  },
                  child: _completed
                      ? const Icon(
                          Icons.check_rounded,
                          color: AppColors.sage,
                          size: 26,
                        )
                      : const BrandMark(size: 26, showTile: false),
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
                            : '正在为你定制计划…',
                        style: const TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: AppColors.text,
                          letterSpacing: -0.3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _error != null
                            ? '网络或服务异常，你可以直接重试'
                            : '综合恢复状态、动作库与安全边界',
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppColors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            if (_error != null) ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.dangerSoft,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  _error.toString(),
                  style: const TextStyle(color: AppColors.danger, fontSize: 13),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('关闭'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: () {
                        setState(() {
                          _error = null;
                          _activeStep = 0;
                        });
                        _startWorkflow();
                      },
                      child: const Text('重试'),
                    ),
                  ),
                ],
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: AppColors.panelSoft,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Column(
                  children: [
                    for (var i = 0; i < steps.length; i++) ...[
                      if (i > 0) const SizedBox(height: 14),
                      _ThinkingStepRow(
                        title: steps[i].title,
                        detail: steps[i].detail,
                        isDone: i < _activeStep || _completed,
                        isActive: i == _activeStep && !_completed,
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ThinkingStepRow extends StatelessWidget {
  const _ThinkingStepRow({
    required this.title,
    required this.detail,
    required this.isDone,
    required this.isActive,
  });

  final String title;
  final String detail;
  final bool isDone;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    final badgeColor = isDone
        ? AppColors.sage
        : isActive
        ? AppColors.accent
        : AppColors.lineStrong;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: SizedBox(
            width: 20,
            height: 20,
            child: isDone
                ? Container(
                    decoration: const BoxDecoration(
                      color: AppColors.sage,
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.check_rounded,
                      size: 13,
                      color: Colors.white,
                    ),
                  )
                : isActive
                ? const CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: AppColors.accent,
                  )
                : Container(
                    margin: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: badgeColor,
                      shape: BoxShape.circle,
                    ),
                  ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: isDone || isActive
                      ? FontWeight.w700
                      : FontWeight.w500,
                  color: isDone || isActive ? AppColors.text : AppColors.muted,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                detail,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.muted,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
