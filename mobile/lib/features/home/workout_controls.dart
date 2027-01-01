import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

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
  late double _down;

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
                _down = event.globalPosition.dx;
                setState(() => _position = _initial.toDouble());
                widget.onBegin();
              },
              onHorizontalDragUpdate: (event) {
                final raw = _initial - (event.globalPosition.dx - _down) / unit;
                final position = raw.clamp(10.0, 180.0);
                setState(() => _position = position);
                final next = (_initial - position).abs() < 1.7
                    ? _initial
                    : (position / 5).round() * 5;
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

/// The whole track is tappable. A partial horizontal drag never becomes a tap.
class PullToTrain extends StatefulWidget {
  const PullToTrain({super.key, required this.onStart});
  final VoidCallback? onStart;

  @override
  State<PullToTrain> createState() => _PullToTrainState();
}

class _PullToTrainState extends State<PullToTrain>
    with SingleTickerProviderStateMixin {
  static const _threshold = .78;
  late final AnimationController _pull = AnimationController(vsync: this);
  bool _starting = false;
  bool _cancelled = false;
  bool _moved = false;
  double _down = 0;

  @override
  void dispose() {
    _pull.dispose();
    super.dispose();
  }

  void _release({bool cancelled = false}) {
    if (_starting) return;
    if (!cancelled && _pull.value >= _threshold) {
      _launch();
    } else if (MediaQuery.disableAnimationsOf(context)) {
      _pull.value = 0;
    } else {
      _pull.animateBack(
        0,
        duration: const Duration(milliseconds: 370),
        curve: Curves.easeOutBack,
      );
    }
  }

  Future<void> _launch() async {
    if (_starting || widget.onStart == null) return;
    _starting = true;
    if (_pull.value > 0 && !MediaQuery.disableAnimationsOf(context)) {
      await _pull.animateTo(
        1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOutCubic,
      );
    }
    if (!mounted) return;
    widget.onStart?.call();
    _pull.value = 0;
    _starting = false;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = widget.onStart != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: '开始训练',
      hint: '轻点，或把手柄拉到右侧后松开',
      onTap: enabled ? _launch : null,
      excludeSemantics: true,
      child: Listener(
        onPointerDown: (event) {
          _cancelled = false;
          _moved = false;
          _down = event.position.dx;
        },
        onPointerMove: (event) {
          if ((event.position.dx - _down).abs() > 8) _moved = true;
        },
        onPointerCancel: (_) => _cancelled = true,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final span = math.max(1.0, constraints.maxWidth - 58);
            return GestureDetector(
              key: const ValueKey('home_direct_start'),
              behavior: HitTestBehavior.opaque,
              onTap: enabled
                  ? () {
                      if (!_moved && !_cancelled) _launch();
                    }
                  : null,
              dragStartBehavior: DragStartBehavior.down,
              onHorizontalDragStart: !enabled
                  ? null
                  : (e) {
                      if (_starting) return;
                      _pull.stop();
                      _down = e.globalPosition.dx;
                    },
              onHorizontalDragUpdate: !enabled
                  ? null
                  : (e) {
                      if (_starting) return;
                      final armed = _pull.value >= _threshold;
                      _pull.value = ((e.globalPosition.dx - _down) / span)
                          .clamp(0.0, 1.0);
                      if (armed != (_pull.value >= _threshold)) {
                        AppHaptics.selection();
                      }
                    },
              onHorizontalDragEnd: !enabled
                  ? null
                  : (_) => _release(cancelled: _cancelled),
              onHorizontalDragCancel: () => _release(cancelled: true),
              child: AnimatedBuilder(
                animation: _pull,
                builder: (context, _) {
                  final t = _pull.value;
                  final armed = t >= _threshold;
                  final distance = t * span;
                  final moving = t > .01;
                  final ink = armed ? const Color(0xFF20130D) : c.onText;
                  return ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: ColoredBox(
                      color: armed ? trainingOrange : c.text,
                      child: SizedBox(
                        height: 56,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            if (moving && !armed)
                              Positioned(
                                left: 0,
                                width: distance + 26,
                                top: 0,
                                bottom: 0,
                                child: CustomPaint(painter: _CablePainter(t)),
                              ),
                            Positioned(
                              left: armed ? 4 : distance + 52,
                              right: armed
                                  ? 64
                                  : moving
                                  ? 6
                                  : 52,
                              top: 10,
                              bottom: 10,
                              child: Center(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    !enabled
                                        ? '准备中…'
                                        : armed
                                        ? '松手开练'
                                        : t > .58
                                        ? '快了'
                                        : moving
                                        ? '继续拉'
                                        : '开始训练',
                                    style: TextStyle(
                                      color: ink,
                                      fontSize: moving ? 15 : 17,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: .6,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (!moving)
                              Positioned(
                                right: 18,
                                child: Row(
                                  children: [
                                    for (final alpha in [.3, .6, 1.0])
                                      SizedBox(
                                        width: 10,
                                        child: Icon(
                                          Icons.chevron_right_rounded,
                                          color: ink.withValues(alpha: alpha),
                                          size: 19,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            Positioned(
                              left: 8 + distance,
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(12),
                                  color: armed ? ink : null,
                                  gradient: armed
                                      ? null
                                      : const LinearGradient(
                                          begin: Alignment.topLeft,
                                          end: Alignment.bottomRight,
                                          colors: [
                                            Color(0xFFFF894E),
                                            Color(0xFFFF5010),
                                          ],
                                        ),
                                ),
                                child: const SizedBox(
                                  width: 42,
                                  height: 42,
                                  child: Center(
                                    child: CustomPaint(
                                      size: Size(24, 24),
                                      painter: _GripPainter(),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

class _GripPainter extends CustomPainter {
  const _GripPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(3, 12)
      ..lineTo(6, 12)
      ..lineTo(15, 4)
      ..quadraticBezierTo(19, 2, 19, 6)
      ..lineTo(19, 18)
      ..quadraticBezierTo(19, 22, 15, 20)
      ..lineTo(6, 12);
    canvas.drawPath(
      path,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_GripPainter old) => false;
}

class _CablePainter extends CustomPainter {
  const _CablePainter(this.t);
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          colors: [
            trainingOrange.withValues(alpha: t * .55),
            trainingOrange.withValues(alpha: 0),
          ],
        ).createShader(Offset.zero & size),
    );
    final paint = Paint()
      ..color = trainingOrange
      ..strokeWidth = 2;
    for (final y in [13.0, size.height - 13]) {
      canvas.drawLine(Offset(0, y), Offset(size.width, size.height / 2), paint);
    }
  }

  @override
  bool shouldRepaint(_CablePainter old) => t != old.t;
}
