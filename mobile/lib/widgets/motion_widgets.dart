import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Finite one-shot staggered entrance with fade, upward glide, and gentle scale settle.
class StaggeredEntrance extends StatefulWidget {
  const StaggeredEntrance({
    super.key,
    required this.child,
    this.index = 0,
    this.duration = const Duration(milliseconds: 380),
    this.staggerStep = const Duration(milliseconds: 45),
    this.offsetY = 14.0,
    this.initialScale = 0.985,
    this.curve = Curves.easeOutCubic,
  });

  final Widget child;
  final int index;
  final Duration duration;
  final Duration staggerStep;
  final double offsetY;
  final double initialScale;
  final Curve curve;

  @override
  State<StaggeredEntrance> createState() => _StaggeredEntranceState();
}

class _StaggeredEntranceState extends State<StaggeredEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );
  Timer? _delayTimer;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1.0;
      return;
    }
    final clampedIndex = widget.index.clamp(0, 8);
    if (clampedIndex == 0 || widget.staggerStep == Duration.zero) {
      _controller.forward();
    } else {
      _delayTimer = Timer(widget.staggerStep * clampedIndex, () {
        if (mounted) {
          _controller.forward();
        }
      });
    }
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final t = widget.curve.transform(_controller.value);
        final opacity = t.clamp(0.0, 1.0);
        final dy = (1.0 - t) * widget.offsetY;
        final scale = widget.initialScale + (1.0 - widget.initialScale) * t;
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(0, dy),
            child: Transform.scale(scale: scale, child: child),
          ),
        );
      },
    );
  }
}

/// Non-intercepting press-scale feedback wrapper driven by raw pointer events.
class TactilePress extends StatefulWidget {
  const TactilePress({
    super.key,
    required this.child,
    this.pressedScale = 0.965,
    this.haptic = false,
    this.enabled = true,
  });

  final Widget child;
  final double pressedScale;
  final bool haptic;
  final bool enabled;

  @override
  State<TactilePress> createState() => _TactilePressState();
}

class _TactilePressState extends State<TactilePress> {
  bool _pressed = false;

  void _setPressed(bool next) {
    if (_pressed == next || !mounted) return;
    setState(() => _pressed = next);
  }

  @override
  Widget build(BuildContext context) {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: widget.enabled
          ? (_) {
              if (widget.haptic) {
                HapticFeedback.selectionClick();
              }
              if (!disableAnimations) {
                _setPressed(true);
              }
            }
          : null,
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: (_pressed && !disableAnimations && widget.enabled)
            ? widget.pressedScale
            : 1.0,
        duration: _pressed
            ? const Duration(milliseconds: 90)
            : const Duration(milliseconds: 220),
        curve: _pressed ? Curves.easeOut : Curves.easeOutBack,
        child: widget.child,
      ),
    );
  }
}

/// Single-node animated text transition for rolling numeric or counter values.
/// Guarantees only one [Text] widget is mounted at any frame for deterministic tests.
class AnimatedValueText extends StatelessWidget {
  const AnimatedValueText(
    this.value, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines = 1,
    this.overflow,
    this.duration = const Duration(milliseconds: 180),
    this.slideOffset = 6.0,
  });

  final String value;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;
  final Duration duration;
  final double slideOffset;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      value,
      style: style,
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: overflow,
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      return text;
    }
    return TweenAnimationBuilder<double>(
      key: ValueKey(value),
      tween: Tween<double>(begin: 0.0, end: 1.0),
      duration: duration,
      curve: Curves.easeOutCubic,
      child: text,
      builder: (context, t, child) {
        final opacity = (0.55 + 0.45 * t).clamp(0.0, 1.0);
        final dy = (1.0 - t) * slideOffset;
        return Opacity(
          opacity: opacity,
          child: Transform.translate(offset: Offset(0, dy), child: child),
        );
      },
    );
  }
}

/// One-shot integer count-up animation for editorial metric strips and summaries.
class AnimatedCountUp extends StatelessWidget {
  const AnimatedCountUp({
    super.key,
    required this.target,
    this.prefix = '',
    this.suffix = '',
    this.style,
    this.maxLines = 1,
    this.duration = const Duration(milliseconds: 520),
  });

  final int target;
  final String prefix;
  final String suffix;
  final TextStyle? style;
  final int? maxLines;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context) || target <= 0) {
      return Text('$prefix$target$suffix', maxLines: maxLines, style: style);
    }
    return TweenAnimationBuilder<int>(
      tween: IntTween(begin: 0, end: target),
      duration: duration,
      curve: Curves.easeOutCubic,
      builder: (context, value, _) =>
          Text('$prefix$value$suffix', maxLines: maxLines, style: style),
    );
  }
}

/// Smoothly expands/collapses and cross-fades dynamic or conditional sections.
class SmoothReveal extends StatelessWidget {
  const SmoothReveal({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 280),
    this.switchDuration = const Duration(milliseconds: 240),
  });

  final Widget child;
  final Duration duration;
  final Duration switchDuration;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return child;
    }
    return AnimatedSize(
      duration: duration,
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: AnimatedSwitcher(
        duration: switchDuration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween<Offset>(
              begin: const Offset(0, 0.04),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: child,
      ),
    );
  }
}

