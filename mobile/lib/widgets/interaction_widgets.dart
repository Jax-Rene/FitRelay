import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import 'adaptive_layout.dart';

// ---------------------------------------------------------------------------
// 1. 完成反馈按钮 (CompletionFeedbackButton)
// ---------------------------------------------------------------------------

/// Morphing completion button:
/// Tap -> shrinks into a circle -> draws a single-stroke checkmark ->
/// bursts a ring of particles -> optionally morphs back to full width.
class CompletionFeedbackButton extends StatefulWidget {
  const CompletionFeedbackButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.onValidate,
    this.backgroundColor,
    this.completedColor,
    this.foregroundColor,
    this.height = 54,
    this.borderRadius = 8,
    this.resetAfterComplete = true,
    this.delayCallbackUntilComplete = false,
    this.duration = const Duration(milliseconds: 860),
  });

  final String label;
  final VoidCallback? onPressed;
  final bool Function()? onValidate;
  final Color? backgroundColor;
  final Color? completedColor;
  final Color? foregroundColor;
  final double height;
  final double borderRadius;
  final bool resetAfterComplete;
  final bool delayCallbackUntilComplete;
  final Duration duration;

  @override
  State<CompletionFeedbackButton> createState() =>
      _CompletionFeedbackButtonState();
}

