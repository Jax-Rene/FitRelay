import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import 'motion_widgets.dart';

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
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              color: c.text,
              letterSpacing: -0.3,
            ),
          ),
        ),
        if (meta != null) ...[
          const SizedBox(width: 8),
          Text(
            meta!,
            style: TextStyle(
              color: c.muted,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
        const Spacer(),
        ?trailing,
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

class _TactileScaleRulerState extends State<TactileScaleRuler> {
  double _accumulatedDx = 0;
  static const double _pxPerUnit = 14.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: (_) => _accumulatedDx = 0,
      onHorizontalDragUpdate: (details) {
        _accumulatedDx += details.delta.dx;
        final steps = (_accumulatedDx / _pxPerUnit).truncate();
        if (steps != 0) {
          _accumulatedDx -= steps * _pxPerUnit;
          final next = (widget.value - steps).clamp(widget.min, widget.max);
          if (next != widget.value) {
            HapticFeedback.selectionClick();
            widget.onChanged(next);
          }
        }
      },
      child: SizedBox(
        height: 68,
        width: double.infinity,
        child: CustomPaint(
          painter: _ScaleRulerPainter(
            value: widget.value,
            min: widget.min,
            max: widget.max,
            pxPerUnit: _pxPerUnit,
            fontFamily: DefaultTextStyle.of(context).style.fontFamily,
            palette: c,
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

  final int value;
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

    final halfUnits = (centerX / pxPerUnit).ceil() + 1;
    final startUnit = math.max(min, value - halfUnits);
    final endUnit = math.min(max, value + halfUnits);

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
      final alpha = (1.0 - distanceRatio * distanceRatio * 0.85).clamp(0.0, 1.0);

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
