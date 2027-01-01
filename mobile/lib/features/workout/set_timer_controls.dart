part of 'workout_screen.dart';

/// Timed sets deliberately have a different primary action from strength sets.
/// Reaching zero never records work on behalf of the athlete.
class _SetTimerControls extends StatelessWidget {
  const _SetTimerControls({
    super.key,
    required this.timer,
    required this.started,
    required this.now,
    required this.onToggle,
    required this.onAdjust,
    required this.onEdit,
    required this.onReset,
    required this.onLog,
    required this.onEffort,
    required this.enabled,
    required this.compact,
    this.loadLabel,
    this.loadSemanticsLabel,
    this.onEditLoad,
  });

  final SetTimer timer;
  final bool started;
  final int now;
  final bool enabled;
  final bool compact;
  final VoidCallback onToggle;
  final bool Function(int direction) onAdjust;
  final VoidCallback onEdit;
  final VoidCallback onReset;
  final VoidCallback onLog;
  final VoidCallback onEffort;
  final String? loadLabel;
  final String? loadSemanticsLabel;
  final VoidCallback? onEditLoad;

  static String _digits(int seconds) =>
      '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final timer = this.timer;
    final target = timer.targetSeconds;
    final elapsed = timer.elapsedMsAt(now);

    final done = timer.isDoneAt(now);
    final running = timer.isRunning && !done;
    final color = done ? c.sage : c.accent;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppMotion.short;
    final status = done
        ? '目标达成'
        : running
        ? '剩余时间'
        : started
        ? '已暂停'
        : '目标时长';
    final action = done
        ? '完成并记录'
        : running
        ? '暂停计时'
        : started
        ? '继续计时'
        : '开始计时';
    final clock = _digits(timer.remainingSecondsAt(now));
    final canEdit = enabled && !started;
    final canEditLoad = canEdit && onEditLoad != null;
    final load = loadLabel;
    final label = formatSetDuration(target);

