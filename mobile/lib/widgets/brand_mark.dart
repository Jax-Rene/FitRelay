import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Canonical FitRelay ("随练") Logo #23 — Twin Cadence Slash.
/// Crisp pure vector rendered with CustomPainter at any DPI.
class BrandMark extends StatelessWidget {
  const BrandMark({
    super.key,
    this.size = 44,
    this.showTile = true,
    this.animateEntrance = false,
  });

  final double size;
  final bool showTile;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final paintSize = Size.square(showTile ? size * 0.72 : size);
    final mark = (animateEntrance && !disableAnimations)
        ? TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0.0, end: 1.0),
            duration: const Duration(milliseconds: 460),
            curve: Curves.easeOutCubic,
            builder: (context, t, _) => CustomPaint(
              size: paintSize,
              painter: _TwinSlashPainter(
                primaryColor: c.text,
                accentColor: c.accent,
                progress: t,
              ),
            ),
          )
        : CustomPaint(
            size: paintSize,
            painter: _TwinSlashPainter(
              primaryColor: c.text,
              accentColor: c.accent,
            ),
          );
    if (!showTile) return mark;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.panel,
        borderRadius: BorderRadius.circular(size * 0.24),
        border: Border.all(color: c.cardBorder),
        boxShadow: c.softShadows,
      ),
      child: mark,
    );
  }
}

class _TwinSlashPainter extends CustomPainter {
  const _TwinSlashPainter({
    required this.primaryColor,
    required this.accentColor,
    this.progress = 1.0,
  });

  final Color primaryColor;
  final Color accentColor;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 100.0;
    final sy = size.height / 100.0;

    final leftT = (progress / 0.7).clamp(0.0, 1.0);
    final rightT = ((progress - 0.25) / 0.75).clamp(0.0, 1.0);
    final leftEased = Curves.easeOutCubic.transform(leftT);
    final rightEased = Curves.easeOutCubic.transform(rightT);

    final leftSlash = Path()
      ..moveTo(46.25 * sx, 20 * sy)
      ..lineTo(58.25 * sx, 20 * sy)
      ..lineTo(39.25 * sx, 80 * sy)
      ..lineTo(27.25 * sx, 80 * sy)
      ..close();

    final rightSlash = Path()
      ..moveTo(60.75 * sx, 35 * sy)
      ..lineTo(72.75 * sx, 35 * sy)
      ..lineTo(58.5 * sx, 80 * sy)
      ..lineTo(46.5 * sx, 80 * sy)
      ..close();

    if (leftEased > 0) {
      canvas.save();
      canvas.translate((-6.0 * (1.0 - leftEased)) * sx, (10.0 * (1.0 - leftEased)) * sy);
      canvas.drawPath(
        leftSlash,
        Paint()
          ..color = primaryColor.withValues(alpha: leftEased)
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      );
      canvas.restore();
    }
    if (rightEased > 0) {
      canvas.save();
      canvas.translate((-6.0 * (1.0 - rightEased)) * sx, (12.0 * (1.0 - rightEased)) * sy);
      canvas.drawPath(
        rightSlash,
        Paint()
          ..color = accentColor.withValues(alpha: rightEased)
          ..style = PaintingStyle.fill
          ..isAntiAlias = true,
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _TwinSlashPainter oldDelegate) =>
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.accentColor != accentColor ||
      oldDelegate.progress != progress;
}
