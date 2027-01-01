import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import 'adjustment_physics.dart';

/// Shared visual preference for exercise library WebP demonstrations:
/// `true` = DARK (invert + hue-rotate 180deg, white melts into OLED black while
/// preserving coral-red muscle highlights), `false` = LCD (light hardware bezel).
abstract final class ExerciseVisualMode {
  static final ValueNotifier<bool> darkMode = ValueNotifier<bool>(true);
}

/// 5x7 LED dot-matrix display for numeric readouts (duration, load, streak,
/// countdown) inspired by hardware instruments (Teenage Engineering / Nothing).
class DotMatrixText extends StatefulWidget {
  const DotMatrixText(
    this.text, {
    super.key,
    this.dotSize = 7.0,
    this.gap = 2.5,
    this.litColor,
    this.unlitColor,
    this.animatePop = true,
  });

  final String text;
  final double dotSize;
  final double gap;
  final Color? litColor;
  final Color? unlitColor;
  final bool animatePop;

  @override
  State<DotMatrixText> createState() => _DotMatrixTextState();
}

class _DotMatrixTextState extends State<DotMatrixText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 190),
  );

  @override
  void didUpdateWidget(covariant DotMatrixText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.animatePop &&
        oldWidget.text != widget.text &&
        !MediaQuery.disableAnimationsOf(context)) {
      _pop.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _pop.dispose();
    super.dispose();
  }

  static const _glyphs = <String, List<String>>{
    '0': ['01110', '10001', '10011', '10101', '11001', '10001', '01110'],
    '1': ['00100', '01100', '00100', '00100', '00100', '00100', '01110'],
    '2': ['01110', '10001', '00001', '00010', '00100', '01000', '11111'],
    '3': ['11110', '00001', '00001', '01110', '00001', '00001', '11110'],
    '4': ['00010', '00110', '01010', '10010', '11111', '00010', '00010'],
    '5': ['11111', '10000', '11110', '00001', '00001', '10001', '01110'],
    '6': ['00110', '01000', '10000', '11110', '10001', '10001', '01110'],
    '7': ['11111', '00001', '00010', '00100', '01000', '01000', '01000'],
    '8': ['01110', '10001', '10001', '01110', '10001', '10001', '01110'],
    '9': ['01110', '10001', '10001', '01111', '00001', '00010', '01100'],
    '.': ['00', '00', '00', '00', '00', '11', '11'],
    ':': ['00', '11', '11', '00', '11', '11', '00'],
    '-': ['0000', '0000', '0000', '1111', '0000', '0000', '0000'],
    ' ': ['00', '00', '00', '00', '00', '00', '00'],
  };

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final lit = widget.litColor ?? c.accent;
    final unlit =
        widget.unlitColor ??
        (c.isDark ? const Color(0xFF1A1A1A) : c.line.withValues(alpha: 0.9));
    final pitch = widget.dotSize + widget.gap;
    final chars = widget.text.split('');
    var cols = 0;
    for (var i = 0; i < chars.length; i++) {
      final g = _glyphs[chars[i]] ?? _glyphs[' ']!;
      cols += g[0].length + (i < chars.length - 1 ? 1 : 0);
    }
    final width = math.max(1.0, cols * pitch - widget.gap);
    final height = math.max(1.0, 7 * pitch - widget.gap);

    return Semantics(
      label: widget.text,
      excludeSemantics: true,
      child: AnimatedBuilder(
        animation: _pop,
        builder: (context, child) {
          final scale = _pop.isAnimating
              ? 1.0 + 0.055 * math.sin(_pop.value * math.pi)
              : 1.0;
          return Transform.scale(scale: scale, child: child);
        },
        child: CustomPaint(
          size: Size(width, height),
          painter: _DotMatrixPainter(
            chars: chars,
            dotSize: widget.dotSize,
            gap: widget.gap,
            litColor: lit,
            unlitColor: unlit,
          ),
        ),
      ),
    );
  }
}

