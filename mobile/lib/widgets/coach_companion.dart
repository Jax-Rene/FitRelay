import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import 'atlas_tile.dart';

/// The coach’s mood determines the pace and gesture of each reaction.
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

/// Kimo plays a short greeting on entry and after the user interacts.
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
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // Frames 0..36 belong to one continuous gesture. The final three are
  // eyelids, so a blink can finish without replaying the arm movement.
  static const _nod = [0, 1, 2, 3, 4, 5, 5, 4, 3, 2, 1, 0];
  static const _blink = [37, 38, 38, 39, 0];
  bool get _quiet =>
      widget.mood == CoachMood.rest || widget.mood == CoachMood.night;
  late final AnimationController _motion = AnimationController(vsync: this)
    ..addStatusListener(_onMotion);
  Timer? _pause;
  int _cycle = 0;
  bool _visible = false;
  bool _foreground = true;
  bool get _active => _visible && _foreground;
  bool get _greeting => _cycle == 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final next = state == AppLifecycleState.resumed;
    if (next == _foreground) return;
    _foreground = next;
    _restart();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next =
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    if (_visible == next) return;
    _visible = next;
    _restart();
  }

  @override
  void didUpdateWidget(covariant CoachCompanionAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mood != widget.mood ||
        oldWidget.triggerKey != widget.triggerKey) {
      _restart();
    }
  }

  void _onMotion(AnimationStatus status) {
    if (!_active || status != AnimationStatus.completed) return;
    _pause?.cancel();
    _pause = Timer(Duration(milliseconds: _quiet ? 700 : 280), () {
      if (!mounted || !_active) return;
      _cycle = (_cycle + 1) % 5;
      _play();
    });
  }

  void _restart() {
    _pause?.cancel();
    _motion.stop();
    _cycle = 0;
    if (_active) _play();
  }

  void _play() {
    _motion.duration = Duration(
      milliseconds: !_greeting
          ? (_quiet ? 3100 : 2320)
          : switch (widget.mood) {
              CoachMood.night || CoachMood.rest => 820,
              CoachMood.ready || CoachMood.cheer => 1160,
              CoachMood.proud => 1340,
              CoachMood.wave => 1542,
            },
    );
    _motion.forward(from: 0);
  }

  int _frame(double t) {
    if (t <= 0 || t >= 1) return 0;
    if (_greeting) {
      return _quiet ? _nod[(t * _nod.length).floor()] : (t * 37).floor();
    }
    // Alternate glances and blinks; keep the ears and paw in sync with
    // the original rendered motion instead of stretching the face.
    final blink = t - (_cycle.isOdd ? .71 : .12);
    if (blink >= 0 && blink < .09) {
      return _blink[(blink / .09 * _blink.length).floor().clamp(0, 4)];
    }
    final nod = t - (_cycle.isOdd ? .13 : .43);
    if (nod >= 0 && nod < .39) {
      return _nod[(nod / .39 * _nod.length).floor().clamp(0, _nod.length - 1)];
    }
    return 0;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pause?.cancel();
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final avatar = Semantics(
      label: widget.semanticLabel,
      button: widget.onTap != null,
      child: RepaintBoundary(
        child: SizedBox.square(
          dimension: widget.size,
          child: AnimatedBuilder(
            animation: _motion,
            builder: (context, _) {
              final t = _active ? _motion.value : 0.0;
              final breath = _greeting
                  ? 0.0
                  : math.pow(math.sin(math.pi * t), 2).toDouble();
              final sign = _cycle.isOdd ? 1 : -1;
              return Transform.translate(
                key: const ValueKey('kimo_breath'),
                offset: Offset(
                  0,
                  -widget.size * breath * (_quiet ? .025 : .053),
                ),
                child: Transform.rotate(
                  angle: breath * sign * (_quiet ? .022 : .056),
                  alignment: Alignment.bottomCenter,
                  child: AtlasTile(
                    asset: 'assets/today/kimo.webp',
                    columns: 8,
                    rows: 5,
                    index: _frame(t),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    if (widget.onTap == null) return avatar;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        HapticFeedback.selectionClick();
        _restart();
        widget.onTap!();
      },
      child: avatar,
    );
  }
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
      child: Padding(padding: padding, child: child),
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