class _CompletionFeedbackButtonState extends State<CompletionFeedbackButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
  }

  bool _animating = false;
  bool _completedHeld = false;

  @override
  void didUpdateWidget(covariant CompletionFeedbackButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _handleTap() async {
    if (widget.onPressed == null || _animating || _completedHeld) return;
    if (widget.onValidate != null && !widget.onValidate!()) {
      return;
    }
    HapticFeedback.mediumImpact();
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      widget.onPressed?.call();
      return;
    }

    if (!widget.delayCallbackUntilComplete) {
      widget.onPressed?.call();
      if (!mounted) return;
    }

    setState(() => _animating = true);
    try {
      await _controller.forward(from: 0.0).orCancel;
    } on TickerCanceled {
      return;
    }
    if (!mounted) return;

    if (widget.resetAfterComplete) {
      _controller.value = 0.0;
      setState(() => _animating = false);
    } else {
      setState(() {
        _animating = false;
        _completedHeld = true;
      });
    }

    if (widget.delayCallbackUntilComplete && mounted) {
      widget.onPressed?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = widget.onPressed != null;
    final baseColor = enabled
        ? (widget.backgroundColor ?? c.accent)
        : c.lineStrong;
    final doneColor = widget.completedColor ?? c.sage;
    final fgColor = enabled
        ? (widget.foregroundColor ?? AppColors.contrastingOn(baseColor))
        : c.muted;
    final checkColor = AppColors.contrastingOn(doneColor);

    return LayoutBuilder(
      builder: (context, constraints) {
        final fullWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 220.0;

        return AnimatedBuilder(
          animation: _controller,
          builder: (context, child) {
            final t = _completedHeld ? 1.0 : _controller.value;

            // Phase timeline:
            // When resetAfterComplete:
            //   0.00 -> 0.22 shrink to circle
            //   0.00 -> 0.14 fade out label
            //   0.20 -> 0.52 draw checkmark stroke
            //   0.36 -> 0.78 particle burst + pop
            //   0.78 -> 1.00 morph back to button + fade label in
            // When !resetAfterComplete:
            //   0.00 -> 0.26 shrink to circle
            //   0.00 -> 0.16 fade out label
            //   0.22 -> 0.62 draw checkmark stroke
            //   0.44 -> 1.00 particle burst + pop (holds circle)
            double shrinkT;
            double labelOpacity;
            double checkT;
            double burstT;
            double colorT;

            if (widget.resetAfterComplete) {
              if (t <= 0.78) {
                shrinkT = _interval(t, 0.00, 0.22, Curves.easeInOutCubic);
                labelOpacity = 1.0 - _interval(t, 0.00, 0.14, Curves.easeOut);
                colorT = shrinkT;
              } else {
                final restore = _interval(t, 0.78, 1.00, Curves.easeOutCubic);
                shrinkT = 1.0 - restore;
                labelOpacity = _interval(t, 0.84, 1.00, Curves.easeOut);
                colorT = 1.0 - restore;
              }
              checkT = t <= 0.84
                  ? _interval(t, 0.20, 0.52, Curves.easeOutCubic)
                  : 0.0;
              burstT = _interval(t, 0.36, 0.78, Curves.easeOutCubic);
            } else {
              shrinkT = _interval(t, 0.00, 0.26, Curves.easeInOutCubic);
              labelOpacity = 1.0 - _interval(t, 0.00, 0.16, Curves.easeOut);
              colorT = shrinkT;
              checkT = _interval(t, 0.22, 0.62, Curves.easeOutCubic);
              burstT = _interval(t, 0.44, 1.00, Curves.easeOutCubic);
            }

            final currentWidth =
                fullWidth + (widget.height - fullWidth) * shrinkT;
            final currentRadius =
                widget.borderRadius +
                (widget.height / 2 - widget.borderRadius) * shrinkT;
            final fillColor = Color.lerp(baseColor, doneColor, colorT)!;

            final isBursting = burstT > 0.0 && burstT < 1.0;
            final popScale = isBursting
                ? 1.0 + 0.09 * math.sin(burstT * math.pi)
                : 1.0;

            return SizedBox(
              width: fullWidth,
              height: widget.height,
              child: Center(
                child: Stack(
                  alignment: Alignment.center,
                  clipBehavior: Clip.none,
                  children: [
                    if (isBursting)
                      IgnorePointer(
                        child: SizedBox(
                          width: widget.height * 2.5,
                          height: widget.height * 2.5,
                          child: CustomPaint(
                            painter: _CompletionParticlesPainter(
                              progress: burstT,
                              primaryColor: doneColor,
                              secondaryColor: c.accent,
                              tertiaryColor: c.amber,
                            ),
                          ),
                        ),
                      ),
                    Transform.scale(
                      scale: popScale,
                      child: SizedBox(
                        width: math.max(widget.height, currentWidth),
                        height: widget.height,
                        child: Material(
                          color: fillColor,
                          borderRadius: BorderRadius.circular(currentRadius),
                          child: InkWell(
                            onTap: enabled ? _handleTap : null,
                            borderRadius: BorderRadius.circular(currentRadius),
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                Opacity(
                                  opacity: labelOpacity.clamp(0.0, 1.0),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    child: Text(
                                      widget.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: fgColor,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 15,
                                        letterSpacing: -0.1,
                                      ),
                                    ),
                                  ),
                                ),
                                if (checkT > 0.0)
                                  IgnorePointer(
                                    child: SizedBox.square(
                                      dimension: widget.height * 0.56,
                                      child: CustomPaint(
                                        painter: _SingleStrokeCheckPainter(
                                          progress: checkT,
                                          color: checkColor,
                                          strokeWidth: 3.2,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

double _interval(double t, double begin, double end, Curve curve) {
  if (t <= begin) return 0.0;
  if (t >= end) return 1.0;
  return curve.transform((t - begin) / (end - begin));
}

class _SingleStrokeCheckPainter extends CustomPainter {
  const _SingleStrokeCheckPainter({
    required this.progress,
    required this.color,
    required this.strokeWidth,
  });

  final double progress;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width * 0.16, size.height * 0.52)
      ..lineTo(size.width * 0.42, size.height * 0.78)
      ..lineTo(size.width * 0.86, size.height * 0.24);

    final metric = path.computeMetrics().first;
    final drawn = metric.extractPath(
      0,
      metric.length * progress.clamp(0.0, 1.0),
    );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(drawn, paint);
  }

  @override
  bool shouldRepaint(covariant _SingleStrokeCheckPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.strokeWidth != strokeWidth;
}

class _CompletionParticlesPainter extends CustomPainter {
  const _CompletionParticlesPainter({
    required this.progress,
    required this.primaryColor,
    required this.secondaryColor,
    required this.tertiaryColor,
  });

  final double progress;
  final Color primaryColor;
  final Color secondaryColor;
  final Color tertiaryColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseRadius = size.shortestSide * 0.22;
    final travel = size.shortestSide * 0.25;
    final alpha = (1.0 - Curves.easeIn.transform(progress)).clamp(0.0, 1.0);
    const count = 12;

    for (var i = 0; i < count; i++) {
      final angle = (i * 2 * math.pi / count) - math.pi / 2;
      final dir = Offset(math.cos(angle), math.sin(angle));
      final wobble = (i.isEven ? 1.0 : 0.76);
      final dist = baseRadius + travel * progress * wobble;
      final pos = center + dir * dist;
      final color = switch (i % 3) {
        0 => primaryColor,
        1 => secondaryColor,
        _ => tertiaryColor,
      }.withValues(alpha: alpha);

      if (i % 3 == 0) {
        final paint = Paint()
          ..color = color
          ..strokeWidth = 2.4 * (1.0 - progress * 0.45)
          ..strokeCap = StrokeCap.round;
        final tail = center + dir * (dist - 6.0 * (1.0 - progress * 0.5));
        canvas.drawLine(tail, pos, paint);
      } else if (i % 3 == 1) {
        canvas.drawCircle(
          pos,
          3.0 * (1.0 - progress * 0.45),
          Paint()..color = color,
        );
      } else {
        canvas.drawCircle(
          pos,
          3.2 * (1.0 - progress * 0.3),
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CompletionParticlesPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.secondaryColor != secondaryColor ||
      oldDelegate.tertiaryColor != tertiaryColor;
}

// ---------------------------------------------------------------------------
// 2. 勾选联动 (LinkedProgressRing + RollingDigitText)
// ---------------------------------------------------------------------------

/// Smoothly animating circular progress ring with leading tip glow.
class LinkedProgressRing extends StatelessWidget {
  const LinkedProgressRing({
    super.key,
    required this.progress,
    this.size = 46,
    this.strokeWidth = 4.5,
    this.activeColor,
    this.trackColor,
    this.center,
    this.duration = const Duration(milliseconds: 420),
  });

  final double progress;
  final double size;
  final double strokeWidth;
  final Color? activeColor;
  final Color? trackColor;
  final Widget? center;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final clamped = progress.clamp(0.0, 1.0);
    final resolvedActive = activeColor ?? c.accent;
    final resolvedTrack = trackColor ?? c.lineStrong.withValues(alpha: 0.45);
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    Widget buildRing(double value) => SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _LinkedProgressRingPainter(
          progress: value,
          strokeWidth: strokeWidth,
          activeColor: resolvedActive,
          trackColor: resolvedTrack,
        ),
        child: center == null ? null : Center(child: center),
      ),
    );

    if (disableAnimations) {
      return buildRing(clamped);
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: clamped),
      duration: duration,
      curve: Curves.easeOutCubic,
      builder: (context, value, _) => buildRing(value),
    );
  }
}

class _LinkedProgressRingPainter extends CustomPainter {
  const _LinkedProgressRingPainter({
    required this.progress,
    required this.strokeWidth,
    required this.activeColor,
    required this.trackColor,
  });

  final double progress;
  final double strokeWidth;
  final Color activeColor;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.shortestSide - strokeWidth) / 2;

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = trackColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth,
    );

    if (progress <= 0) return;

    final sweep = progress.clamp(0.0, 1.0) * 2 * math.pi;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..color = activeColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round,
    );

    if (progress < 0.999) {
      final tipAngle = -math.pi / 2 + sweep;
      final tip = Offset(
        center.dx + math.cos(tipAngle) * radius,
        center.dy + math.sin(tipAngle) * radius,
      );
      canvas.drawCircle(
        tip,
        strokeWidth * 0.85,
        Paint()..color = activeColor.withValues(alpha: 0.25),
      );
      canvas.drawCircle(tip, strokeWidth * 0.42, Paint()..color = activeColor);
    }
  }

  @override
  bool shouldRepaint(covariant _LinkedProgressRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.activeColor != activeColor ||
      oldDelegate.trackColor != trackColor;
}

/// Smooth vertical odometer-style rolling text for numeric counters.
/// Renders only a single [Text] node while settled for deterministic widget tests.
class RollingDigitText extends StatefulWidget {
  const RollingDigitText(
    this.value, {
    super.key,
    this.style,
    this.duration = const Duration(milliseconds: 280),
    this.textAlign,
  });

  final String value;
  final TextStyle? style;
  final Duration duration;
  final TextAlign? textAlign;

  @override
  State<RollingDigitText> createState() => _RollingDigitTextState();
}

class _RollingDigitTextState extends State<RollingDigitText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );
  String _previousValue = '';
  bool _rollingUp = true;

  @override
  void initState() {
    super.initState();
    _previousValue = widget.value;
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() {
          _previousValue = widget.value;
        });
      }
    });
  }

  @override
  void didUpdateWidget(covariant RollingDigitText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
    }
    if (oldWidget.value != widget.value) {
      final oldNum = _extractLeadingNumber(oldWidget.value);
      final newNum = _extractLeadingNumber(widget.value);
      _rollingUp = (newNum != null && oldNum != null) ? newNum >= oldNum : true;
      _previousValue = oldWidget.value;
      if (MediaQuery.disableAnimationsOf(context)) {
        _previousValue = widget.value;
        _controller.value = 1.0;
      } else {
        _controller.forward(from: 0.0);
      }
    }
  }

  double? _extractLeadingNumber(String text) {
    final match = RegExp(r'-?\d+(?:\.\d+)?').firstMatch(text);
    return match == null ? null : double.tryParse(match.group(0)!);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settledText = Text(
      widget.value,
      style: widget.style,
      textAlign: widget.textAlign,
      maxLines: 1,
      overflow: TextOverflow.visible,
    );
    if (MediaQuery.disableAnimationsOf(context) ||
        !_controller.isAnimating ||
        _previousValue == widget.value) {
      return settledText;
    }

    final fontSize =
        widget.style?.fontSize ??
        DefaultTextStyle.of(context).style.fontSize ??
        14;
    final shift = fontSize * 1.15;
    final dir = _rollingUp ? 1.0 : -1.0;

    return ClipRect(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = Curves.easeOutCubic.transform(_controller.value);
          return Stack(
            alignment: Alignment.center,
            children: [
              Opacity(
                opacity: (1.0 - t).clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, -dir * shift * t),
                  child: Text(
                    _previousValue,
                    style: widget.style,
                    textAlign: widget.textAlign,
                    maxLines: 1,
                  ),
                ),
              ),
              Opacity(
                opacity: t.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(0, dir * shift * (1.0 - t)),
                  child: settledText,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 3. 叠卡展开 (StackedCardDeck)
// ---------------------------------------------------------------------------

/// Layered card stack that expands sequentially on tap and folds neatly back.
/// Uses a single non-scrollable animated Stack so it composes cleanly inside ListViews.
class StackedCardDeck extends StatefulWidget {
  const StackedCardDeck({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.collapsedCardHeight = 76,
    this.expandedItemSpacing = 10,
    this.stackPeekOffset = 10,
    this.maxVisibleBehind = 2,
    this.collapsedHint = '点击展开全部',
    this.expandedHint = '收起叠卡',
    this.onExpandedChanged,
    this.initialExpanded = false,
  });

  final int itemCount;
  final Widget Function(BuildContext context, int index, bool expanded)
  itemBuilder;
  final double collapsedCardHeight;
  final double expandedItemSpacing;
  final double stackPeekOffset;
  final int maxVisibleBehind;
  final String collapsedHint;
  final String expandedHint;
  final ValueChanged<bool>? onExpandedChanged;
  final bool initialExpanded;

  @override
  State<StackedCardDeck> createState() => _StackedCardDeckState();
}

class _StackedCardDeckState extends State<StackedCardDeck>
    with SingleTickerProviderStateMixin {
  late bool _expanded = widget.initialExpanded;
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    // Initialize eagerly so empty or single-item decks never create a ticker in dispose().
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 460),
      value: widget.initialExpanded ? 1.0 : 0.0,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggle() {
    if (widget.itemCount <= 1) return;
    HapticFeedback.selectionClick();
    final next = !_expanded;
    setState(() => _expanded = next);
    widget.onExpandedChanged?.call(next);
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = next ? 1.0 : 0.0;
    } else if (next) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.itemCount <= 0) return const SizedBox.shrink();
    if (widget.itemCount == 1) {
      return widget.itemBuilder(context, 0, true);
    }

    final c = context.colors;
    final visibleBehind = math.min(
      widget.itemCount - 1,
      widget.maxVisibleBehind,
    );
    final collapsedTotalHeight =
        widget.collapsedCardHeight + visibleBehind * widget.stackPeekOffset;
    final expandedTotalHeight =
        widget.itemCount * widget.collapsedCardHeight +
        (widget.itemCount - 1) * widget.expandedItemSpacing;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final globalT = Curves.easeOutCubic.transform(_controller.value);
            final currentHeight =
                collapsedTotalHeight +
                (expandedTotalHeight - collapsedTotalHeight) * globalT;

            return SizedBox(
              height: currentHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // Render bottom-to-top so card 0 sits cleanly in front when collapsed.
                  for (var i = widget.itemCount - 1; i >= 0; i--)
                    _buildDeckCard(
                      context: context,
                      index: i,
                      controllerValue: _controller.value,
                    ),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.center,
          child: Semantics(
            button: true,
            label: _expanded ? widget.expandedHint : widget.collapsedHint,
            child: InkWell(
              onTap: _toggle,
              borderRadius: BorderRadius.circular(999),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 5,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _expanded
                          ? widget.expandedHint
                          : '共 ${widget.itemCount} 项 · ${widget.collapsedHint}',
                      style: TextStyle(
                        color: c.muted,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 4),
                    AnimatedRotation(
                      turns: _expanded ? 0.5 : 0.0,
                      duration: const Duration(milliseconds: 280),
                      curve: Curves.easeOutCubic,
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: c.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDeckCard({
    required BuildContext context,
    required int index,
    required double controllerValue,
  }) {
    final start = (index * 0.08).clamp(0.0, 0.4);
    final end = (0.65 + index * 0.1).clamp(0.65, 1.0);
    final cardT = _interval(controllerValue, start, end, Curves.easeOutCubic);

    final depth = math.min(index, widget.maxVisibleBehind);
    final collapsedTop = depth * widget.stackPeekOffset;
    final expandedTop =
        index * (widget.collapsedCardHeight + widget.expandedItemSpacing);
    final top = collapsedTop + (expandedTop - collapsedTop) * cardT;

    final collapsedScale = 1.0 - depth * 0.04;
    final scale = collapsedScale + (1.0 - collapsedScale) * cardT;

    final beyondVisible = index > widget.maxVisibleBehind;
    final collapsedOpacity = beyondVisible ? 0.0 : (1.0 - depth * 0.14);
    final opacity = (collapsedOpacity + (1.0 - collapsedOpacity) * cardT).clamp(
      0.0,
      1.0,
    );

    final cardInteractive = _expanded || index == 0;
    final child = SizedBox(
      height: widget.collapsedCardHeight,
      child: widget.itemBuilder(context, index, _expanded),
    );

    return Positioned(
      left: 0,
      right: 0,
      top: top,
      child: ExcludeSemantics(
        excluding: !_expanded && index > 0,
        child: IgnorePointer(
          ignoring: !cardInteractive,
          child: Opacity(
            opacity: opacity,
            child: Transform.scale(
              scale: scale,
              alignment: Alignment.topCenter,
              child: !_expanded && index == 0
                  ? GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: _toggle,
                      child: child,
                    )
                  : child,
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 4. 吸附卡加画线 (SnapTimelineCards)
// ---------------------------------------------------------------------------

/// Vertical snapping card deck paired with a left timeline gutter that draws
/// itself segment-by-segment each time a card settles in the center.
class SnapTimelineCards extends StatefulWidget {
  const SnapTimelineCards({
    super.key,
    required this.itemCount,
    required this.cardBuilder,
    required this.nodePrimaryLabel,
    this.nodeSecondaryLabel,
    this.onSettledIndexChanged,
    this.cardHeight = 162,
    this.initialIndex = 0,
  });

  final int itemCount;
  final Widget Function(BuildContext context, int index, bool isCentered)
  cardBuilder;
  final String Function(int index) nodePrimaryLabel;
  final String Function(int index)? nodeSecondaryLabel;
  final ValueChanged<int>? onSettledIndexChanged;
  final double cardHeight;
  final int initialIndex;

  @override
  State<SnapTimelineCards> createState() => _SnapTimelineCardsState();
}

class _SnapTimelineCardsState extends State<SnapTimelineCards>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drawController;
  PageController? _pageController;
  double _currentViewportFraction = 0.56;
  late int _settledIndex = widget.itemCount == 0
      ? 0
      : widget.initialIndex.clamp(0, widget.itemCount - 1);
  double _pageOffset = 0.0;
  bool _initialDrawDone = false;

  @override
  void initState() {
    super.initState();
    // Initialize eagerly so empty timelines never create a ticker in dispose().
    _drawController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
    _pageOffset = _settledIndex.toDouble();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialDrawDone && widget.itemCount > 0) {
      _initialDrawDone = true;
      if (MediaQuery.disableAnimationsOf(context)) {
        _drawController.value = 1.0;
      } else {
        _drawController.forward(from: 0.0);
      }
    }
  }

  @override
  void didUpdateWidget(covariant SnapTimelineCards oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.itemCount > 0 && _settledIndex >= widget.itemCount) {
      _settledIndex = widget.itemCount - 1;
      _pageOffset = _settledIndex.toDouble();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController?.hasClients == true) {
          _pageController!.jumpToPage(_settledIndex);
        }
      });
    } else if (oldWidget.itemCount == 0 && widget.itemCount > 0) {
      _settledIndex = 0;
      _pageOffset = 0.0;
      if (MediaQuery.disableAnimationsOf(context)) {
        _drawController.value = 1.0;
      } else {
        _drawController.forward(from: 0.0);
      }
    }
  }

  PageController _ensureController(double viewportFraction) {
    if (_pageController == null ||
        (_currentViewportFraction - viewportFraction).abs() > 0.015) {
      final initialPage = widget.itemCount == 0
          ? 0
          : _settledIndex.clamp(0, widget.itemCount - 1);
      final old = _pageController;
      _currentViewportFraction = viewportFraction;
      _pageController = PageController(
        initialPage: initialPage,
        viewportFraction: viewportFraction,
      );
      if (old != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
      }
    }
    return _pageController!;
  }

  @override
  void dispose() {
    _pageController?.dispose();
    _drawController.dispose();
    super.dispose();
  }

  void _triggerLineDraw() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _drawController.value = 1.0;
    } else {
      _drawController.forward(from: 0.0);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.itemCount <= 0) return const SizedBox.shrink();
    final c = context.colors;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : widget.cardHeight * 2.2;
        final fraction = ((widget.cardHeight + 16) / maxHeight)
            .clamp(0.36, 0.72)
            .toDouble();
        final controller = _ensureController(fraction);
        final primaryText = widget.nodePrimaryLabel(_settledIndex);
        final secondaryText = widget.nodeSecondaryLabel?.call(_settledIndex);

        return Row(
          children: [
            SizedBox(
              width: 58,
              height: maxHeight,
              child: AnimatedBuilder(
                animation: _drawController,
                builder: (context, _) => CustomPaint(
                  painter: _SnapTimelinePainter(
                    progress: _drawController.value,
                    hasPrev: _settledIndex > 0,
                    hasNext: _settledIndex < widget.itemCount - 1,
                    primaryLabel: primaryText,
                    secondaryLabel: secondaryText,
                    palette: c,
                    fontFamily: DefaultTextStyle.of(context).style.fontFamily,
                  ),
                ),
              ),
            ),
            Expanded(
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) {
                  if (notification is ScrollUpdateNotification &&
                      controller.hasClients) {
                    final page = controller.page;
                    if (page != null && mounted) {
                      setState(() => _pageOffset = page);
                    }
                  } else if (notification is ScrollEndNotification &&
                      controller.hasClients) {
                    final settled = (controller.page ?? _settledIndex)
                        .round()
                        .clamp(0, widget.itemCount - 1);
                    final changed = settled != _settledIndex;
                    setState(() {
                      _settledIndex = settled;
                      _pageOffset = settled.toDouble();
                    });
                    if (changed) {
                      HapticFeedback.selectionClick();
                      widget.onSettledIndexChanged?.call(settled);
                    }
                    _triggerLineDraw();
                  }
                  return false;
                },
                child: PageView.builder(
                  scrollDirection: Axis.vertical,
                  controller: controller,
                  padEnds: true,
                  physics: const BouncingScrollPhysics(
                    parent: PageScrollPhysics(),
                  ),
                  itemCount: widget.itemCount,
                  itemBuilder: (context, index) {
                    final distance = (_pageOffset - index).abs().clamp(
                      0.0,
                      1.0,
                    );
                    final scale = 1.0 - distance * 0.07;
                    final opacity = (1.0 - distance * 0.38).clamp(0.62, 1.0);
                    final isCentered = distance < 0.35;

                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(2, 6, 0, 6),
                        child: Opacity(
                          opacity: opacity,
                          child: Transform.scale(
                            scale: scale,
                            alignment: Alignment.centerLeft,
                            child: SizedBox(
                              height: widget.cardHeight,
                              width: double.infinity,
                              child: widget.cardBuilder(
                                context,
                                index,
                                isCentered,
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SnapTimelinePainter extends CustomPainter {
  const _SnapTimelinePainter({
    required this.progress,
    required this.hasPrev,
    required this.hasNext,
    required this.primaryLabel,
    required this.secondaryLabel,
    required this.palette,
    this.fontFamily,
  });

  final double progress;
  final bool hasPrev;
  final bool hasNext;
  final String primaryLabel;
  final String? secondaryLabel;
  final AppPalette palette;
  final String? fontFamily;

  @override
  void paint(Canvas canvas, Size size) {
    final axisX = size.width * 0.48;
    final centerY = size.height / 2;
    const nodeRadius = 21.0;

    // 1. Subtle background rail spanning the gutter.
    final railPaint = Paint()
      ..color = palette.lineStrong.withValues(alpha: 0.45)
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(axisX, 16),
      Offset(axisX, size.height - 16),
      railPaint,
    );

    if (hasPrev) {
      canvas.drawCircle(
        Offset(axisX, 24),
        3.5,
        Paint()..color = palette.lineStrong,
      );
    }
    if (hasNext) {
      final dotLit = _interval(progress, 0.72, 1.0, Curves.easeOut);
      canvas.drawCircle(
        Offset(axisX, size.height - 24),
        3.5 + dotLit * 0.8,
        Paint()
          ..color = Color.lerp(palette.lineStrong, palette.accent, dotLit)!,
      );
    }

    // 2. Segment 1 (0.00 -> 0.42): vertical accent stroke grows into center node.
    final seg1 = _interval(progress, 0.00, 0.42, Curves.easeOutCubic);
    final accentStroke = Paint()
      ..color = palette.accent
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    final topStart = hasPrev ? 24.0 : math.max(16.0, centerY - 82);
    final lineEndY = topStart + (centerY - nodeRadius - topStart) * seg1;
    if (seg1 > 0.0 && lineEndY > topStart) {
      canvas.drawLine(
        Offset(axisX, topStart),
        Offset(axisX, lineEndY),
        accentStroke,
      );
      // Small rhythm tick notches along the drawn segment.
      final span = centerY - nodeRadius - topStart;
      for (final frac in const [0.33, 0.66]) {
        if (seg1 >= frac) {
          final ty = topStart + span * frac;
          canvas.drawLine(
            Offset(axisX - 3.5, ty),
            Offset(axisX + 3.5, ty),
            Paint()
              ..color = palette.accent.withValues(alpha: 0.55)
              ..strokeWidth = 1.4
              ..strokeCap = StrokeCap.round,
          );
        }
      }
    }

    // 3. Segment 2 (0.34 -> 0.72): center milestone ring sweeps 0 -> 2π.
    final seg2 = _interval(progress, 0.34, 0.72, Curves.easeOutCubic);
    final center = Offset(axisX, centerY);

    // Filled disc behind node label.
    canvas.drawCircle(center, nodeRadius, Paint()..color = palette.panel);
    canvas.drawCircle(
      center,
      nodeRadius,
      Paint()
        ..color = palette.line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );

    if (seg2 > 0.0) {
      // Brief outer ripple pulse as node completes.
      if (seg2 < 1.0) {
        final haloAlpha = (1.0 - seg2) * 0.28;
        canvas.drawCircle(
          center,
          nodeRadius + 2 + seg2 * 8,
          Paint()
            ..color = palette.accent.withValues(alpha: haloAlpha)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8,
        );
      }
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: nodeRadius),
        -math.pi / 2,
        seg2 * 2 * math.pi,
        false,
        Paint()
          ..color = palette.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..strokeCap = StrokeCap.round,
      );
    }

    // Primary + optional secondary node text.
    final primaryTp = TextPainter(
      text: TextSpan(
        text: primaryLabel,
        style: TextStyle(
          fontFamily: fontFamily,
          color: palette.text,
          fontSize: secondaryLabel != null ? 13 : 12,
          fontWeight: FontWeight.w800,
          height: 1.05,
          fontFeatures: AppTextStyles.tabular,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    if (secondaryLabel != null && secondaryLabel!.isNotEmpty) {
      final secondaryTp = TextPainter(
        text: TextSpan(
          text: secondaryLabel,
          style: TextStyle(
            fontFamily: fontFamily,
            color: palette.muted,
            fontSize: 9,
            fontWeight: FontWeight.w600,
            height: 1.0,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      primaryTp.paint(
        canvas,
        Offset(
          center.dx - primaryTp.width / 2,
          center.dy - (primaryTp.height + secondaryTp.height) / 2,
        ),
      );
      secondaryTp.paint(
        canvas,
        Offset(
          center.dx - secondaryTp.width / 2,
          center.dy + (primaryTp.height - secondaryTp.height) / 2 + 1,
        ),
      );
    } else {
      primaryTp.paint(
        canvas,
        Offset(
          center.dx - primaryTp.width / 2,
          center.dy - primaryTp.height / 2,
        ),
      );
    }

    // 4. Segment 3 (0.64 -> 1.00): horizontal leader line connects to card edge.
    final seg3 = _interval(progress, 0.64, 1.00, Curves.easeOutCubic);
    if (seg3 > 0.0) {
      final startX = axisX + nodeRadius;
      final endX = size.width;
      final currentX = startX + (endX - startX) * seg3;
      canvas.drawLine(
        Offset(startX, centerY),
        Offset(currentX, centerY),
        accentStroke,
      );
      canvas.drawCircle(
        Offset(currentX, centerY),
        2.8,
        Paint()..color = palette.accent,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SnapTimelinePainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.hasPrev != hasPrev ||
      oldDelegate.hasNext != hasNext ||
      oldDelegate.primaryLabel != primaryLabel ||
      oldDelegate.secondaryLabel != secondaryLabel ||
      oldDelegate.palette != palette ||
      oldDelegate.fontFamily != fontFamily;
}

// ---------------------------------------------------------------------------
// 5. 惯性滚轮 (InertiaWheelPicker)
// ---------------------------------------------------------------------------

/// Horizontal cylindrical inertia wheel picker with magnetic tick snapping
/// and rubber-band overscroll bounce at boundaries.
/// Uses GestureDetector + CustomPaint + AnimationController.unbounded (no Scrollable).
class InertiaWheelPicker extends StatefulWidget {
  const InertiaWheelPicker({
    super.key,
    required this.values,
    required this.selectedValue,
    required this.onChanged,
    this.unitLabel = '',
    this.height = 74,
    this.itemExtent = 58,
    this.accentColor,
  });

  final List<int> values;
  final int selectedValue;
  final ValueChanged<int> onChanged;
  final String unitLabel;
  final double height;
  final double itemExtent;
  final Color? accentColor;

  @override
  State<InertiaWheelPicker> createState() => _InertiaWheelPickerState();
}

class _InertiaWheelPickerState extends State<InertiaWheelPicker>
    with SingleTickerProviderStateMixin {
  static const double _maxOvershoot = 0.65;
  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
  );
  double _position = 0.0;
  int _lastReportedIndex = 0;
  bool _overscrollBouncing = false;

  int get _maxIndex => math.max(0, widget.values.length - 1);

  int _indexForValue(int value) {
    final exact = widget.values.indexOf(value);
    if (exact >= 0) return exact;
    var bestIdx = 0;
    var bestDiff = (widget.values.first - value).abs();
    for (var i = 1; i < widget.values.length; i++) {
      final diff = (widget.values[i] - value).abs();
      if (diff < bestDiff) {
        bestDiff = diff;
        bestIdx = i;
      }
    }
    return bestIdx;
  }

  @override
  void initState() {
    super.initState();
    if (widget.values.isNotEmpty) {
      _lastReportedIndex = _indexForValue(widget.selectedValue);
      _position = _lastReportedIndex.toDouble();
    }
    _controller.addListener(_onTick);
  }

  @override
  void didUpdateWidget(covariant InertiaWheelPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.values.isEmpty) return;
    final nextIdx = _indexForValue(widget.selectedValue);
    if (!_controller.isAnimating && nextIdx != _lastReportedIndex) {
      _lastReportedIndex = nextIdx;
      _position = nextIdx.toDouble();
    }
  }

  void _onTick() {
    if (!mounted) return;
    final nextPos = _controller.value;
    // If inertia coasted past boundary limit, bounce back immediately with spring.
    if (!_overscrollBouncing &&
        (nextPos < -_maxOvershoot || nextPos > _maxIndex + _maxOvershoot)) {
      _overscrollBouncing = true;
      final bound = nextPos < 0 ? 0.0 : _maxIndex.toDouble();
      final spring = SpringSimulation(
        const SpringDescription(mass: 1.0, stiffness: 260, damping: 20),
        nextPos.clamp(-_maxOvershoot, _maxIndex + _maxOvershoot),
        bound,
        0.0,
      );
      _controller.animateWith(spring);
      return;
    }

    setState(() => _position = nextPos);
    _emitIfChanged(nextPos);
  }

  void _emitIfChanged(double pos) {
    if (widget.values.isEmpty) return;
    final idx = pos.round().clamp(0, _maxIndex);
    if (idx != _lastReportedIndex) {
      _lastReportedIndex = idx;
      HapticFeedback.selectionClick();
      widget.onChanged(widget.values[idx]);
    }
  }

  void _animateToIndex(int targetIndex, {double velocity = 0.0}) {
    final target = targetIndex.clamp(0, _maxIndex).toDouble();
    _overscrollBouncing = false;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      setState(() => _position = target);
      _emitIfChanged(target);
      return;
    }
    final spring = SpringSimulation(
      const SpringDescription(mass: 1.0, stiffness: 220, damping: 24),
      _position,
      target,
      velocity,
    );
    _controller.animateWith(spring);
  }

  void _handleDragStart(DragStartDetails details) {
    _controller.stop();
    _overscrollBouncing = false;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (widget.values.isEmpty) return;
    final rawDelta = -details.delta.dx / widget.itemExtent;
    double next;
    if (_position < 0 && rawDelta < 0) {
      final factor = 1.0 / (1.0 + _position.abs() * 1.4);
      next = _position + rawDelta * factor;
    } else if (_position > _maxIndex && rawDelta > 0) {
      final overscroll = _position - _maxIndex;
      final factor = 1.0 / (1.0 + overscroll * 1.4);
      next = _position + rawDelta * factor;
    } else {
      next = _position + rawDelta;
    }
    next = next.clamp(-_maxOvershoot * 1.4, _maxIndex + _maxOvershoot * 1.4);
    setState(() => _position = next);
    _emitIfChanged(next);
  }

  void _handleDragEnd(DragEndDetails details) {
    if (widget.values.isEmpty) return;
    final velocityPx = details.primaryVelocity ?? 0.0;
    final velocityIdx = -velocityPx / widget.itemExtent;

    if (MediaQuery.disableAnimationsOf(context)) {
      final snapped = _position.round().clamp(0, _maxIndex);
      setState(() => _position = snapped.toDouble());
      _emitIfChanged(_position);
      return;
    }

    // Out of bounds -> elastic rubber-band spring back.
    if (_position < 0.0 || _position > _maxIndex) {
      _overscrollBouncing = true;
      final bound = _position < 0.0 ? 0.0 : _maxIndex.toDouble();
      final spring = SpringSimulation(
        const SpringDescription(mass: 1.0, stiffness: 260, damping: 20),
        _position,
        bound,
        velocityIdx * 0.25,
      );
      _controller.animateWith(spring);
      return;
    }

    // Project inertia target and either snap magnetically or bounce at bounds.
    final projected = _position + velocityIdx * 0.24;
    if (projected < -0.05 || projected > _maxIndex + 0.05) {
      final bound = projected < 0 ? 0.0 : _maxIndex.toDouble();
      final overshootTarget = projected < 0
          ? math.max(-_maxOvershoot, projected * 0.28)
          : math.min(
              _maxIndex + _maxOvershoot,
              _maxIndex + (projected - _maxIndex) * 0.28,
            );
      final clampedVelocity = velocityIdx.clamp(-10.0, 10.0);
      // Let spring travel slightly past edge if flicked hard, then settle back.
      _overscrollBouncing = true;
      final spring = SpringSimulation(
        const SpringDescription(mass: 1.0, stiffness: 260, damping: 20),
        _position,
        bound,
        clampedVelocity + (overshootTarget - bound) * 2.0,
      );
      _controller.animateWith(spring);
    } else {
      _animateToIndex(
        projected.round().clamp(0, _maxIndex),
        velocity: velocityIdx.clamp(-8.0, 8.0),
      );
    }
  }

  void _handleTapUp(TapUpDetails details, double width) {
    if (widget.values.isEmpty) return;
    final offsetFromCenter = details.localPosition.dx - width / 2;
    if (offsetFromCenter.abs() < widget.itemExtent * 0.35) return;
    final deltaItems = (offsetFromCenter / widget.itemExtent).round();
    final step = deltaItems == 0 ? (offsetFromCenter > 0 ? 1 : -1) : deltaItems;
    _animateToIndex((_position.round() + step).clamp(0, _maxIndex));
  }

  @override
  void dispose() {
    _controller.removeListener(_onTick);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.values.isEmpty) return const SizedBox.shrink();
    final c = context.colors;
    final accent = widget.accentColor ?? c.accent;

    return Semantics(
      label: '${widget.selectedValue} ${widget.unitLabel}'.trim(),
      slider: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : 320.0;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: _handleDragStart,
            onHorizontalDragUpdate: _handleDragUpdate,
            onHorizontalDragEnd: _handleDragEnd,
            onTapUp: (details) => _handleTapUp(details, width),
            child: Container(
              height: widget.height,
              width: width,
              decoration: BoxDecoration(
                color: c.panelSoft,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.line),
              ),
              clipBehavior: Clip.antiAlias,
              child: CustomPaint(
                painter: _InertiaWheelPainter(
                  values: widget.values,
                  position: _position,
                  itemExtent: widget.itemExtent,
                  unitLabel: widget.unitLabel,
                  palette: c,
                  accentColor: accent,
                  fontFamily: DefaultTextStyle.of(context).style.fontFamily,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _InertiaWheelPainter extends CustomPainter {
  const _InertiaWheelPainter({
    required this.values,
    required this.position,
    required this.itemExtent,
    required this.unitLabel,
    required this.palette,
    required this.accentColor,
    this.fontFamily,
  });

  final List<int> values;
  final double position;
  final double itemExtent;
  final String unitLabel;
  final AppPalette palette;
  final Color accentColor;
  final String? fontFamily;

  @override
  void paint(Canvas canvas, Size size) {
    final centerX = size.width / 2;
    final maxIdx = math.max(0, values.length - 1);

    // Subtle rubber-band stretch tint when overscrolling past min/max.
    final overscrollAmount = position < 0
        ? (-position).clamp(0.0, 1.0)
        : position > maxIdx
        ? (position - maxIdx).clamp(0.0, 1.0)
        : 0.0;
    if (overscrollAmount > 0.01) {
      final isLeft = position < 0;
      final gradientRect = isLeft
          ? Rect.fromLTWH(0, 0, size.width * 0.28, size.height)
          : Rect.fromLTWH(size.width * 0.72, 0, size.width * 0.28, size.height);
      final grad = LinearGradient(
        begin: isLeft ? Alignment.centerLeft : Alignment.centerRight,
        end: isLeft ? Alignment.centerRight : Alignment.centerLeft,
        colors: [
          accentColor.withValues(alpha: 0.16 * overscrollAmount),
          accentColor.withValues(alpha: 0.0),
        ],
      );
      canvas.drawRect(
        gradientRect,
        Paint()..shader = grad.createShader(gradientRect),
      );
    }

    // Center highlight pill slot.
    final slotRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(centerX, size.height / 2 - 4),
        width: itemExtent - 6,
        height: size.height - 22,
      ),
      const Radius.circular(8),
    );
    canvas.drawRRect(slotRect, Paint()..color = palette.panel);
    canvas.drawRRect(
      slotRect,
      Paint()
        ..color = accentColor.withValues(alpha: 0.35)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    final baselineY = size.height - 8;
    // Render visible range of values and sub-ticks with cylindrical foreshortening.
    final visibleHalf = (centerX / itemExtent).ceil() + 2;
    final startIdx = math.max(0, position.floor() - visibleHalf);
    final endIdx = math.min(maxIdx, position.ceil() + visibleHalf);

    for (var i = startIdx; i <= endIdx; i++) {
      final diff = i - position;
      final normalized = (diff / (centerX / itemExtent)).clamp(-1.3, 1.3);
      // Mild cosine foreshortening for curved drum feel.
      final curvedX =
          centerX + diff * itemExtent * (1.0 - 0.12 * normalized * normalized);
      final distRatio = ((curvedX - centerX).abs() / centerX).clamp(0.0, 1.0);
      final alpha = (1.0 - distRatio * distRatio * 0.88).clamp(0.0, 1.0);
      final isCenter = diff.abs() < 0.45;

      // Major tick mark.
      canvas.drawLine(
        Offset(curvedX, baselineY),
        Offset(curvedX, baselineY - (isCenter ? 10 : 7)),
        Paint()
          ..color = (isCenter ? accentColor : palette.lineStrong).withValues(
            alpha: alpha,
          )
          ..strokeWidth = isCenter ? 2.0 : 1.2
          ..strokeCap = StrokeCap.round,
      );

      // 3 fine sub-ticks between major values.
      if (i < maxIdx) {
        for (var s = 1; s <= 3; s++) {
          final subDiff = (i + s * 0.25) - position;
          final subNorm = (subDiff / (centerX / itemExtent)).clamp(-1.3, 1.3);
          final subX =
              centerX + subDiff * itemExtent * (1.0 - 0.12 * subNorm * subNorm);
          final subDist = ((subX - centerX).abs() / centerX).clamp(0.0, 1.0);
          final subAlpha = (1.0 - subDist * subDist * 0.9).clamp(0.0, 1.0);
          if (subAlpha > 0.08) {
            canvas.drawLine(
              Offset(subX, baselineY),
              Offset(subX, baselineY - 4),
              Paint()
                ..color = palette.lineStrong.withValues(alpha: subAlpha * 0.7)
                ..strokeWidth = 1.0
                ..strokeCap = StrokeCap.round,
            );
          }
        }
      }

      // Numeric label with smooth scale falloff.
      final proximity = (1.0 - diff.abs() * 0.75).clamp(0.0, 1.0);
      final fontSize = 14.0 + proximity * 8.0;
      final labelColor = Color.lerp(
        palette.muted,
        palette.text,
        proximity,
      )!.withValues(alpha: alpha);

      final tp = TextPainter(
        text: TextSpan(
          text: '${values[i]}',
          style: TextStyle(
            fontFamily: fontFamily,
            color: labelColor,
            fontSize: fontSize,
            fontWeight: isCenter ? FontWeight.w800 : FontWeight.w600,
            letterSpacing: -0.4,
            fontFeatures: AppTextStyles.tabular,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(
        canvas,
        Offset(curvedX - tp.width / 2, size.height * 0.44 - tp.height / 2 - 4),
      );
    }

    // Center top & bottom indicator needle ticks.
    final needlePaint = Paint()
      ..color = accentColor
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(centerX, 3), Offset(centerX, 11), needlePaint);
    canvas.drawCircle(
      Offset(centerX, baselineY + 1),
      2.6,
      Paint()..color = accentColor,
    );
  }

  @override
  bool shouldRepaint(covariant _InertiaWheelPainter oldDelegate) =>
      oldDelegate.position != position ||
      oldDelegate.values != values ||
      oldDelegate.palette != palette ||
      oldDelegate.accentColor != accentColor ||
      oldDelegate.fontFamily != fontFamily;
}

// ---------------------------------------------------------------------------
// 6. 圆形扩散转场 (CircularRevealTabScaffold & CircularRevealClipper)
// ---------------------------------------------------------------------------

class CircularRevealTabItem {
  const CircularRevealTabItem({
    required this.label,
    required this.icon,
    required this.activeIcon,
    required this.builder,
  });

  final String label;
  final IconData icon;
  final IconData activeIcon;
  final WidgetBuilder builder;
}

class CircularRevealTabController {
  void Function(int index, {Offset? globalOrigin})? _onSwitch;

  void switchTo(int index, {Offset? globalOrigin}) {
    _onSwitch?.call(index, globalOrigin: globalOrigin);
  }

  void _attach(void Function(int index, {Offset? globalOrigin}) handler) {
    _onSwitch = handler;
  }

  void _detach(void Function(int index, {Offset? globalOrigin}) handler) {
    if (_onSwitch == handler) {
      _onSwitch = null;
    }
  }
}

/// Clips its child to an expanding circle originating from [origin].
class CircularRevealClipper extends CustomClipper<Path> {
  const CircularRevealClipper({required this.origin, required this.fraction});

  final Offset origin;
  final double fraction;

  static double maxRadiusFor(Size size, Offset origin) {
    final dx = math.max(origin.dx, size.width - origin.dx);
    final dy = math.max(origin.dy, size.height - origin.dy);
    return math.sqrt(dx * dx + dy * dy);
  }

  @override
  Path getClip(Size size) {
    final radius = maxRadiusFor(size, origin) * fraction.clamp(0.0, 1.0);
    return Path()..addOval(Rect.fromCircle(center: origin, radius: radius));
  }

  @override
  bool shouldReclip(covariant CircularRevealClipper oldClipper) =>
      oldClipper.origin != origin || oldClipper.fraction != fraction;
}

/// Bottom-tab shell with crisp 150ms cross-fade transitions, preserved tab state,
/// clean accessibility semantics, and an optional persistent overlay above the bar
/// (used for the live minimized workout mini-bar).
class CircularRevealTabScaffold extends StatefulWidget {
  const CircularRevealTabScaffold({
    super.key,
    required this.tabs,
    this.initialIndex = 0,
    this.onTabChanged,
    this.controller,
    this.bottomBarOverlay,
  });

  final List<CircularRevealTabItem> tabs;
  final int initialIndex;
  final ValueChanged<int>? onTabChanged;
  final CircularRevealTabController? controller;
  final Widget? bottomBarOverlay;

  @override
  State<CircularRevealTabScaffold> createState() =>
      _CircularRevealTabScaffoldState();
}

class _CircularRevealTabScaffoldState extends State<CircularRevealTabScaffold>
    with SingleTickerProviderStateMixin {
  late int _currentIndex = widget.initialIndex.clamp(
    0,
    math.max(0, widget.tabs.length - 1),
  );
  int? _previousIndex;
  final Map<int, Widget> _builtTabs = {};

  late final AnimationController _fadeController;
  late final CurvedAnimation _fadeAnimation;

  @override
  void initState() {
    super.initState();
    _fadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 150),
      value: 1.0,
    )..addStatusListener(_handleFadeStatus);
    _fadeAnimation = CurvedAnimation(
      parent: _fadeController,
      curve: Curves.easeOutCubic,
    );
    widget.controller?._attach(_switchTo);
  }

  void _handleFadeStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed &&
        mounted &&
        _previousIndex != null) {
      setState(() {
        _previousIndex = null;
      });
    }
  }

  @override
  void didUpdateWidget(covariant CircularRevealTabScaffold oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(_switchTo);
      widget.controller?._attach(_switchTo);
    }
    if (widget.tabs.length != oldWidget.tabs.length) {
      _builtTabs.removeWhere((index, _) => index >= widget.tabs.length);
      if (widget.tabs.isEmpty) {
        _currentIndex = 0;
        _previousIndex = null;
        _fadeController.value = 1.0;
      } else {
        if (_currentIndex >= widget.tabs.length) {
          _currentIndex = widget.tabs.length - 1;
        }
        if (_previousIndex != null &&
            (_previousIndex! >= widget.tabs.length ||
                _previousIndex == _currentIndex)) {
          _previousIndex = null;
          _fadeController.value = 1.0;
        }
      }
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(_switchTo);
    _fadeController.removeStatusListener(_handleFadeStatus);
    _fadeAnimation.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  Widget _tabWidget(BuildContext context, int index) =>
      _builtTabs.putIfAbsent(index, () => widget.tabs[index].builder(context));

  void _switchTo(int nextIndex, {Offset? globalOrigin}) {
    if (nextIndex < 0 || nextIndex >= widget.tabs.length) return;
    if (nextIndex == _currentIndex) return;
    HapticFeedback.selectionClick();
    final disableAnimations = MediaQuery.disableAnimationsOf(context);

    setState(() {
      _previousIndex = disableAnimations ? null : _currentIndex;
      _currentIndex = nextIndex;
    });

    if (disableAnimations) {
      _fadeController.value = 1.0;
    } else {
      _fadeController.forward(from: 0.0);
    }
    widget.onTabChanged?.call(nextIndex);
  }

  /// Keeps every visited tab mounted under an invariant keyed wrapper chain so
  /// switching tabs preserves Element/State, scroll offset, and avoids re-running
  /// initState while isolating inactive tabs from paint, tickers, semantics,
  /// focus, and pointers.
  Widget _buildTabLayer(
    BuildContext context, {
    required int index,
    required bool isActive,
    required bool isPrevious,
    required bool isTransitioning,
  }) {
    final isHidden = !isActive && !isPrevious;
    final opacity = isActive && isTransitioning
        ? _fadeAnimation
        : kAlwaysCompleteAnimation;

    return KeyedSubtree(
      key: ValueKey<int>(index),
      child: Offstage(
        offstage: isHidden,
        child: TickerMode(
          enabled: isActive,
          child: ExcludeSemantics(
            excluding: !isActive,
            child: ExcludeFocus(
              excluding: !isActive,
              child: IgnorePointer(
                ignoring: !isActive,
                child: FadeTransition(
                  opacity: opacity,
                  child: _tabWidget(context, index),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (widget.tabs.isNotEmpty) {
      _tabWidget(context, _currentIndex);
    }
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final isTransitioning =
        !disableAnimations &&
        _previousIndex != null &&
        _previousIndex != _currentIndex &&
        _builtTabs.containsKey(_previousIndex);

    // Paint hidden tabs first, then the outgoing tab underneath, and the active
    // tab on top so only the incoming tab fades in.
    final orderedIndices = <int>[
      for (final index in _builtTabs.keys)
        if (index != _currentIndex &&
            (!isTransitioning || index != _previousIndex))
          index,
      if (isTransitioning) _previousIndex!,
      if (widget.tabs.isNotEmpty) _currentIndex,
    ];

    final panels = TrainingPanels.resolve(
      context,
      MediaQuery.sizeOf(context).width,
    );
    final hinge = panels != null && panels.hinged && widget.tabs.length == 4;
    return PopScope(
      canPop: _currentIndex == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _currentIndex != 0) {
          _switchTo(0);
        }
      },
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            for (final index in orderedIndices)
              _buildTabLayer(
                context,
                index: index,
                isActive: index == _currentIndex,
                isPrevious: isTransitioning && index == _previousIndex,
                isTransitioning: isTransitioning,
              ),
          ],
        ),
        bottomNavigationBar: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.bottomBarOverlay != null)
              TrainingViewport(
                singlePane: true,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: widget.bottomBarOverlay!,
                  ),
                ),
              ),
            Container(
              decoration: BoxDecoration(
                color: c.background,
                border: Border(top: BorderSide(color: c.line)),
              ),
              child: SafeArea(
                top: false,
                child: SizedBox(
                  height: 62,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final tabCount = math.max(1, widget.tabs.length);
                      final width = hinge
                          ? constraints.maxWidth
                          : math.min(760.0, constraints.maxWidth);
                      final slotW = width / tabCount;
                      final inset = (constraints.maxWidth - width) / 2;
                      const pillW = 22.0;
                      final center = hinge
                          ? _currentIndex < 2
                                ? panels.left * (_currentIndex + .5) / 2
                                : panels.left +
                                      panels.gap +
                                      panels.right * (_currentIndex - 1.5) / 2
                          : inset + (_currentIndex + .5) * slotW;
                      final targetLeft = center - pillW / 2;
                      Widget group(int from, int to) => Row(
                        children: [
                          for (var i = from; i < to; i++)
                            Expanded(
                              child: _buildTabButton(
                                context,
                                i,
                                widget.tabs[i],
                              ),
                            ),
                        ],
                      );
                      return Stack(
                        children: [
                          if (widget.tabs.isNotEmpty)
                            AnimatedPositioned(
                              duration: disableAnimations
                                  ? Duration.zero
                                  : const Duration(milliseconds: 280),
                              curve: Curves.easeOutBack,
                              top: 0,
                              left: targetLeft.clamp(
                                0.0,
                                math.max(0.0, constraints.maxWidth - pillW),
                              ),
                              child: Container(
                                width: pillW,
                                height: 3,
                                decoration: BoxDecoration(
                                  color: c.accent,
                                  borderRadius: const BorderRadius.vertical(
                                    bottom: Radius.circular(3),
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: c.accent.withValues(alpha: 0.65),
                                      blurRadius: 8,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          if (hinge)
                            panels.layout(
                              context,
                              first: group(0, 2),
                              second: group(2, 4),
                            )
                          else
                            Center(
                              child: SizedBox(
                                width: width,
                                child: group(0, widget.tabs.length),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTabButton(
    BuildContext context,
    int index,
    CircularRevealTabItem tab,
  ) {
    final c = context.colors;
    final active = index == _currentIndex;

    return Semantics(
      button: true,
      selected: active,
      excludeSemantics: true,
      label: tab.label,
      child: InkWell(
        onTap: () => _switchTo(index),
        splashColor: c.accent.withValues(alpha: 0.08),
        highlightColor: Colors.transparent,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                active ? tab.activeIcon : tab.icon,
                size: 20,
                color: active ? c.text : c.muted,
              ),
              const SizedBox(height: 3),
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    tab.label,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                      color: active ? c.text : c.muted,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