    Widget step(int delta) => _RepeatableCircleButton(
      key: ValueKey(delta > 0 ? 'reps_plus_button' : 'reps_minus_button'),
      icon: delta > 0 ? Icons.add_rounded : Icons.remove_rounded,
      tooltip: delta > 0 ? '增加时长' : '减少时长',
      size: 48,
      onStep:
          !canEdit ||
              (delta > 0 ? target >= SetTimer.maxTargetSeconds : target <= 1)
          ? null
          : () => onAdjust(delta),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (load != null) ...[
          Semantics(
            button: canEditLoad,
            label: loadSemanticsLabel ?? load,
            excludeSemantics: true,
            child: Material(
              color: c.panelSoft,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: InkWell(
                key: const ValueKey('set_timer_weight_button'),
                onTap: canEditLoad ? onEditLoad : null,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border: Border.all(
                      color: canEditLoad ? c.lineStrong : c.line,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.fitness_center_rounded,
                        size: 15,
                        color: canEditLoad ? c.accent : c.muted,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          load,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: canEditLoad ? c.text : c.textSecondary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                      ),
                      if (canEditLoad) ...[
                        const SizedBox(width: 4),
                        Icon(Icons.edit_rounded, size: 13.5, color: c.muted),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
          SizedBox(height: compact ? 10 : 14),
        ],
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final diameter = math.min(
              compact ? 187.0 : 248.0,
              (width - 112).clamp(156.0, 248.0),
            );
            final stackControls = width < 268;
            final ring = Semantics(
              key: const ValueKey('set_timer_dial'),
              button: canEdit,
              label: '$status $clock${canEdit ? '，点按设置时长' : ''}',
              excludeSemantics: true,
              onTap: canEdit ? onEdit : null,
              child: AdjustmentScrubber(
                onStep: canEdit ? onAdjust : null,
                onTap: canEdit ? onEdit : null,
                child: SizedBox.square(
                  dimension: diameter,
                  child: RepaintBoundary(
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(end: elapsed / timer.targetMs),
                      duration: duration == Duration.zero
                          ? Duration.zero
                          : const Duration(milliseconds: 450),
                      curve: AppMotion.standard,
                      builder: (context, progress, child) => CustomPaint(
                        painter: _SetDialPainter(
                          progress,
                          color,
                          c.lineStrong,
                          c.background,
                        ),
                        child: child,
                      ),
                      child: Padding(
                        padding: EdgeInsets.all(diameter * 0.137),
                        child: FittedBox(
                          fit: BoxFit.contain,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              AnimatedValueText(
                                status,
                                style: TextStyle(
                                  color: c.textSecondary,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 15,
                                ),
                              ),
                              const SizedBox(height: 4),
                              AnimatedValueText(
                                clock,
                                key: const ValueKey('set_timer_time'),
                                slideOffset: 3,
                                style: TextStyle(
                                  color: c.text,
                                  fontSize: 61,
                                  height: 1.14,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -1.8,
                                  fontFeatures: AppTextStyles.tabular,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                started
                                    ? '已练 ${_digits(elapsed ~/ 1000)}'
                                    : '滑动或点按修改',
                                style: TextStyle(
                                  color: c.muted,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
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
              ),
            );
            if (started) return Center(child: ring);
            if (stackControls) {
              return Column(
                children: [
                  ring,
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [step(-1), step(1)],
                  ),
                ],
              );
            }
            return Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [step(-1), ring, step(1)],
            );
          },
        ),
        SizedBox(height: compact ? 14 : 26),
        TactilePress(
          enabled: enabled,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 286),
            child: FilledButton(
              key: ValueKey(done ? 'complete_set_button' : 'set_timer_toggle'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(double.infinity, 60),
                backgroundColor: color,
                foregroundColor: c.onAccent,
                animationDuration: duration,
                padding: const EdgeInsets.symmetric(
                  vertical: 12,
                  horizontal: 18,
                ),
                shape: const StadiumBorder(),
              ),
              onPressed: !enabled
                  ? null
                  : done
                  ? onLog
                  : onToggle,
              onLongPress: enabled && done ? onEffort : null,
              child: AnimatedSwitcher(
                duration: duration,
                child: Row(
                  key: ValueKey(action),
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      done
                          ? Icons.check_rounded
                          : running
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                      size: 27,
                    ),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        action,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 18,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 5),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            if (started && !running)
              TextButton(
                key: const ValueKey('set_timer_reset'),
                onPressed: enabled ? onReset : null,
                style: TextButton.styleFrom(foregroundColor: c.textSecondary),
                child: const Text('重新计时'),
              ),
            if (!done)
              TextButton(
                key: ValueKey(
                  started ? 'set_timer_log_elapsed' : 'complete_set_button',
                ),
                onPressed: enabled && (!started || elapsed >= 1000)
                    ? onLog
                    : null,
                onLongPress: enabled && !started ? onEffort : null,
                style: TextButton.styleFrom(foregroundColor: c.textSecondary),
                child: Text(
                  !started
                      ? '直接记录 $label'
                      : running
                      ? '提前结束'
                      : '记录已练时间',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _SetDialPainter extends CustomPainter {
  const _SetDialPainter(this.progress, this.color, this.track, this.background);
  final double progress;
  final Color color;
  final Color track;
  final Color background;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - 7;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round
      ..color = track;
    canvas.drawCircle(center, radius, paint);
    const top = -math.pi / 2;
    const turn = math.pi * 2;
    if (progress > 0) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        top,
        turn * progress,
        false,
        paint..color = color,
      );
    }
    for (var i = 0; i < 60; i++) {
      final unit = Offset.fromDirection(top + turn * i / 60);
      final large = i % 5 == 0;
      paint
        ..strokeWidth = large ? 1.7 : 1
        ..color = i / 60 < progress ? color : track;
      canvas.drawLine(
        center + unit * (radius - 9),
        center + unit * (radius - (large ? 15 : 11)),
        paint,
      );
    }
    final head = center + Offset.fromDirection(top + turn * progress, radius);
    paint
      ..style = PaintingStyle.fill
      ..color = color;
    canvas.drawCircle(head, 7, paint);
    canvas.drawCircle(head, 3, paint..color = background);
  }

  @override
  bool shouldRepaint(_SetDialPainter old) =>
      old.progress != progress ||
      old.color != color ||
      old.track != track ||
      old.background != background;
}
