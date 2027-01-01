import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import 'motion_widgets.dart';
import 'adjustment_physics.dart';

/// Flat architectural container with crisp hairline border and zero drop shadow.
class SoftCard extends StatelessWidget {
  const SoftCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.color,
    this.borderRadius = 8,
    this.borderColor,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final double borderRadius;
  final Color? borderColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final radius = BorderRadius.circular(borderRadius);
    final decoration = BoxDecoration(
      color: color ?? c.panel,
      borderRadius: radius,
      border: Border.all(
        color: borderColor ?? c.cardBorder,
        width: borderColor != null ? 1.0 : 0.75,
      ),
    );
    if (onTap == null) {
      return Container(padding: padding, decoration: decoration, child: child);
    }
    return DecoratedBox(
      decoration: decoration,
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

/// Clean borderless editorial stat cell with crisp tabular figure.
class MetricPill extends StatelessWidget {
  const MetricPill({
    super.key,
    required this.value,
    required this.label,
    this.tint,
    this.valueColor,
    this.valueFontSize = 22,
  });

  final String value;
  final String label;
  final Color? tint;
  final Color? valueColor;
  final double valueFontSize;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              maxLines: 1,
              style: TextStyle(
                fontSize: valueFontSize,
                height: 1.15,
                fontWeight: FontWeight.w800,
                color: valueColor ?? c.text,
                letterSpacing: -0.4,
                fontFeatures: AppTextStyles.tabular,
              ),
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: c.muted,
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// Clean consumer section header.
class EditorialSectionHeader extends StatelessWidget {
  const EditorialSectionHeader({
    super.key,
    required this.title,
    this.meta,
    this.trailing,
    this.showSlash = false,
  });

  final String title;
  final String? meta;
  final Widget? trailing;
  final bool showSlash;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final titleText = Text(
      title,
      style: TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w800,
        color: c.text,
        letterSpacing: -0.3,
      ),
    );
    // Keep title and meta grouped without a Spacer stealing half the row width.
    final heading = meta == null
        ? titleText
        : Wrap(
            spacing: 8,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              titleText,
              Text(
                meta!,
                style: TextStyle(
                  color: c.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: heading),
        if (trailing != null) ...[const SizedBox(width: 8), trailing!],
      ],
    );
  }
}

/// True hairline editorial stat strip separated by 1px horizontal/vertical dividers.
class HairlineMetricStrip extends StatelessWidget {
  const HairlineMetricStrip({
    super.key,
    required this.items,
    this.accentFirst,
    this.valueColors,
    this.valueFontSize = 24,
    this.verticalPadding = 12,
    this.animateValues = false,
  });

