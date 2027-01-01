import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../widgets/adjustment_physics.dart';

const trainingOrange = Color(0xFFFF6629);

class MinuteRuler extends StatefulWidget {
  const MinuteRuler({
    super.key,
    required this.minutes,
    required this.onBegin,
    required this.onChanged,
    required this.onEnd,
    required this.onAdjust,
  });

  final int minutes;
  final VoidCallback onBegin;
  final ValueChanged<int> onChanged;
  final ValueChanged<bool> onEnd;
  final VoidCallback onAdjust;

  @override
  State<MinuteRuler> createState() => _MinuteRulerState();
}

class _MinuteRulerState extends State<MinuteRuler> {
  double? _position;
  late int _initial;
  late int _selected;
  late double _x;
  late double _raw;

  int _stepped(int steps) =>
      (((widget.minutes / 5).round() + steps) * 5).clamp(10, 180);

  void _step(int steps) {
    if (steps == 0) return widget.onAdjust();
    final next = _stepped(steps);
    if (next == widget.minutes) return;
    widget.onBegin();
    AppHaptics.selection();
    widget.onChanged(next);
    widget.onEnd(false);
  }

  void _end(bool cancel) {
    if (_position == null) return;
    setState(() => _position = null);
    widget.onEnd(cancel);
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      slider: true,
      label: '训练时长',
      value: '${widget.minutes} 分钟',
      increasedValue: widget.minutes < 180 ? '${_stepped(1)} 分钟' : null,
      decreasedValue: widget.minutes > 10 ? '${_stepped(-1)} 分钟' : null,
      onIncrease: widget.minutes < 180 ? () => _step(1) : null,
      onDecrease: widget.minutes > 10 ? () => _step(-1) : null,
      // An accepted horizontal drag can also end when the OS cancels
      // the pointer. Roll back before the recognizer delivers that end.
      child: Listener(
        onPointerCancel: (_) => _end(true),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final unit = math.max(7.0, constraints.maxWidth / 23);
            return GestureDetector(
              key: const ValueKey('home_time_scale'),
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onHorizontalDragStart: (event) {
                _selected = _initial = widget.minutes;
                _x = event.globalPosition.dx;
                _raw = _initial.toDouble();
                setState(() => _position = _initial.toDouble());
                widget.onBegin();
              },
              onHorizontalDragUpdate: (event) {
                final delta = (_x - event.globalPosition.dx) / unit;
                _x = event.globalPosition.dx;
                // Reversing at the stop should take effect immediately.
                if (_raw < 10 && delta > 0) _raw = 10;
                if (_raw > 180 && delta < 0) _raw = 180;
                _raw = (_raw + delta).clamp(-20.0, 210.0);
                final position = AdjustmentPhysics.scale(
                  _raw,
                  10,
                  180,
                  step: 5,
                  overshoot: 4.5,
                );
                setState(() => _position = position);
                final next = (_initial - _raw).abs() < 1.7
                    ? _initial
                    : ((_raw / 5).round() * 5).clamp(10, 180);
                if (next != _selected) {
                  _selected = next;
                  AppHaptics.selection();
                  widget.onChanged(next);
                }
              },
              onHorizontalDragCancel: () => _end(true),
              onHorizontalDragEnd: (_) => _end(false),
              onTapUp: (event) => _step(
                ((event.localPosition.dx - constraints.maxWidth / 2) /
                        (5 * unit))
                    .round(),
              ),
              child: TweenAnimationBuilder<double>(
                duration:
                    _position != null || MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 310),
                curve: Curves.easeOutBack,
                tween: Tween(end: _position ?? widget.minutes.toDouble()),
                builder: (context, value, _) => CustomPaint(
                  size: const Size(double.infinity, 48),
                  painter: _ScalePainter(value, unit),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ScalePainter extends CustomPainter {
  const _ScalePainter(this.minutes, this.unit);

  final double minutes;
  final double unit;

  @override
  void paint(Canvas canvas, Size size) {
    final middle = size.width / 2;
    final pen = Paint()..strokeCap = StrokeCap.round;
    canvas.clipRect(Offset.zero & size);
    for (
      var i = math.max(10, (minutes - middle / unit).floor());
      i <= math.min(180, minutes + middle / unit + 1);
      i++
    ) {
      final x = middle + (i - minutes) * unit;
      final major = i % 5 == 0;
      final alpha = (math.min(x, size.width - x) / (size.width * .17)).clamp(
        0.0,
        1.0,
      );
      pen
        ..color = Colors.white.withValues(alpha: alpha * (major ? .86 : .45))
        ..strokeWidth = major ? 1.8 : 1.2;
      canvas.drawLine(Offset(x, major ? 8 : 16), Offset(x, 24), pen);
      if (!major) continue;
      final text = TextPainter(
        textDirection: TextDirection.ltr,
        text: TextSpan(
          text: '$i',
          style: TextStyle(
            color: Colors.white.withValues(alpha: alpha * .94),
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      )..layout();
      text.paint(canvas, Offset(x - text.width / 2, 28));
      text.dispose();
    }
    pen
      ..color = trainingOrange
      ..strokeWidth = 3.5;
    canvas.drawLine(Offset(middle, 4), Offset(middle, 25), pen);
  }

  @override
  bool shouldRepaint(_ScalePainter old) =>
      minutes != old.minutes || unit != old.unit;
}
