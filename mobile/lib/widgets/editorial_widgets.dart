import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';

/// Tiny slanted parallelogram matching Logo #23 (Twin Cadence Slash, ~17.6° slope).
class CadenceSlashBar extends StatelessWidget {
  const CadenceSlashBar({
    super.key,
    this.width = 5,
    this.height = 14,
    this.color = AppColors.accent,
  });

  final double width;
  final double height;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final slant = height * (19.0 / 60.0);
    return SizedBox(
      width: width + slant,
      height: height,
      child: CustomPaint(
        painter: _CadenceSlashPainter(color: color, slant: slant),
      ),
    );
  }
}

class _CadenceSlashPainter extends CustomPainter {
  const _CadenceSlashPainter({required this.color, required this.slant});

  final Color color;
  final double slant;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(slant, 0)
      ..lineTo(size.width, 0)
      ..lineTo(size.width - slant, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant _CadenceSlashPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.slant != slant;
}

/// Subtle cropped twin-slash geometric watermark for obsidian hero surfaces.
class BrandSlashWatermark extends StatelessWidget {
  const BrandSlashWatermark({
    super.key,
    this.size = 140,
    this.color = Colors.white,
    this.opacity = 0.045,
  });

  final double size;
  final Color color;
  final double opacity;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _WatermarkPainter(
          color: color.withValues(alpha: opacity),
        ),
      ),
    ),
  );
}

class _WatermarkPainter extends CustomPainter {
  const _WatermarkPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 100.0;
    final sy = size.height / 100.0;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final leftSlash = Path()
      ..moveTo(46.25 * sx, 0 * sy)
      ..lineTo(62.25 * sx, 0 * sy)
      ..lineTo(35.0 * sx, 100 * sy)
      ..lineTo(19.0 * sx, 100 * sy)
      ..close();

    final rightSlash = Path()
      ..moveTo(67.75 * sx, 22 * sy)
      ..lineTo(83.75 * sx, 22 * sy)
      ..lineTo(63.5 * sx, 100 * sy)
      ..lineTo(47.5 * sx, 100 * sy)
      ..close();

    canvas.drawPath(leftSlash, paint);
    canvas.drawPath(rightSlash, paint);
  }

  @override
  bool shouldRepaint(covariant _WatermarkPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Crisp editorial section header with optional slanted #23 accent bar.
class EditorialSectionHeader extends StatelessWidget {
  const EditorialSectionHeader({
    super.key,
    required this.title,
    this.meta,
    this.trailing,
    this.showSlash = true,
  });

  final String title;
  final String? meta;
  final Widget? trailing;
  final bool showSlash;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (showSlash) ...[
          const CadenceSlashBar(width: 4, height: 13),
          const SizedBox(width: 7),
        ],
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: AppColors.text,
              letterSpacing: -0.2,
            ),
          ),
        ),
        if (meta != null) ...[
          const SizedBox(width: 8),
          Text(
            meta!,
            style: const TextStyle(
              color: AppColors.muted,
              fontSize: 11,
              fontWeight: FontWeight.w500,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ],
        const Spacer(),
        ?trailing,
      ],
    );
  }
}

/// Top/bottom 1px hairline-ruled metric strip with vertical dividers and tabular numerals.
class HairlineMetricStrip extends StatelessWidget {
  const HairlineMetricStrip({
    super.key,
    required this.items,
    this.accentFirst,
    this.valueFontSize = 28,
    this.verticalPadding = 14,
  });

  final List<({String value, String label})> items;
  final Color? accentFirst;
  final double valueFontSize;
  final double verticalPadding;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        border: Border.symmetric(
          horizontal: BorderSide(color: AppColors.line),
        ),
      ),
      child: IntrinsicHeight(
        child: Row(
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0)
                const VerticalDivider(
                  width: 1,
                  thickness: 1,
                  color: AppColors.line,
                  indent: 10,
                  endIndent: 10,
                ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: verticalPadding,
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          items[i].value,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: valueFontSize,
                            height: 1.1,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.6,
                            color: i == 0 && accentFirst != null
                                ? accentFirst!
                                : AppColors.text,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        items[i].label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.muted,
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
      ),
    );
  }
}

/// Minimal full-bleed progress track.
class CadenceProgressBar extends StatelessWidget {
  const CadenceProgressBar({
    super.key,
    required this.value,
    this.activeColor = AppColors.accent,
    this.trackColor = AppColors.line,
    this.height = 3,
  });

  final double value;
  final Color activeColor;
  final Color trackColor;
  final double height;

  @override
  Widget build(BuildContext context) {
    final clamped = value.clamp(0.0, 1.0);
    return LayoutBuilder(
      builder: (context, constraints) => Container(
        height: height,
        width: double.infinity,
        color: trackColor,
        alignment: Alignment.centerLeft,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          width: constraints.maxWidth * clamped,
          height: height,
          color: activeColor,
        ),
      ),
    );
  }
}

/// Custom-painted precision scale ruler for height/weight onboarding instrumentation.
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
    this.fontFamily,
  });

  final int value;
  final int min;
  final int max;
  final double pxPerUnit;
  final String? fontFamily;

  @override
  void paint(Canvas canvas, Size size) {
    final centerX = size.width / 2;
    final baselineY = size.height - 20;

    // Subtle baseline rule
    canvas.drawLine(
      Offset(0, baselineY),
      Offset(size.width, baselineY),
      Paint()
        ..color = AppColors.line
        ..strokeWidth = 1,
    );

    final halfUnits = (centerX / pxPerUnit).ceil() + 1;
    final startUnit = math.max(min, value - halfUnits);
    final endUnit = math.min(max, value + halfUnits);

    final minorPaint = Paint()
      ..color = AppColors.lineStrong
      ..strokeWidth = 1;
    final majorPaint = Paint()
      ..color = AppColors.text.withValues(alpha: 0.72)
      ..strokeWidth = 1.4;

    for (var u = startUnit; u <= endUnit; u++) {
      final x = centerX + (u - value) * pxPerUnit;
      final isMajor10 = u % 10 == 0;
      final isMajor5 = u % 5 == 0;
      final tickHeight = isMajor10
          ? 28.0
          : isMajor5
          ? 18.0
          : 10.0;

      // Edge fade
      final distanceRatio = ((x - centerX).abs() / centerX).clamp(0.0, 1.0);
      final alpha = (1.0 - distanceRatio * distanceRatio * 0.85).clamp(0.0, 1.0);

      final paint = isMajor5
          ? (Paint()
              ..color = majorPaint.color.withValues(alpha: 0.72 * alpha)
              ..strokeWidth = isMajor10 ? 1.5 : 1.1)
          : (Paint()
              ..color = minorPaint.color.withValues(alpha: alpha)
              ..strokeWidth = 1.0);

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
              color: AppColors.muted.withValues(alpha: alpha),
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

    // Precision terracotta center needle
    final needlePaint = Paint()
      ..color = AppColors.accent
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(centerX, baselineY + 2),
      Offset(centerX, baselineY - 38),
      needlePaint,
    );
    canvas.drawCircle(
      Offset(centerX, baselineY - 40),
      3.0,
      Paint()..color = AppColors.accent,
    );
  }

  @override
  bool shouldRepaint(covariant _ScaleRulerPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.min != min ||
      oldDelegate.max != max ||
      oldDelegate.fontFamily != fontFamily;
}
