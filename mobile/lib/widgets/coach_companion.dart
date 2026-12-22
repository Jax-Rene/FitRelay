import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';

/// Expressive moods for the minimalist hand-drawn coach companion.
enum CoachMood {
  wave('wave'),
  night('night'),
  cheer('cheer'),
  rest('rest'),
  ready('ready'),
  proud('proud');

  const CoachMood(this.code);

  final String code;

  static CoachMood fromCode(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'night':
        return CoachMood.night;
      case 'cheer':
        return CoachMood.cheer;
      case 'rest':
        return CoachMood.rest;
      case 'ready':
        return CoachMood.ready;
      case 'proud':
        return CoachMood.proud;
      case 'wave':
      default:
        return CoachMood.wave;
    }
  }
}

/// Optional post-workout mood stickers for warm personal reflection.
enum WorkoutMoodSticker {
  great('great', '爽到了'),
  pumped('pumped', '泵感拉满'),
  steady('steady', '稳稳拿下'),
  tough('tough', '勉强撑完'),
  light('light', '活动了一下');

  const WorkoutMoodSticker(this.code, this.label);

  final String code;
  final String label;

  static WorkoutMoodSticker? fromCode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    final key = raw.trim().toLowerCase();
    for (final value in WorkoutMoodSticker.values) {
      if (value.code == key || value.label == raw.trim()) return value;
    }
    return null;
  }
}

/// Minimalist single-line hand-drawn fitness coach mascot with finite bounce animation.
class CoachCompanionAvatar extends StatefulWidget {
  const CoachCompanionAvatar({
    super.key,
    this.mood = CoachMood.wave,
    this.size = 48,
    this.triggerKey = 0,
    this.onTap,
    this.semanticLabel = '随练搭子',
  });

  final CoachMood mood;
  final double size;
  final int triggerKey;
  final VoidCallback? onTap;
  final String semanticLabel;

  @override
  State<CoachCompanionAvatar> createState() => _CoachCompanionAvatarState();
}