class _DotMatrixPainter extends CustomPainter {
  const _DotMatrixPainter({
    required this.chars,
    required this.dotSize,
    required this.gap,
    required this.litColor,
    required this.unlitColor,
  });

  final List<String> chars;
  final double dotSize;
  final double gap;
  final Color litColor;
  final Color unlitColor;

  @override
  void paint(Canvas canvas, Size size) {
    final pitch = dotSize + gap;
    final radius = dotSize / 2;
    final litPaint = Paint()..color = litColor;
    final unlitPaint = Paint()..color = unlitColor;

    var x0 = 0;
    for (final ch in chars) {
      final g = _DotMatrixTextState._glyphs[ch] ??
          _DotMatrixTextState._glyphs[' ']!;
      for (var r = 0; r < 7; r++) {
        final row = g[r];
        for (var col = 0; col < row.length; col++) {
          final center = Offset(
            (x0 + col) * pitch + radius,
            r * pitch + radius,
          );
          canvas.drawCircle(
            center,
            radius,
            row.codeUnitAt(col) == 49 ? litPaint : unlitPaint,
          );
        }
      }
      x0 += g[0].length + 1;
    }
  }

  @override
  bool shouldRepaint(covariant _DotMatrixPainter old) =>
      old.chars.join() != chars.join() ||
      old.dotSize != dotSize ||
      old.gap != gap ||
      old.litColor != litColor ||
      old.unlitColor != unlitColor;
}

/// Recessed instrument module container with crisp hairline border and subtle
/// top specular highlight.
class InstrumentModule extends StatelessWidget {
  const InstrumentModule({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.radius = 14,
    this.borderColor,
    this.backgroundColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? borderColor;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: backgroundColor ?? c.panel,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: borderColor ?? c.line),
      ),
      child: child,
    );
  }
}

/// Segmented horizontal LED meter bar (e.g., Readiness or Progress).
class InstrumentLedBar extends StatelessWidget {
  const InstrumentLedBar({
    super.key,
    required this.fraction,
    this.segments = 24,
    this.height = 9,
    this.activeColor,
    this.inactiveColor,
  });

  final double fraction;
  final int segments;
  final double height;
  final Color? activeColor;
  final Color? inactiveColor;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final litCount = (fraction.clamp(0.0, 1.0) * segments).round();
    final onColor = activeColor ?? c.text;
    final offColor =
        inactiveColor ?? (c.isDark ? const Color(0xFF1A1A1A) : c.line);