/// Finite one-shot radial spark burst for set completion, rest done, and summary celebration.
class CompletionSparkBurst extends StatefulWidget {
  const CompletionSparkBurst({
    super.key,
    required this.child,
    this.triggerKey = 0,
    this.playOnMount = false,
    required this.color,
    required this.secondaryColor,
    this.size = 64,
    this.duration = const Duration(milliseconds: 680),
  });

  final Widget child;
  final int triggerKey;
  final bool playOnMount;
  final Color color;
  final Color secondaryColor;
  final double size;
  final Duration duration;

  @override
  State<CompletionSparkBurst> createState() => _CompletionSparkBurstState();
}

class _CompletionSparkBurstState extends State<CompletionSparkBurst>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  bool _mountedChecked = false;

  @override
  void initState() {
    super.initState();
    // Initialize eagerly so reduced-motion unmounts never create a ticker in dispose().
    _controller = AnimationController(vsync: this, duration: widget.duration);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_mountedChecked) return;
    _mountedChecked = true;
    if (widget.playOnMount && !MediaQuery.disableAnimationsOf(context)) {
      _controller.forward(from: 0.0);
    }
  }

  @override
  void didUpdateWidget(covariant CompletionSparkBurst oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.triggerKey != oldWidget.triggerKey &&
        widget.triggerKey > oldWidget.triggerKey &&
        !MediaQuery.disableAnimationsOf(context)) {
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final t = _controller.value;
        final isActive = _controller.isAnimating;
        // Quick elastic pop on child: 1.0 -> 1.12 -> 1.0
        final popScale = isActive
            ? 1.0 + 0.12 * math.sin(math.min(t * 1.4, 1.0) * math.pi)
            : 1.0;
        return Stack(
          alignment: Alignment.center,
          clipBehavior: Clip.none,
          children: [
            if (isActive)
              IgnorePointer(
                child: SizedBox(
                  width: widget.size,
                  height: widget.size,
                  child: CustomPaint(
                    painter: _SparkBurstPainter(
                      progress: t,
                      primary: widget.color,
                      secondary: widget.secondaryColor,
                    ),
                  ),
                ),
              ),
            Transform.scale(scale: popScale, child: child),
          ],
        );
      },
    );
  }
}

class _SparkBurstPainter extends CustomPainter {
  const _SparkBurstPainter({
    required this.progress,
    required this.primary,
    required this.secondary,
  });

  final double progress;
  final Color primary;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = size.shortestSide * 0.62;
    final eased = Curves.easeOutCubic.transform(progress);
    final opacity = (1.0 - progress).clamp(0.0, 1.0);
    final innerR = maxRadius * (0.28 + 0.44 * eased);
    final outerR = maxRadius * (0.48 + 0.52 * eased);

    const rays = 8;
    for (var i = 0; i < rays; i++) {
      final angle = (i * 2 * math.pi / rays) - math.pi / 4;
      final dir = Offset(math.cos(angle), math.sin(angle));
      final color = (i.isEven ? primary : secondary).withValues(alpha: opacity);
      if (i.isEven) {
        final paint = Paint()
          ..color = color
          ..strokeWidth = 2.2 * (1.0 - progress * 0.45)
          ..strokeCap = StrokeCap.round;
        canvas.drawLine(center + dir * innerR, center + dir * outerR, paint);
      } else {
        final dotPos = center + dir * ((innerR + outerR) * 0.52);
        canvas.drawCircle(
          dotPos,
          2.1 * (1.0 - progress * 0.5),
          Paint()..color = color,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SparkBurstPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.primary != primary ||
      oldDelegate.secondary != secondary;
}

/// Finite horizontal damped shake feedback triggered whenever [shakeCount] increases.
class ErrorShake extends StatefulWidget {
  const ErrorShake({
    super.key,
    required this.child,
    required this.shakeCount,
    this.amplitude = 7.0,
    this.duration = const Duration(milliseconds: 360),
  });

  final Widget child;
  final int shakeCount;
  final double amplitude;
  final Duration duration;

  @override
  State<ErrorShake> createState() => _ErrorShakeState();
}

class _ErrorShakeState extends State<ErrorShake>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    // Initialize eagerly so reduced-motion unmounts never create a ticker in dispose().
    _controller = AnimationController(vsync: this, duration: widget.duration);
  }

  @override
  void didUpdateWidget(covariant ErrorShake oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.shakeCount != oldWidget.shakeCount &&
        widget.shakeCount > oldWidget.shakeCount &&
        !MediaQuery.disableAnimationsOf(context)) {
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final t = _controller.value;
        final dx = _controller.isAnimating
            ? math.sin(t * math.pi * 6) * (1.0 - t) * widget.amplitude
            : 0.0;
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
    );
  }
}