class _CoachCompanionAvatarState extends State<CoachCompanionAvatar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    _playOnce();
  }

  @override
  void didUpdateWidget(covariant CoachCompanionAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mood != widget.mood ||
        oldWidget.triggerKey != widget.triggerKey) {
      _playOnce();
    }
  }

  void _playOnce() {
    if (!mounted) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1.0;
      return;
    }
    _controller.forward(from: 0);
  }

  void _handleTap() {
    HapticFeedback.selectionClick();
    _playOnce();
    widget.onTap?.call();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    final avatar = Semantics(
      label: widget.semanticLabel,
      button: widget.onTap != null,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = disableAnim ? 1.0 : _controller.value;
          final bounce = disableAnim ? 0.0 : math.sin(math.pi * t);
          final wobble =
              disableAnim ? 0.0 : math.sin(math.pi * 2 * t) * (1 - t) * 0.09;
          final scale = 1.0 + bounce * 0.065;
          final translateY = -bounce * 3.0;
          return Transform.translate(
            offset: Offset(0, translateY),
            child: Transform.rotate(
              angle: wobble,
              child: Transform.scale(
                scale: scale,
                child: SizedBox(
                  width: widget.size,
                  height: widget.size,
                  child: CustomPaint(
                    painter: _CoachMascotPainter(
                      mood: widget.mood,
                      progress: t,
                      inkColor: c.text,
                      accentColor: c.accent,
                      sageColor: c.sage,
                      amberColor: c.amber,
                      paperColor: c.panel,
                      washColor: c.backgroundRaised,
                      blushColor: c.accent.withValues(alpha: c.isDark ? 0.32 : 0.24),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );

    if (widget.onTap == null) return avatar;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _handleTap,
      child: avatar,
    );
  }
}

class _CoachMascotPainter extends CustomPainter {
  const _CoachMascotPainter({
    required this.mood,
    required this.progress,
    required this.inkColor,
    required this.accentColor,
    required this.sageColor,
    required this.amberColor,
    required this.paperColor,
    required this.washColor,
    required this.blushColor,
  });

  final CoachMood mood;
  final double progress;
  final Color inkColor;
  final Color accentColor;
  final Color sageColor;
  final Color amberColor;
  final Color paperColor;
  final Color washColor;
  final Color blushColor;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final cx = s * 0.5;
    final cy = s * 0.52;
    final r = s * 0.38;

    // Warm hand-drawn circular wash backdrop.
    final haloPaint = Paint()
      ..style = PaintingStyle.fill
      ..color = washColor;
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx, cy + s * 0.01), width: s * 0.92, height: s * 0.9),
      haloPaint,
    );

    // Subtle sketchy outer ring.
    final sketchRing = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (s * 0.025).clamp(1.0, 2.0)
      ..strokeCap = StrokeCap.round
      ..color = inkColor.withValues(alpha: 0.14);
    canvas.drawArc(
      Rect.fromCenter(center: Offset(cx - s * 0.01, cy), width: s * 0.92, height: s * 0.91),
      -math.pi * 0.85,
      math.pi * 1.75,
      false,
      sketchRing,
    );

    final inkStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (s * 0.048).clamp(1.6, 3.0)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = inkColor;

    // Organic slightly imperfect round head fill.
    final headPath = Path();
    const steps = 28;
    for (var i = 0; i <= steps; i++) {
      final a = (i / steps) * math.pi * 2;
      final wobble = 1.0 +
          math.sin(a * 3 + 0.6) * 0.028 +
          math.cos(a * 2 - 0.3) * 0.022;
      final x = cx + math.cos(a) * r * wobble;
      final y = cy + math.sin(a) * r * 0.97 * wobble;
      if (i == 0) {
        headPath.moveTo(x, y);
      } else {
        headPath.lineTo(x, y);
      }
    }
    headPath.close();

    canvas.drawPath(headPath, Paint()..color = paperColor);
    canvas.drawPath(headPath, inkStroke);

    // Signature terracotta sweatband (slightly tilted for playful hand-drawn feel).
    final bandPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (s * 0.11).clamp(3.6, 7.0)
      ..strokeCap = StrokeCap.round
      ..color = mood == CoachMood.rest ? sageColor : accentColor;
    final bandPath = Path()
      ..moveTo(cx - r * 0.92, cy - r * 0.28)
      ..quadraticBezierTo(cx, cy - r * 0.56, cx + r * 0.94, cy - r * 0.30);
    canvas.drawPath(bandPath, bandPaint);

    // Sweatband tiny ribbon tails on the right side.
    final ribbonPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (s * 0.045).clamp(1.5, 2.8)
      ..strokeCap = StrokeCap.round
      ..color = mood == CoachMood.rest ? sageColor : accentColor;
    final tailSwing = math.sin(math.pi * progress) * s * 0.04;
    canvas.drawLine(
      Offset(cx + r * 0.88, cy - r * 0.30),
      Offset(cx + r * 1.18, cy - r * 0.44 + tailSwing),
      ribbonPaint,
    );
    canvas.drawLine(
      Offset(cx + r * 0.88, cy - r * 0.24),
      Offset(cx + r * 1.22, cy - r * 0.16 - tailSwing),
      ribbonPaint,
    );

    // Soft hand-drawn rosy cheeks.
    final cheekPaint = Paint()..color = blushColor;
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx - r * 0.48, cy + r * 0.22), width: r * 0.32, height: r * 0.18),
      cheekPaint,
    );
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx + r * 0.48, cy + r * 0.22), width: r * 0.32, height: r * 0.18),
      cheekPaint,
    );

    // Mood-specific eyes & mouth.
    final eyeY = cy + r * 0.04;
    final eyeOffsetX = r * 0.34;
    final dotRadius = (s * 0.036).clamp(1.3, 2.6);
    final inkFill = Paint()..color = inkColor;

    switch (mood) {
      case CoachMood.wave:
        canvas.drawCircle(Offset(cx - eyeOffsetX, eyeY), dotRadius, inkFill);
        canvas.drawCircle(Offset(cx + eyeOffsetX, eyeY), dotRadius, inkFill);
        final smile = Path()
          ..moveTo(cx - r * 0.24, cy + r * 0.29)
          ..quadraticBezierTo(cx, cy + r * 0.50, cx + r * 0.25, cy + r * 0.27);
        canvas.drawPath(smile, inkStroke);
        // Little waving hand prop at bottom-left.
        _drawMiniSpark(canvas, Offset(s * 0.13, s * 0.23), s * 0.06, accentColor);
      case CoachMood.night:
        // Soft closed sleepy arcs.
        final leftEye = Path()
          ..moveTo(cx - eyeOffsetX - r * 0.13, eyeY)
          ..quadraticBezierTo(cx - eyeOffsetX, eyeY + r * 0.11, cx - eyeOffsetX + r * 0.13, eyeY);
        final rightEye = Path()
          ..moveTo(cx + eyeOffsetX - r * 0.13, eyeY)
          ..quadraticBezierTo(cx + eyeOffsetX, eyeY + r * 0.11, cx + eyeOffsetX + r * 0.13, eyeY);
        canvas.drawPath(leftEye, inkStroke);
        canvas.drawPath(rightEye, inkStroke);
        final gentleMouth = Path()
          ..moveTo(cx - r * 0.16, cy + r * 0.32)
          ..quadraticBezierTo(cx, cy + r * 0.41, cx + r * 0.16, cy + r * 0.31);
        canvas.drawPath(gentleMouth, inkStroke);
        // Tiny crescent moon at top-left.
        _drawCrescent(canvas, Offset(s * 0.16, s * 0.18), s * 0.08, amberColor);
      case CoachMood.cheer:
        // Happy inverted arc eyes.
        final leftEye = Path()
          ..moveTo(cx - eyeOffsetX - r * 0.13, eyeY + r * 0.04)
          ..quadraticBezierTo(cx - eyeOffsetX, eyeY - r * 0.12, cx - eyeOffsetX + r * 0.13, eyeY + r * 0.04);
        final rightEye = Path()
          ..moveTo(cx + eyeOffsetX - r * 0.13, eyeY + r * 0.04)
          ..quadraticBezierTo(cx + eyeOffsetX, eyeY - r * 0.12, cx + eyeOffsetX + r * 0.13, eyeY + r * 0.04);
        canvas.drawPath(leftEye, inkStroke);
        canvas.drawPath(rightEye, inkStroke);
        final bigSmile = Path()
          ..moveTo(cx - r * 0.26, cy + r * 0.26)
          ..quadraticBezierTo(cx, cy + r * 0.56, cx + r * 0.26, cy + r * 0.26);
        canvas.drawPath(bigSmile, inkStroke);
        _drawMiniSpark(canvas, Offset(s * 0.14, s * 0.20), s * 0.075, amberColor);
      case CoachMood.rest:
        // Calm horizontal resting eyes + gentle 'o' exhale mouth.
        canvas.drawLine(
          Offset(cx - eyeOffsetX - r * 0.12, eyeY + r * 0.02),
          Offset(cx - eyeOffsetX + r * 0.12, eyeY + r * 0.02),
          inkStroke,
        );
        canvas.drawLine(
          Offset(cx + eyeOffsetX - r * 0.12, eyeY + r * 0.02),
          Offset(cx + eyeOffsetX + r * 0.12, eyeY + r * 0.02),
          inkStroke,
        );
        canvas.drawCircle(
          Offset(cx, cy + r * 0.34),
          (r * 0.10).clamp(1.6, 3.6),
          inkStroke,
        );
        _drawMiniSpark(canvas, Offset(s * 0.14, s * 0.22), s * 0.055, sageColor);
      case CoachMood.ready:
        // Focused eyes + subtle confident brows.
        canvas.drawCircle(Offset(cx - eyeOffsetX, eyeY + r * 0.02), dotRadius, inkFill);
        canvas.drawCircle(Offset(cx + eyeOffsetX, eyeY + r * 0.02), dotRadius, inkFill);
        canvas.drawLine(
          Offset(cx - eyeOffsetX - r * 0.12, eyeY - r * 0.15),
          Offset(cx - eyeOffsetX + r * 0.10, eyeY - r * 0.09),
          inkStroke,
        );
        canvas.drawLine(
          Offset(cx + eyeOffsetX + r * 0.12, eyeY - r * 0.15),
          Offset(cx + eyeOffsetX - r * 0.10, eyeY - r * 0.09),
          inkStroke,
        );
        final smirk = Path()
          ..moveTo(cx - r * 0.20, cy + r * 0.31)
          ..quadraticBezierTo(cx + r * 0.04, cy + r * 0.44, cx + r * 0.22, cy + r * 0.27);
        canvas.drawPath(smirk, inkStroke);
      case CoachMood.proud:
        canvas.drawCircle(Offset(cx - eyeOffsetX, eyeY), dotRadius, inkFill);
        canvas.drawCircle(Offset(cx + eyeOffsetX, eyeY), dotRadius, inkFill);
        final smile = Path()
          ..moveTo(cx - r * 0.26, cy + r * 0.26)
          ..quadraticBezierTo(cx, cy + r * 0.54, cx + r * 0.26, cy + r * 0.25);
        canvas.drawPath(smile, inkStroke);
        _drawMiniSpark(canvas, Offset(s * 0.13, s * 0.19), s * 0.075, amberColor);
        _drawMiniSpark(canvas, Offset(s * 0.86, s * 0.80), s * 0.055, sageColor);
    }
  }

  void _drawMiniSpark(Canvas canvas, Offset center, double radius, Color color) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (radius * 0.34).clamp(1.2, 2.2)
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.drawLine(
      Offset(center.dx, center.dy - radius),
      Offset(center.dx, center.dy + radius),
      p,
    );
    canvas.drawLine(
      Offset(center.dx - radius, center.dy),
      Offset(center.dx + radius, center.dy),
      p,
    );
  }

  void _drawCrescent(Canvas canvas, Offset center, double radius, Color color) {
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (radius * 0.32).clamp(1.2, 2.2)
      ..strokeCap = StrokeCap.round
      ..color = color;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      math.pi * 0.25,
      math.pi * 1.25,
      false,
      p,
    );
  }

  @override
  bool shouldRepaint(covariant _CoachMascotPainter oldDelegate) =>
      oldDelegate.mood != mood ||
      oldDelegate.progress != progress ||
      oldDelegate.inkColor != inkColor ||
      oldDelegate.accentColor != accentColor ||
      oldDelegate.paperColor != paperColor;
}