    return Row(
      children: [
        for (var i = 0; i < segments; i++) ...[
          if (i > 0) const SizedBox(width: 2.5),
          Expanded(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              height: height,
              decoration: BoxDecoration(
                color: i < litCount ? onColor : offColor,
                borderRadius: BorderRadius.circular(1.5),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Tactile hardware key button with physical press depth and spring release.
class InstrumentKey extends StatefulWidget {
  const InstrumentKey({
    super.key,
    required this.child,
    this.onTap,
    this.height = 60,
    this.isPrimary = false,
    this.backgroundColor,
    this.foregroundColor,
    this.borderRadius = 14,
    this.padding = const EdgeInsets.symmetric(horizontal: 16),
  });

  final Widget child;
  final VoidCallback? onTap;
  final double height;
  final bool isPrimary;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  @override
  State<InstrumentKey> createState() => _InstrumentKeyState();
}

class _InstrumentKeyState extends State<InstrumentKey> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = widget.onTap != null;
    final bg =
        widget.backgroundColor ??
        (widget.isPrimary
            ? c.accent
            : (c.isDark ? const Color(0xFF222222) : c.panelSoft));
    final fg =
        widget.foregroundColor ??
        (widget.isPrimary ? c.onAccent : c.text);

    return GestureDetector(
      onTapDown: enabled
          ? (_) {
              setState(() => _down = true);
              HapticFeedback.selectionClick();
            }
          : null,
      onTapUp: enabled
          ? (_) {
              setState(() => _down = false);
              widget.onTap?.call();
            }
          : null,
      onTapCancel: enabled ? () => setState(() => _down = false) : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 90),
        curve: Curves.easeOutCubic,
        height: widget.height,
        transform: Matrix4.translationValues(0, _down ? 2.0 : 0.0, 0),
        padding: widget.padding,
        decoration: BoxDecoration(
          color: enabled ? bg : bg.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(widget.borderRadius),
          border: Border.all(
            color: widget.isPrimary
                ? Colors.white.withValues(alpha: 0.14)
                : c.lineStrong.withValues(alpha: 0.65),
          ),
          boxShadow: [
            if (!_down && enabled)
              BoxShadow(
                color: Colors.black.withValues(alpha: c.isDark ? 0.6 : 0.14),
                offset: const Offset(0, 3),
                blurRadius: 0,
              ),
          ],
        ),
        child: DefaultTextStyle.merge(
          style: TextStyle(color: fg, fontWeight: FontWeight.w700),
          child: IconTheme.merge(
            data: IconThemeData(color: fg),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// CNC-machined anodized aluminum rotary weight dial with:
/// - 60-tick calibrated outer bezel with live signal-orange active illumination
/// - Recessed dark machined well
/// - Spinning 72-tooth CNC knurled outer rim
/// - Stationary overhead-lit anisotropic brushed aluminum cap + concentric rings
/// - Rotating milled signal-orange index groove + concave thumb dimple
/// - Center laser-etched hub displaying current step size
class InstrumentRotaryDial extends StatefulWidget {
  const InstrumentRotaryDial({
    super.key,
    required this.stepLabel,
    required this.onStepDelta,
    this.canStep,
    this.size = 188.0,
    this.enabled = true,
  });

  final String stepLabel;

  /// Called with `+1` (clockwise) or `-1` (counter-clockwise) per 18° detent.
  final ValueChanged<int> onStepDelta;
  final bool Function(int direction)? canStep;
  final double size;
  final bool enabled;

  @override
  State<InstrumentRotaryDial> createState() => _InstrumentRotaryDialState();
}

class _InstrumentRotaryDialState extends State<InstrumentRotaryDial> {
  static const _step = 18.0;
  int _ticks = 0;
  double _offset = 0;
  double? _lastAngle;
  bool _dragging = false;

  double? _angle(Offset localPos) {
    final r = localPos - Offset(widget.size / 2, widget.size / 2);
    // Crossing the hub is not a half-turn, even on a fast swipe.
    if (r.distance < widget.size * .14) return null;
    return math.atan2(r.dx, -r.dy) * 180 / math.pi;
  }

  void _onPanStart(DragStartDetails details) {
    if (!widget.enabled) return;
    _dragging = true;
    _offset = 0;
    _lastAngle = _angle(details.localPosition);
  }

  void _onPanUpdate(DragUpdateDetails details) {
    if (!widget.enabled || !_dragging) return;
    final next = _angle(details.localPosition);
    final prev = _lastAngle;
    _lastAngle = next;
    if (prev == null || next == null) return;
    final delta = (next - prev + 540) % 360 - 180;
    if (delta.abs() > 105) return;
    _offset += delta;
    var crossed = false;
    // Hysteresis prevents noise around a notch from changing the load.
    while (_offset.abs() >= _step * .62) {
      final dir = _offset > 0 ? 1 : -1;
      if (!(widget.canStep?.call(dir) ?? true)) {
        _offset = AdjustmentPhysics.resist(_offset, _step * .58);
        break;
      }
      _ticks += dir;
      _offset -= dir * _step;
      widget.onStepDelta(dir);
      crossed = true;
    }
    if (crossed) HapticFeedback.selectionClick();
    setState(() {});
  }

  void _end() {
    if (!_dragging) return;
    _lastAngle = null;
    setState(() {
      _offset = 0;
      _dragging = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      label: '重量旋钮，当前步进 ${widget.stepLabel} 公斤，左右拖动旋转调整',
      // The surrounding workout accepts horizontal swipes and vertical
      // scrolls. Win that gesture arena while the finger is on the dial.
      child: MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(gestureSettings: const DeviceGestureSettings(touchSlop: 4)),
        child: GestureDetector(
          dragStartBehavior: DragStartBehavior.down,
          onPanStart: widget.enabled ? _onPanStart : null,
          onPanUpdate: widget.enabled ? _onPanUpdate : null,
          onPanEnd: widget.enabled ? (_) => _end() : null,
          onPanCancel: widget.enabled ? _end : null,
          behavior: HitTestBehavior.opaque,
          child: SizedBox.square(
            dimension: widget.size,
            child: TweenAnimationBuilder<double>(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : Duration(milliseconds: _dragging ? 45 : 245),
              curve: _dragging ? Curves.easeOut : Curves.easeOutBack,
              tween: Tween(
                end:
                    _ticks * _step +
                    AdjustmentPhysics.detent(_offset, step: _step),
              ),
              builder: (context, angle, child) => CustomPaint(
                painter: _CncRotaryDialPainter(
                  angleDeg: angle,
                  accent: c.accent,
                  isDark: c.isDark,
                ),
                child: child,
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.stepLabel,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: c.isDark
                            ? const Color(0xFFBDBDBD)
                            : const Color(0xFFEDEDED),
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                    Text(
                      'STEP',
                      style: TextStyle(
                        fontSize: 8.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.0,
                        color: c.isDark
                            ? const Color(0xFF666666)
                            : const Color(0xFF999999),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CncRotaryDialPainter extends CustomPainter {
  const _CncRotaryDialPainter({
    required this.angleDeg,
    required this.accent,
    required this.isDark,
  });

  final double angleDeg;
  final Color accent;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outerR = size.shortestSide / 2;
    final angleRad = angleDeg * math.pi / 180;

    // 1. 60-tick calibrated outer bezel with active signal-orange illumination.
    final normDeg = ((angleDeg % 360) + 360) % 360;
    final activeIdx = ((normDeg / 360) * 60).round() % 60;
    for (var i = 0; i < 60; i++) {
      final a = (i / 60) * math.pi * 2;
      final isCard = i % 15 == 0;
      final isBig = i % 5 == 0;
      final dist = math.min((i - activeIdx).abs(), 60 - (i - activeIdx).abs());
      final r1 = outerR * (isCard ? 0.84 : isBig ? 0.87 : 0.90);
      final r2 = outerR * 0.97;
      final p1 = Offset(
        center.dx + math.sin(a) * r1,
        center.dy - math.cos(a) * r1,
      );
      final p2 = Offset(
        center.dx + math.sin(a) * r2,
        center.dy - math.cos(a) * r2,
      );

      final Color tickColor;
      final double tickWidth;
      if (dist == 0) {
        tickColor = accent;
        tickWidth = 2.6;
      } else if (dist <= 2) {
        tickColor = isDark ? const Color(0xFFD8D8D8) : const Color(0xFF444444);
        tickWidth = isBig ? 1.8 : 1.3;
      } else {
        tickColor = isDark
            ? (isCard
                  ? const Color(0xFF8A8A8A)
                  : isBig
                  ? const Color(0xFF4A4A4A)
                  : const Color(0xFF242424))
            : (isCard
                  ? const Color(0xFF666666)
                  : isBig
                  ? const Color(0xFFAAAAAA)
                  : const Color(0xFFD6D2CA));
        tickWidth = isCard ? 2.1 : isBig ? 1.4 : 1.0;
      }
      canvas.drawLine(
        p1,
        p2,
        Paint()
          ..color = tickColor
          ..strokeWidth = tickWidth
          ..strokeCap = StrokeCap.round,
      );
    }

    // 2. Recessed machined well.
    final wellR = outerR * 0.77;
    canvas.drawCircle(
      center,
      wellR,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(0, 0.12),
          colors: isDark
              ? const [Color(0xFF050505), Color(0xFF161616)]
              : const [Color(0xFF1C1A18), Color(0xFF34312D)],
        ).createShader(Rect.fromCircle(center: center, radius: wellR)),
    );

    // 3. Spinning 72-tooth CNC knurled outer rim.
    final knobR = outerR * 0.70;
    canvas.drawCircle(
      center.translate(0, 6),
      knobR,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.65)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
    );
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(angleRad);
    canvas.drawCircle(
      Offset.zero,
      knobR,
      Paint()..color = const Color(0xFF151515),
    );
    final toothPaint = Paint()
      ..color = const Color(0xFF383838)
      ..strokeWidth = 1.6;
    for (var i = 0; i < 72; i++) {
      final a = (i / 72) * math.pi * 2;
      canvas.drawLine(
        Offset(math.cos(a) * (knobR - 4.5), math.sin(a) * (knobR - 4.5)),
        Offset(math.cos(a) * knobR, math.sin(a) * knobR),
        toothPaint,
      );
    }
    canvas.restore();

    // 4. Chamfered metallic bevel ring.
    final bevelR = knobR - 4.5;
    canvas.drawCircle(
      center,
      bevelR,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF525252), Color(0xFF1E1E1E), Color(0xFF0E0E0E)],
        ).createShader(Rect.fromCircle(center: center, radius: bevelR)),
    );

    // 5. Stationary overhead-lit anisotropic brushed aluminum cap.
    final capR = bevelR - 3.5;
    canvas.drawCircle(
      center,
      capR,
      Paint()
        ..shader = const SweepGradient(
          colors: [
            Color(0xFF1D1D1D),
            Color(0xFF3B3B3B),
            Color(0xFF191919),
            Color(0xFF2E2E2E),
            Color(0xFF141414),
            Color(0xFF3A3A3A),
            Color(0xFF1D1D1D),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: capR)),
    );

    // Subtle concentric lathe grooves.
    final lathePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.035)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    for (var r = capR * 0.42; r < capR - 2; r += 3.5) {
      canvas.drawCircle(center, r, lathePaint);
    }

    // 6. Rotating milled signal-orange index groove + concave thumb dimple.
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(angleRad);

    final notchRect = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(0, -capR + 11),
        width: 4.6,
        height: 16.0,
      ),
      const Radius.circular(2.3),
    );
    canvas.drawRRect(
      notchRect,
      Paint()
        ..color = accent.withValues(alpha: 0.55)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    canvas.drawRRect(notchRect, Paint()..color = accent);

    // Concave machined thumb dimple.
    final dimpleCenter = Offset(0, -capR + 33);
    final dimpleR = capR * 0.19;
    canvas.drawCircle(
      dimpleCenter,
      dimpleR,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0.35, 0.35),
          colors: [Color(0xFF2F2F2F), Color(0xFF121212), Color(0xFF070707)],
        ).createShader(Rect.fromCircle(center: dimpleCenter, radius: dimpleR)),
    );
    canvas.drawCircle(
      dimpleCenter,
      dimpleR,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.10)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
    canvas.restore();

    // 7. Center laser-etched hub.
    final hubR = capR * 0.36;
    canvas.drawCircle(
      center,
      hubR,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-0.3, -0.35),
          colors: [Color(0xFF252525), Color(0xFF0E0E0E)],
        ).createShader(Rect.fromCircle(center: center, radius: hubR)),
    );
    canvas.drawCircle(
      center,
      hubR,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.10)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );
  }

  @override
  bool shouldRepaint(covariant _CncRotaryDialPainter old) =>
      old.angleDeg != angleDeg || old.accent != accent || old.isDark != isDark;
}

/// Renders bundled exercise WebP assets in either DARK mode (white background
/// seamlessly inverted into `#000` OLED black while red-orange target muscle
/// highlights stay vividly orange-red via an invert + 180deg hue-rotate matrix)
/// or LCD mode (light hardware viewfinder frame with corner `+` ticks).
class ExerciseMediaFrame extends StatelessWidget {
  const ExerciseMediaFrame({
    super.key,
    required this.child,
    this.overlay,
    this.showModeToggle = false,
    this.showCornerTicks = false,
    this.borderRadius = 12,
    this.padding = EdgeInsets.zero,
  });

  final Widget child;
  final Widget? overlay;
  final bool showModeToggle;
  final bool showCornerTicks;
  final double borderRadius;
  final EdgeInsetsGeometry padding;

  /// Combined CSS `invert(1) hue-rotate(180deg)` 4x5 color matrix:
  /// - Pure white (255,255,255) -> Pure black (0,0,0)
  /// - Neutral grays -> Clean inverted silver/grays
  /// - Red-orange muscle highlight -> Preserved vivid red-orange!
  static const ColorFilter darkInvertHueMatrix = ColorFilter.matrix(<double>[
    0.574, -1.430, -0.144, 0, 255,
    -0.426, -0.430, -0.144, 0, 255,
    -0.426, -1.430, 0.856, 0, 255,
    0, 0, 0, 1, 0,
  ]);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ValueListenableBuilder<bool>(
      valueListenable: ExerciseVisualMode.darkMode,
      builder: (context, isDarkFilter, _) {
        final useDarkOptical = c.isDark && isDarkFilter;
        final stageBg = useDarkOptical
            ? const Color(0xFF000000)
            : const Color(0xFFEAEAE5);
        final stageBorder = useDarkOptical
            ? const Color(0xFF1E1E1E)
            : const Color(0xFF383838);

        final media = useDarkOptical
            ? ColorFiltered(colorFilter: darkInvertHueMatrix, child: child)
            : child;

        return AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: padding,
          decoration: BoxDecoration(
            color: stageBg,
            borderRadius: BorderRadius.circular(borderRadius),
            border: Border.all(color: stageBorder),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              media,
              ?overlay,
              if (showCornerTicks) ...[
                for (final align in const [
                  Alignment.topLeft,
                  Alignment.topRight,
                  Alignment.bottomLeft,
                  Alignment.bottomRight,
                ])
                  Align(
                    alignment: align,
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Text(
                        '+',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: useDarkOptical
                              ? const Color(0xFF444444)
                              : const Color(0xFF8A8A84),
                        ),
                      ),
                    ),
                  ),
              ],
              if (showModeToggle && c.isDark)
                Positioned(
                  top: 6,
                  right: 6,
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: const Color(0xFF141414),
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: const Color(0xFF282828)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _modeChip('DARK', isDarkFilter, () {
                          HapticFeedback.selectionClick();
                          ExerciseVisualMode.darkMode.value = true;
                        }, c.accent),
                        _modeChip('LCD', !isDarkFilter, () {
                          HapticFeedback.selectionClick();
                          ExerciseVisualMode.darkMode.value = false;
                        }, c.accent),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _modeChip(
    String label,
    bool active,
    VoidCallback onTap,
    Color accent,
  ) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: active ? accent : Colors.transparent,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.5,
            color: active ? Colors.black : const Color(0xFF8A8A8A),
          ),
        ),
      ),
    );
  }
}

/// One-shot luminous horizontal biometric scan beam sweeping top-to-bottom.
class InstrumentScanBeam extends StatefulWidget {
  const InstrumentScanBeam({super.key, this.color});

  final Color? color;

  @override
  State<InstrumentScanBeam> createState() => _InstrumentScanBeamState();
}

class _InstrumentScanBeamState extends State<InstrumentScanBeam>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 760),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!MediaQuery.disableAnimationsOf(context) && !_controller.isCompleted) {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.colors.accent;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          if (t <= 0.0 || t >= 1.0) return const SizedBox.shrink();
          final opacity = t < 0.15
              ? t / 0.15
              : t > 0.85
              ? (1.0 - t) / 0.15
              : 1.0;
          return Align(
            alignment: Alignment(0, -1.0 + 2.0 * Curves.easeInOut.transform(t)),
            child: Opacity(
              opacity: opacity.clamp(0.0, 1.0),
              child: Container(
                height: 2,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      color.withValues(alpha: 0),
                      color.withValues(alpha: 0.92),
                      color.withValues(alpha: 0),
                    ],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: color.withValues(alpha: 0.65),
                      blurRadius: 10,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
