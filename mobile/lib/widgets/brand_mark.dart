import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// Canonical Fitrelay Logo — 9x9 Micro-LED Dot Matrix Cadence Slash (`//`).
/// Pure vector rendered with CustomPainter at any DPI.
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
    final paintSize = Size.square(showTile ? size * 0.76 : size);
    // When rendered inside a hardware tile, always use the pure OLED bezel
    // palette (#050505 surface, #F5F5F5 white LEDs, #FF4F12 signal-orange LEDs)
    // so the mark stays iconic in both light and dark modes.
    final primaryLed = showTile ? const Color(0xFFF5F5F5) : c.text;
    final accentLed = showTile ? const Color(0xFFFF4F12) : c.accent;
    final unlitLed = showTile
        ? const Color(0xFF1C1C1C)
        : c.cardBorder.withValues(alpha: 0.7);

    final mark = (animateEntrance && !disableAnimations)
        ? TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0.0, end: 1.0),
            duration: const Duration(milliseconds: 560),
            curve: Curves.easeOutCubic,
            builder: (context, t, _) => CustomPaint(
              size: paintSize,
              painter: _DotMatrixSlashPainter(
                primaryColor: primaryLed,
                accentColor: accentLed,
                unlitColor: unlitLed,
                showGlow: showTile || c.isDark,
                progress: t,
              ),
            ),
          )
        : CustomPaint(
            size: paintSize,
            painter: _DotMatrixSlashPainter(
              primaryColor: primaryLed,
              accentColor: accentLed,
              unlitColor: unlitLed,
              showGlow: showTile || c.isDark,
            ),
          );

    if (!showTile) return mark;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: const Color(0xFF050505),
        borderRadius: BorderRadius.circular(size * 0.24),
        border: Border.all(
          color: c.isDark ? const Color(0xFF222222) : const Color(0xFF1F1F1F),
        ),
        boxShadow: c.softShadows,
      ),
      child: mark,
    );
  }
}

class _DotMatrixSlashPainter extends CustomPainter {
  const _DotMatrixSlashPainter({
    required this.primaryColor,
    required this.accentColor,
    required this.unlitColor,
    required this.showGlow,
    this.progress = 1.0,
  });

  final Color primaryColor;
  final Color accentColor;
  final Color unlitColor;
  final bool showGlow;
  final double progress;

  // Exact 9x9 Micro-LED coordinates (col, row), ordered bottom-left -> top-right
  // for staggered hardware boot illumination.
  static const List<(int, int)> _whiteDots = [
    (1, 6),
    (2, 5),
    (3, 4),
    (4, 3),
    (5, 2),
    (6, 1),
  ];

  static const List<(int, int)> _orangeDots = [
    (3, 6),
    (4, 5),
    (5, 4),
    (6, 3),
    (7, 2),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    final pad = side * 0.08;
    final step = (side - pad * 2) / 8.0;
    final unlitRadius = step * 0.25;
    final litRadius = step * 0.285;

    final unlitPaint = Paint()
      ..color = unlitColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    for (var row = 0; row < 9; row++) {
      for (var col = 0; col < 9; col++) {
        final center = Offset(pad + col * step, pad + row * step);
        canvas.drawCircle(center, unlitRadius, unlitPaint);
      }
    }

    void drawLedGroup(
      List<(int, int)> dots,
      Color color,
      double startAt,
      double glowAlpha,
    ) {
      for (var i = 0; i < dots.length; i++) {
        final (col, row) = dots[i];
        final dotStart = startAt + i * 0.075;
        final localT = ((progress - dotStart) / 0.28).clamp(0.0, 1.0);
        if (localT <= 0) continue;
        final eased = Curves.easeOutCubic.transform(localT);
        final center = Offset(pad + col * step, pad + row * step);
        if (showGlow) {
          canvas.drawCircle(
            center,
            litRadius * 1.65,
            Paint()
              ..color = color.withValues(alpha: glowAlpha * eased)
              ..maskFilter = MaskFilter.blur(BlurStyle.normal, litRadius * 0.85)
              ..isAntiAlias = true,
          );
        }
        canvas.drawCircle(
          center,
          litRadius * (0.7 + 0.3 * eased),
          Paint()
            ..color = color.withValues(alpha: eased)
            ..style = PaintingStyle.fill
            ..isAntiAlias = true,
        );
      }
    }

    drawLedGroup(_whiteDots, primaryColor, 0.0, 0.32);
    drawLedGroup(_orangeDots, accentColor, 0.16, 0.48);
  }

  @override
  bool shouldRepaint(covariant _DotMatrixSlashPainter oldDelegate) =>
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.accentColor != accentColor ||
      oldDelegate.unlitColor != unlitColor ||
      oldDelegate.showGlow != showGlow ||
      oldDelegate.progress != progress;
}