/// Warm paper speech card with a subtle hand-drawn sketchy border.
class HandDrawnSpeechCard extends StatelessWidget {
  const HandDrawnSpeechCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
    this.borderColor,
    this.backgroundColor,
    this.showTail = true,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final Color? backgroundColor;
  final bool showTail;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return CustomPaint(
      painter: _HandDrawnBoxPainter(
        strokeColor: borderColor ?? c.lineStrong,
        fillColor: backgroundColor ?? c.panel,
        showTail: showTail,
      ),
      child: Padding(
        padding: padding,
        child: child,
      ),
    );
  }
}

class _HandDrawnBoxPainter extends CustomPainter {
  const _HandDrawnBoxPainter({
    required this.strokeColor,
    required this.fillColor,
    required this.showTail,
  });

  final Color strokeColor;
  final Color fillColor;
  final bool showTail;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(0.8, 0.8, size.width - 1.6, size.height - 1.6);
    final rrect = RRect.fromRectAndCorners(
      rect,
      topLeft: Radius.circular(showTail ? 4 : 13),
      topRight: const Radius.circular(14),
      bottomLeft: const Radius.circular(13),
      bottomRight: const Radius.circular(15),
    );
    canvas.drawRRect(rrect, Paint()..color = fillColor);

    final primary = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round
      ..color = strokeColor.withValues(alpha: 0.72);
    canvas.drawRRect(rrect, primary);

