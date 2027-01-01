import 'dart:math' as math;

/// Finger travel and visual travel are separate. A finger crosses every
/// detent at its calibrated distance. The face lingers around whole steps
/// and yields progressively less beyond the first and last marks.
abstract final class AdjustmentPhysics {
  static double detent(double value, {double step = 1}) {
    final phase = 2 * math.pi * value / step;
    return value - step * .105 * math.sin(phase);
  }

  static double resist(double travel, double limit) =>
      travel * .43 / (1 + travel.abs() * .43 / limit);

  static double scale(
    double value,
    double min,
    double max, {
    double step = 1,
    double overshoot = 1.6,
  }) {
    if (value < min) return min + resist(value - min, overshoot);
    if (value > max) return max + resist(value - max, overshoot);
    return detent(value, step: step);
  }
}
