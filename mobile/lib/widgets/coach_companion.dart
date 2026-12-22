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
    this.semanticLabel = 'Kimo',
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
              disableAnim ? 0.0 : math.sin(math.pi * 2 * t) * (1 - t) * 0.085;
          final scale = 1.0 + bounce * 0.075;
          final translateY = -bounce * 3.5;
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
                      bodyColor: c.isDark
                          ? const Color(0xFF2D2926)
                          : const Color(0xFFFFFBF4),
                      earInnerColor: c.accent.withValues(
                        alpha: c.isDark ? 0.36 : 0.28,
                      ),
                      shadowColor: c.text.withValues(
                        alpha: c.isDark ? 0.24 : 0.09,
                      ),
                      washColor: c.backgroundRaised,
                      blushColor: const Color(0xFFF39C8B).withValues(
                        alpha: c.isDark ? 0.42 : 0.48,
                      ),
                      tongueColor: const Color(0xFFE97E6B),
                      isDark: c.isDark,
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
    required this.bodyColor,
    required this.earInnerColor,
    required this.shadowColor,
    required this.washColor,
    required this.blushColor,
    required this.tongueColor,
    required this.isDark,
  });

  final CoachMood mood;
  final double progress;
  final Color inkColor;
  final Color accentColor;
  final Color sageColor;
  final Color amberColor;
  final Color bodyColor;
  final Color earInnerColor;
  final Color shadowColor;
  final Color washColor;
  final Color blushColor;
  final Color tongueColor;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final cx = s * 0.49;
    final cy = s * 0.56;
    final rx = s * 0.35;
    final ry = s * 0.31;
    final outlineW = (s * 0.042).clamp(1.3, 2.6);
    final bandColor = mood == CoachMood.rest ? sageColor : accentColor;

    final inkStroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = outlineW
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = inkColor;

    final inkFill = Paint()..color = inkColor;
    final bodyFill = Paint()..color = bodyColor;

    // Soft warm ground shadow under Kimo.
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(cx, s * 0.90),
        width: s * 0.56,
        height: s * 0.11,
      ),
      Paint()..color = shadowColor,
    );

    // Subtle soft aura halo behind head.
    canvas.drawCircle(
      Offset(cx, cy - s * 0.02),
      s * 0.44,
      Paint()..color = washColor.withValues(alpha: isDark ? 0.55 : 0.72),
    );

    // Cute rounded cartoon ears tucked behind top of head.
    void drawEar(Offset center, double earR) {
      canvas.drawCircle(center, earR, bodyFill);
      canvas.drawCircle(center, earR * 0.54, Paint()..color = earInnerColor);
      canvas.drawCircle(center, earR, inkStroke);
    }

    drawEar(Offset(cx - rx * 0.64, cy - ry * 0.80), s * 0.11);
    drawEar(Offset(cx + rx * 0.64, cy - ry * 0.80), s * 0.11);

    // Plump squishy chibi head silhouette (wider cheeks for extra cuteness).
    final headRect = Rect.fromCenter(
      center: Offset(cx, cy),
      width: rx * 2.02,
      height: ry * 1.94,
    );
    final headPath = Path()
      ..addRRect(
        RRect.fromRectAndCorners(
          headRect,
          topLeft: Radius.circular(rx * 0.94),
          topRight: Radius.circular(rx * 0.94),
          bottomLeft: Radius.circular(rx * 0.88),
          bottomRight: Radius.circular(rx * 0.88),
        ),
      );
    canvas.drawPath(headPath, bodyFill);

    // Soft top cream highlight sheen.
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(cx - rx * 0.28, cy - ry * 0.56),
        width: rx * 0.48,
        height: ry * 0.24,
      ),
      Paint()
        ..color = Colors.white.withValues(alpha: isDark ? 0.07 : 0.65),
    );

    canvas.drawPath(headPath, inkStroke);

    // Bouncy little hair tuft sprouting above the headband.
    final tuftSwing = math.sin(math.pi * progress) * s * 0.035;
    final tuftPath = Path()
      ..moveTo(cx - s * 0.02, cy - ry * 0.94)
      ..quadraticBezierTo(
        cx - s * 0.07 + tuftSwing,
        cy - ry * 1.32,
        cx + s * 0.06 + tuftSwing,
        cy - ry * 1.24,
      );
    canvas.drawPath(
      tuftPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (outlineW * 1.1).clamp(1.6, 3.0)
        ..strokeCap = StrokeCap.round
        ..color = inkColor,
    );

    // Signature sporty sweatband with glossy stripe & fluttering ribbon tails.
    final bandStrokeW = (s * 0.115).clamp(3.6, 8.2);
    final bandPath = Path()
      ..moveTo(cx - rx * 0.92, cy - ry * 0.30)
      ..quadraticBezierTo(cx, cy - ry * 0.62, cx + rx * 0.93, cy - ry * 0.30);
    canvas.drawPath(
      bandPath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = bandStrokeW
        ..strokeCap = StrokeCap.round
        ..color = bandColor,
    );
    // Subtle dark border along the headband edges for cartoon crispness.
    final bandOutline = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (outlineW * 0.68).clamp(0.9, 1.7)
      ..strokeCap = StrokeCap.round
      ..color = inkColor.withValues(alpha: 0.72);
    canvas.drawPath(
      Path()
        ..moveTo(cx - rx * 0.92, cy - ry * 0.30 - bandStrokeW * 0.44)
        ..quadraticBezierTo(
          cx,
          cy - ry * 0.62 - bandStrokeW * 0.44,
          cx + rx * 0.93,
          cy - ry * 0.30 - bandStrokeW * 0.44,
        ),
      bandOutline,
    );
    // Inner cream sport stripe highlight on sweatband.
    canvas.drawPath(
      Path()
        ..moveTo(cx - rx * 0.34, cy - ry * 0.48)
        ..quadraticBezierTo(cx, cy - ry * 0.56, cx + rx * 0.30, cy - ry * 0.49),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (bandStrokeW * 0.22).clamp(1.0, 2.0)
        ..strokeCap = StrokeCap.round
        ..color = Colors.white.withValues(alpha: 0.62),
    );

    // Cute fluttering sweatband tails on the right.
    final tailSwing = math.sin(math.pi * progress) * s * 0.045;
    final tailPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (s * 0.052).clamp(1.8, 3.6)
      ..strokeCap = StrokeCap.round
      ..color = bandColor;
    canvas.drawLine(
      Offset(cx + rx * 0.92, cy - ry * 0.31),
      Offset(cx + rx * 1.24, cy - ry * 0.49 + tailSwing),
      tailPaint,
    );
    canvas.drawLine(
      Offset(cx + rx * 0.92, cy - ry * 0.24),
      Offset(cx + rx * 1.26, cy - ry * 0.14 - tailSwing),
      tailPaint,
    );

    // Soft rosy oval blush cheeks.
    final cheekPaint = Paint()..color = blushColor;
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(cx - rx * 0.50, cy + ry * 0.27),
        width: rx * 0.38,
        height: ry * 0.22,
      ),
      cheekPaint,
    );
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(cx + rx * 0.50, cy + ry * 0.27),
        width: rx * 0.38,
        height: ry * 0.22,
      ),
      cheekPaint,
    );

    // Glossy cartoon eyes helper with twin white catchlights.
    void drawShinyEye(Offset center, double ew, double eh) {
      canvas.drawOval(
        Rect.fromCenter(center: center, width: ew, height: eh),
        inkFill,
      );
      canvas.drawCircle(
        Offset(center.dx - ew * 0.20, center.dy - eh * 0.22),
        (ew * 0.26).clamp(0.8, 2.2),
        Paint()..color = Colors.white,
      );
      canvas.drawCircle(
        Offset(center.dx + ew * 0.18, center.dy + eh * 0.22),
        (ew * 0.13).clamp(0.5, 1.1),
        Paint()..color = Colors.white.withValues(alpha: 0.9),
      );
    }

    // Little happy smile with optional tiny coral tongue.
    void drawHappyGrin({bool withTongue = false, double depth = 0.58}) {
      final mouth = Path()
        ..moveTo(cx - rx * 0.23, cy + ry * 0.28)
        ..quadraticBezierTo(cx, cy + ry * depth, cx + rx * 0.23, cy + ry * 0.28);
      if (withTongue) {
        final fillPath = Path.from(mouth)..close();
        canvas.drawPath(fillPath, inkFill);
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset(cx, cy + ry * (depth - 0.14)),
            width: rx * 0.24,
            height: ry * 0.16,
          ),
          Paint()..color = tongueColor,
        );
      } else {
        canvas.drawPath(mouth, inkStroke);
      }
    }

    // Tiny cartoon paw helper.
    void drawPaw(Offset center, double pr) {
      canvas.drawCircle(center, pr, bodyFill);
      canvas.drawCircle(center, pr, inkStroke);
    }

    // Cute mini dumbbell prop helper.
    void drawMiniDumbbell(Offset center, double dw) {
      final bar = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = (dw * 0.22).clamp(1.6, 3.0)
        ..strokeCap = StrokeCap.round
        ..color = inkColor;
      canvas.drawLine(
        Offset(center.dx - dw * 0.65, center.dy + dw * 0.18),
        Offset(center.dx + dw * 0.65, center.dy - dw * 0.18),
        bar,
      );
      final platePaint = Paint()..color = accentColor;
      canvas.drawCircle(
        Offset(center.dx - dw * 0.62, center.dy + dw * 0.17),
        dw * 0.28,
        platePaint,
      );
      canvas.drawCircle(
        Offset(center.dx - dw * 0.62, center.dy + dw * 0.17),
        dw * 0.28,
        inkStroke..strokeWidth = (outlineW * 0.65).clamp(1.0, 1.7),
      );
      canvas.drawCircle(
        Offset(center.dx + dw * 0.62, center.dy - dw * 0.17),
        dw * 0.28,
        platePaint,
      );
      canvas.drawCircle(
        Offset(center.dx + dw * 0.62, center.dy - dw * 0.17),
        dw * 0.28,
        inkStroke,
      );
      inkStroke.strokeWidth = outlineW;
    }

    final eyeY = cy + ry * 0.06;
    final eyeX = rx * 0.36;
    final eyeW = s * 0.088;
    final eyeH = s * 0.102;

    switch (mood) {
      case CoachMood.wave:
        drawShinyEye(Offset(cx - eyeX, eyeY), eyeW, eyeH);
        drawShinyEye(Offset(cx + eyeX, eyeY), eyeW, eyeH);
        drawHappyGrin(depth: 0.56);
        // Cute waving paw at bottom-left + tiny sparkle.
        final waveBob = math.sin(math.pi * progress) * s * 0.04;
        drawPaw(Offset(cx - rx * 0.94, cy + ry * 0.44 - waveBob), s * 0.075);
        _drawMiniSpark(canvas, Offset(s * 0.14, s * 0.24), s * 0.055, amberColor);
      case CoachMood.night:
        // Cozy sleepy curved eyes.
        final leftEye = Path()
          ..moveTo(cx - eyeX - rx * 0.14, eyeY)
          ..quadraticBezierTo(cx - eyeX, eyeY + ry * 0.13, cx - eyeX + rx * 0.14, eyeY);
        final rightEye = Path()
          ..moveTo(cx + eyeX - rx * 0.14, eyeY)
          ..quadraticBezierTo(cx + eyeX, eyeY + ry * 0.13, cx + eyeX + rx * 0.14, eyeY);
        canvas.drawPath(leftEye, inkStroke);
        canvas.drawPath(rightEye, inkStroke);
        final gentleMouth = Path()
          ..moveTo(cx - rx * 0.14, cy + ry * 0.34)
          ..quadraticBezierTo(cx, cy + ry * 0.44, cx + rx * 0.14, cy + ry * 0.34);
        canvas.drawPath(gentleMouth, inkStroke);
        _drawCrescent(canvas, Offset(s * 0.16, s * 0.20), s * 0.075, amberColor);
        _drawMiniSpark(canvas, Offset(s * 0.86, s * 0.18), s * 0.042, amberColor);
      case CoachMood.cheer:
        // Joyful inverted arc ^ ^ eyes + big tongue smile + mini dumbbell!
        final leftEye = Path()
          ..moveTo(cx - eyeX - rx * 0.15, eyeY + ry * 0.08)
          ..quadraticBezierTo(cx - eyeX, eyeY - ry * 0.14, cx - eyeX + rx * 0.15, eyeY + ry * 0.08);
        final rightEye = Path()
          ..moveTo(cx + eyeX - rx * 0.15, eyeY + ry * 0.08)
          ..quadraticBezierTo(cx + eyeX, eyeY - ry * 0.14, cx + eyeX + rx * 0.15, eyeY + ry * 0.08);
        canvas.drawPath(leftEye, inkStroke);
        canvas.drawPath(rightEye, inkStroke);
        drawHappyGrin(withTongue: true, depth: 0.62);
        drawMiniDumbbell(Offset(s * 0.16, s * 0.72), s * 0.12);
        _drawMiniSpark(canvas, Offset(s * 0.15, s * 0.22), s * 0.065, amberColor);
      case CoachMood.rest:
        // Calm relaxed horizontal eyes + gentle 'o' exhale mouth.
        final restEyeL = Path()
          ..moveTo(cx - eyeX - rx * 0.13, eyeY + ry * 0.04)
          ..quadraticBezierTo(cx - eyeX, eyeY + ry * 0.09, cx - eyeX + rx * 0.13, eyeY + ry * 0.04);
        final restEyeR = Path()
          ..moveTo(cx + eyeX - rx * 0.13, eyeY + ry * 0.04)
          ..quadraticBezierTo(cx + eyeX, eyeY + ry * 0.09, cx + eyeX + rx * 0.13, eyeY + ry * 0.04);
        canvas.drawPath(restEyeL, inkStroke);
        canvas.drawPath(restEyeR, inkStroke);
        canvas.drawCircle(
          Offset(cx, cy + ry * 0.36),
          (rx * 0.11).clamp(1.6, 4.0),
          inkStroke,
        );
        // Tiny calm exhale bubble.
        canvas.drawCircle(
          Offset(cx + rx * 0.28, cy + ry * 0.30),
          (s * 0.025).clamp(1.0, 2.2),
          Paint()..color = sageColor.withValues(alpha: 0.65),
        );
        _drawMiniSpark(canvas, Offset(s * 0.15, s * 0.22), s * 0.052, sageColor);
      case CoachMood.ready:
        drawShinyEye(Offset(cx - eyeX, eyeY + ry * 0.02), eyeW, eyeH * 0.96);
        drawShinyEye(Offset(cx + eyeX, eyeY + ry * 0.02), eyeW, eyeH * 0.96);
        // Cute determined little eyebrows.
        canvas.drawLine(
          Offset(cx - eyeX - rx * 0.14, eyeY - ry * 0.22),
          Offset(cx - eyeX + rx * 0.12, eyeY - ry * 0.14),
          inkStroke,
        );
        canvas.drawLine(
          Offset(cx + eyeX + rx * 0.14, eyeY - ry * 0.22),
          Offset(cx + eyeX - rx * 0.12, eyeY - ry * 0.14),
          inkStroke,
        );
        final smirk = Path()
          ..moveTo(cx - rx * 0.18, cy + ry * 0.34)
          ..quadraticBezierTo(cx + rx * 0.05, cy + ry * 0.48, cx + rx * 0.22, cy + ry * 0.30);
        canvas.drawPath(smirk, inkStroke);
        drawPaw(Offset(cx + rx * 0.90, cy + ry * 0.56), s * 0.070);
      case CoachMood.proud:
        drawShinyEye(Offset(cx - eyeX, eyeY), eyeW * 1.04, eyeH * 1.04);
        drawShinyEye(Offset(cx + eyeX, eyeY), eyeW * 1.04, eyeH * 1.04);
        drawHappyGrin(withTongue: true, depth: 0.60);
        _drawMiniSpark(canvas, Offset(s * 0.13, s * 0.21), s * 0.072, amberColor);
        _drawMiniSpark(canvas, Offset(s * 0.87, s * 0.78), s * 0.054, sageColor);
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
      oldDelegate.bodyColor != bodyColor ||
      oldDelegate.isDark != isDark;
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