  final List<({String value, String label})> items;
  final Color? accentFirst;
  final List<Color?>? valueColors;
  final double valueFontSize;
  final double verticalPadding;
  final bool animateValues;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        border: Border.symmetric(horizontal: BorderSide(color: c.line)),
      ),
      padding: EdgeInsets.symmetric(vertical: verticalPadding),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Container(width: 1, height: 32, color: c.line),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Builder(
                        builder: (context) {
                          final valueStyle = TextStyle(
                            fontSize: valueFontSize,
                            height: 1.15,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.4,
                            color:
                                (valueColors != null && i < valueColors!.length
                                    ? valueColors![i]
                                    : null) ??
                                (i == 0 && accentFirst != null
                                    ? accentFirst!
                                    : c.text),
                            fontFeatures: AppTextStyles.tabular,
                          );
                          final parsed = animateValues
                              ? int.tryParse(items[i].value)
                              : null;
                          if (parsed != null && parsed >= 0) {
                            return AnimatedCountUp(
                              target: parsed,
                              maxLines: 1,
                              style: valueStyle,
                            );
                          }
                          return Text(
                            items[i].value,
                            maxLines: 1,
                            style: valueStyle,
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      items[i].label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.muted,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Crisp athletic hairline progress bar.
class CadenceProgressBar extends StatelessWidget {
  const CadenceProgressBar({
    super.key,
    required this.value,
    this.activeColor,
    this.trackColor,
    this.height = 3,
  });

  final double value;
  final Color? activeColor;
  final Color? trackColor;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final clamped = value.clamp(0.0, 1.0);
    final radius = BorderRadius.circular(height / 2);
    return LayoutBuilder(
      builder: (context, constraints) => ClipRRect(
        borderRadius: radius,
        child: Container(
          height: height,
          width: double.infinity,
          color: trackColor ?? c.backgroundRaised,
          alignment: Alignment.centerLeft,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
            width: constraints.maxWidth * clamped,
            height: height,
            decoration: BoxDecoration(
              color: activeColor ?? c.accent,
              borderRadius: radius,
            ),
          ),
        ),
      ),
    );
  }
}

/// Soft modern draggable scale ruler for height/weight onboarding instrumentation.
class TactileScaleRuler extends StatefulWidget {
  const TactileScaleRuler({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
  });

  final int value;
  final int min;
  final int max;
  final ValueChanged<int> onChanged;

  @override
  State<TactileScaleRuler> createState() => _TactileScaleRulerState();
}

class _TactileScaleRulerState extends State<TactileScaleRuler>
    with SingleTickerProviderStateMixin {
  static const double _pxPerUnit = 14.0;
  double _dragValue = 0;
  int? _beforeDrag;

  late final AnimationController _controller = AnimationController.unbounded(
    vsync: this,
  );
  late double _position = widget.value.toDouble();
  int _lastReported = 0;

  @override
  void initState() {
    super.initState();
    _lastReported = widget.value;
    _controller.addListener(_onTick);
  }

  @override
  void didUpdateWidget(covariant TactileScaleRuler oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_controller.isAnimating && widget.value != _lastReported) {
      _lastReported = widget.value;
      _position = widget.value.toDouble();
    }
  }

  void _onTick() {
    if (!mounted) return;
    setState(() => _position = _controller.value);
    _emitIfChanged(_position);
  }

  void _emitIfChanged(double pos) {
    final rounded = pos.round().clamp(widget.min, widget.max);
    if (rounded != _lastReported) {
      _lastReported = rounded;
      HapticFeedback.selectionClick();
      widget.onChanged(rounded);
    }
  }

  void _handleDragStart(DragStartDetails _) {
    _controller.stop();
    _beforeDrag = _lastReported;
    _dragValue = _position.clamp(widget.min.toDouble(), widget.max.toDouble());
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    final delta = -details.delta.dx / _pxPerUnit;
    final lo = widget.min.toDouble(), hi = widget.max.toDouble();
    if (_dragValue < lo && delta > 0) _dragValue = lo;
    if (_dragValue > hi && delta < 0) _dragValue = hi;
    _dragValue = (_dragValue + delta).clamp(lo - 20, hi + 20);
    final next = AdjustmentPhysics.scale(_dragValue, lo, hi, overshoot: 3.5);
    setState(() => _position = next);
    _emitIfChanged(next);
  }

  void _cancelDrag() {
    final start = _beforeDrag;
    if (start == null) return;
    _beforeDrag = null;
    _controller.stop();
    setState(() => _position = start.toDouble());
    _emitIfChanged(_position);
  }

  void _handleDragEnd(DragEndDetails details) {
    if (_beforeDrag == null) return;
    _beforeDrag = null;
    final velUnits = (-(details.primaryVelocity ?? 0.0) / _pxPerUnit).clamp(
      -16.0,
      16.0,
    );
    if (MediaQuery.disableAnimationsOf(context)) {
      final snapped = _position
          .round()
          .clamp(widget.min, widget.max)
          .toDouble();
      setState(() => _position = snapped);
      _emitIfChanged(snapped);
      return;
    }

    if (_position < widget.min || _position > widget.max) {
      final bound = _position < widget.min
          ? widget.min.toDouble()
          : widget.max.toDouble();
      _controller.animateWith(
        SpringSimulation(
          const SpringDescription(mass: 1.0, stiffness: 260, damping: 22),
          _position,
          bound,
          velUnits * 0.25,
        ),
      );
      return;
    }

    final projected = _position + velUnits * 0.085;
    final target = projected.round().clamp(widget.min, widget.max).toDouble();
    final isBoundaryBounce = projected < widget.min || projected > widget.max;
    _controller.animateWith(
      SpringSimulation(
        SpringDescription(
          mass: 1.0,
          stiffness: isBoundaryBounce ? 260 : 210,
          damping: isBoundaryBounce ? 20 : 24,
        ),
        _position,
        target,
        velUnits.clamp(-24.0, 24.0),
      ),
    );
  }

  @override
  void dispose() {
    _controller.removeListener(_onTick);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Listener(
      onPointerCancel: (_) => _cancelDrag(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: _handleDragStart,
        onHorizontalDragUpdate: _handleDragUpdate,
        onHorizontalDragEnd: _handleDragEnd,
        onHorizontalDragCancel: _cancelDrag,
        child: SizedBox(
          height: 68,
          width: double.infinity,
          child: CustomPaint(
            painter: _ScaleRulerPainter(
              value: _position,
              min: widget.min,
              max: widget.max,
              pxPerUnit: _pxPerUnit,
              fontFamily: DefaultTextStyle.of(context).style.fontFamily,
              palette: c,
            ),
          ),
        ),
      ),
    );
  }
}

class _ScaleRulerPainter extends CustomPainter {
  const _ScaleRulerPainter({
    required this.value,
    required this.min,
    required this.max,
    required this.pxPerUnit,
    required this.palette,
    this.fontFamily,
  });

