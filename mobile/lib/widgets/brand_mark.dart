import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Canonical FitRelay ("随练") Logo #23 — Twin Cadence Slash.
/// Crisp pure vector rendered with CustomPainter at any DPI.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 44, this.showTile = true});

  final double size;
  final bool showTile;

  @override
  Widget build(BuildContext context) {
    final mark = CustomPaint(
      size: Size.square(showTile ? size * 0.72 : size),
      painter: const _TwinSlashPainter(),
    );
    if (!showTile) return mark;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(size * 0.24),
        border: Border.all(color: const Color(0xFFECEEF2)),
        boxShadow: AppShadows.soft,
      ),
      child: mark,
    );
  }
}

class _TwinSlashPainter extends CustomPainter {
  const _TwinSlashPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 100.0;
    final sy = size.height / 100.0;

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

    canvas.drawPath(
      leftSlash,
      Paint()
        ..color = AppColors.text
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
    canvas.drawPath(
      rightSlash,
      Paint()
        ..color = AppColors.accent
        ..style = PaintingStyle.fill
        ..isAntiAlias = true,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