    // Subtle offset pencil ghost stroke along bottom-right for tactile warmth.
    final ghost = Path()
      ..moveTo(rect.left + 12, rect.bottom + 0.6)
      ..quadraticBezierTo(
        rect.center.dx,
        rect.bottom + 1.5,
        rect.right - 10,
        rect.bottom + 0.4,
      );
    canvas.drawPath(
      ghost,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..strokeCap = StrokeCap.round
        ..color = strokeColor.withValues(alpha: 0.3),
    );
  }

  @override
  bool shouldRepaint(covariant _HandDrawnBoxPainter oldDelegate) =>
      oldDelegate.strokeColor != strokeColor ||
      oldDelegate.fillColor != fillColor ||
      oldDelegate.showTail != showTail;
}

/// Delicate hand-drawn pencil divider rule.
class HandDrawnDivider extends StatelessWidget {
  const HandDrawnDivider({super.key, this.color, this.height = 12});

  final Color? color;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    width: double.infinity,
    child: CustomPaint(
      painter: _HandDrawnDividerPainter(
        color: color ?? context.colors.lineStrong.withValues(alpha: 0.6),
      ),
    ),
  );
}

class _HandDrawnDividerPainter extends CustomPainter {
  const _HandDrawnDividerPainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round
      ..color = color;
    final path = Path()
      ..moveTo(0, y + 0.3)
      ..cubicTo(
        size.width * 0.28,
        y - 0.9,
        size.width * 0.68,
        y + 1.0,
        size.width,
        y - 0.3,
      );
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _HandDrawnDividerPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Crisp minimalist hand-drawn mood icon for post-workout stickers.
class HandDrawnMoodIcon extends StatelessWidget {
  const HandDrawnMoodIcon({
    super.key,
    required this.sticker,
    this.size = 16,
    this.color,
  });

