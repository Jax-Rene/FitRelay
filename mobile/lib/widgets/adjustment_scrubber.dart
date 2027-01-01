import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'adjustment_physics.dart';

/// A short horizontal scrub crosses calibrated notches. Keep the value
/// selected on release, with a small elastic return of the visible surface.
class AdjustmentScrubber extends StatefulWidget {
  const AdjustmentScrubber({
    super.key,
    required this.onStep,
    required this.onTap,
    required this.child,
  });

  /// Return false when the value is already at its limit.
  final bool Function(int direction)? onStep;
  final VoidCallback? onTap;
  final Widget child;

  @override
  State<AdjustmentScrubber> createState() => _AdjustmentScrubberState();
}

class _AdjustmentScrubberState extends State<AdjustmentScrubber> {
  static const _distance = 24.0;
  double _remaining = 0;
  bool _dragging = false;

  void _update(DragUpdateDetails event) {
    final step = widget.onStep;
    if (step == null) return;
    _remaining += event.delta.dx;
    var stepped = false;
    while (_remaining.abs() >= _distance * .62) {
      final dir = _remaining > 0 ? 1 : -1;
      if (!step(dir)) {
        _remaining = AdjustmentPhysics.resist(_remaining, _distance * .58);
        break;
      }
      stepped = true;
      _remaining -= dir * _distance;
    }
    if (stepped) HapticFeedback.selectionClick();
    setState(() => _dragging = true);
  }

  void _settle() {
    if (!_dragging) return;
    setState(() {
      _remaining = 0;
      _dragging = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.onStep != null;
    final reduced = MediaQuery.disableAnimationsOf(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: widget.onTap,
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragUpdate: active ? _update : null,
      onHorizontalDragEnd: active ? (_) => _settle() : null,
      onHorizontalDragCancel: active ? _settle : null,
      child: TweenAnimationBuilder<double>(
        tween: Tween(
          end: reduced
              ? 0
              : AdjustmentPhysics.detent(_remaining, step: _distance) * .38,
        ),
        duration: reduced
            ? Duration.zero
            : Duration(milliseconds: _dragging ? 38 : 230),
        curve: _dragging ? Curves.easeOut : Curves.easeOutBack,
        builder: (context, x, child) =>
            Transform.translate(offset: Offset(x, 0), child: child),
        child: widget.child,
      ),
    );
  }
}