  final double value;
  final int min;
  final int max;
  final double pxPerUnit;
  final AppPalette palette;
  final String? fontFamily;

  @override
  void paint(Canvas canvas, Size size) {
    final centerX = size.width / 2;
    final baselineY = size.height - 20;

    canvas.drawLine(
      Offset(0, baselineY),
      Offset(size.width, baselineY),
      Paint()
        ..color = palette.line
        ..strokeWidth = 1,
    );

    final halfUnits = (centerX / pxPerUnit).ceil() + 2;
    final startUnit = math.max(min, value.floor() - halfUnits);
    final endUnit = math.min(max, value.ceil() + halfUnits);

    for (var u = startUnit; u <= endUnit; u++) {
      final x = centerX + (u - value) * pxPerUnit;
      final isMajor10 = u % 10 == 0;
      final isMajor5 = u % 5 == 0;
      final tickHeight = isMajor10
          ? 26.0
          : isMajor5
          ? 16.0
          : 9.0;

      final distanceRatio = ((x - centerX).abs() / centerX).clamp(0.0, 1.0);
      final alpha = (1.0 - distanceRatio * distanceRatio * 0.85).clamp(
        0.0,
        1.0,
      );

      final paint = Paint()
        ..color = (isMajor5 ? palette.text : palette.lineStrong).withValues(
          alpha: (isMajor5 ? 0.55 : 0.9) * alpha,
        )
        ..strokeWidth = isMajor10 ? 1.8 : 1.1
        ..strokeCap = StrokeCap.round;

      canvas.drawLine(
        Offset(x, baselineY),
        Offset(x, baselineY - tickHeight),
        paint,
      );

      if (isMajor10 && alpha > 0.25) {
        final tp = TextPainter(
          text: TextSpan(
            text: '$u',
            style: TextStyle(
              fontFamily: fontFamily,
              color: palette.muted.withValues(alpha: alpha),
              fontSize: 10,
              fontWeight: FontWeight.w600,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(x - tp.width / 2, baselineY + 5));
      }
    }

    // Coral center indicator pill
    final needlePaint = Paint()
      ..color = palette.accent
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(centerX, baselineY + 2),
      Offset(centerX, baselineY - 36),
      needlePaint,
    );
    canvas.drawCircle(
      Offset(centerX, baselineY - 39),
      3.5,
      Paint()..color = palette.accent,
    );
  }

  @override
  bool shouldRepaint(covariant _ScaleRulerPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.min != min ||
      oldDelegate.max != max ||
      oldDelegate.fontFamily != fontFamily ||
      oldDelegate.palette != palette;
}