  final WorkoutMoodSticker sticker;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(
      painter: _MoodStickerPainter(
        sticker: sticker,
        color: color ?? context.colors.text,
      ),
    ),
  );
}

class _MoodStickerPainter extends CustomPainter {
  const _MoodStickerPainter({required this.sticker, required this.color});
  final WorkoutMoodSticker sticker;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (s * 0.1).clamp(1.2, 1.8)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;

    switch (sticker) {
      case WorkoutMoodSticker.great:
        // Spark star.
        final path = Path()
          ..moveTo(s * 0.5, s * 0.1)
          ..quadraticBezierTo(s * 0.52, s * 0.48, s * 0.9, s * 0.5)
          ..quadraticBezierTo(s * 0.52, s * 0.52, s * 0.5, s * 0.9)
          ..quadraticBezierTo(s * 0.48, s * 0.52, s * 0.1, s * 0.5)
          ..quadraticBezierTo(s * 0.48, s * 0.48, s * 0.5, s * 0.1);
        canvas.drawPath(path, stroke);
      case WorkoutMoodSticker.pumped:
        // Simple flame / power arc.
        final path = Path()
          ..moveTo(s * 0.52, s * 0.12)
          ..cubicTo(s * 0.85, s * 0.42, s * 0.86, s * 0.82, s * 0.5, s * 0.88)
          ..cubicTo(s * 0.14, s * 0.82, s * 0.18, s * 0.46, s * 0.36, s * 0.3)
          ..quadraticBezierTo(s * 0.42, s * 0.44, s * 0.52, s * 0.12);
        canvas.drawPath(path, stroke);
      case WorkoutMoodSticker.steady:
        // Hand-drawn check inside loose circle.
        canvas.drawCircle(Offset(s * 0.5, s * 0.5), s * 0.38, stroke);
        final check = Path()
          ..moveTo(s * 0.32, s * 0.52)
          ..lineTo(s * 0.46, s * 0.65)
          ..lineTo(s * 0.70, s * 0.36);
        canvas.drawPath(check, stroke);
      case WorkoutMoodSticker.tough:
        // Little sweat drop.
        final drop = Path()
          ..moveTo(s * 0.5, s * 0.14)
          ..cubicTo(s * 0.78, s * 0.48, s * 0.8, s * 0.84, s * 0.5, s * 0.88)
          ..cubicTo(s * 0.2, s * 0.84, s * 0.22, s * 0.48, s * 0.5, s * 0.14);
        canvas.drawPath(drop, stroke);
      case WorkoutMoodSticker.light:
        // Gentle breeze wave.
        final w1 = Path()
          ..moveTo(s * 0.16, s * 0.4)
          ..quadraticBezierTo(s * 0.42, s * 0.22, s * 0.62, s * 0.4)
          ..quadraticBezierTo(s * 0.76, s * 0.52, s * 0.86, s * 0.38);
        final w2 = Path()
          ..moveTo(s * 0.2, s * 0.68)
          ..quadraticBezierTo(s * 0.45, s * 0.52, s * 0.68, s * 0.68);
        canvas.drawPath(w1, stroke);
        canvas.drawPath(w2, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant _MoodStickerPainter oldDelegate) =>
      oldDelegate.sticker != sticker || oldDelegate.color != color;
}
