import 'dart:math' as math;
import 'dart:ui' show DisplayFeatureType, DisplayFeatureState;

import 'package:flutter/material.dart';

/// Real folding features may be off centre or have zero width. Ignore
/// notches, rounded corners, and a flat horizontal crease on a continuous panel.
Rect? _crease(MediaQueryData data, {required bool vertical}) {
  for (final feature in data.displayFeatures) {
    final r = feature.bounds;
    if (feature.type != DisplayFeatureType.hinge &&
        feature.type != DisplayFeatureType.fold) {
      continue;
    }
    if (vertical &&
        r.height >= data.size.height * .75 &&
        r.left > 0 &&
        r.right < data.size.width) {
      return r;
    }
    if (!vertical &&
        r.width >= data.size.width * .75 &&
        r.top > 0 &&
        r.bottom < data.size.height &&
        (r.height > 0 ||
            feature.state == DisplayFeatureState.postureHalfOpened)) {
      return r;
    }
  }
  return null;
}

/// Keep one continuous viewport for forms, tabletop posture, and folds where
/// one leaf is too narrow. Preserve the element tree when the posture changes.
class TrainingViewport extends StatelessWidget {
  const TrainingViewport({
    super.key,
    required this.child,
    this.singlePane = false,
  });
  final Widget child;
  final bool singlePane;

  @override
  Widget build(BuildContext context) {
    final data = MediaQuery.of(context);
    final size = data.size;
    final seam = _crease(data, vertical: true);
    final fold = _crease(data, vertical: false);
    var region = Offset.zero & size;
    if (seam != null) {
      final left = seam.left - data.padding.left;
      final right = size.width - seam.right - data.padding.right;
      if (singlePane || math.min(left, right) < 310) {
        region = left >= right
            ? Rect.fromLTRB(0, 0, seam.left, size.height)
            : Rect.fromLTRB(seam.right, 0, size.width, size.height);
      }
    }
    if (fold != null) {
      final top = fold.top >= size.height - fold.bottom;
      region = Rect.fromLTRB(
        region.left,
        top ? 0 : fold.bottom,
        region.right,
        top ? fold.top : size.height,
      );
    }
    final adjusted = data.removeDisplayFeatures(region);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        region.left,
        region.top,
        size.width - region.right,
        size.height - region.bottom,
      ),
      child: MediaQuery(
        data: adjusted.copyWith(
          size: region.size,
          displayFeatures: [
            for (final feature in adjusted.displayFeatures)
              if (region.topLeft == Offset.zero) feature,
          ],
        ),
        child: child,
      ),
    );
  }
}

/// Measured before SafeArea, laid out inside it. Keep independent scrolling
/// and all controls off the hinge, even with asymmetric system insets.
class TrainingPanels {
  const TrainingPanels._(this.left, this.gap, this.right, this.hinged);
  final double left;
  final double gap;
  final double right;
  final bool hinged;

  static TrainingPanels? resolve(BuildContext context, double viewportWidth) {
    final data = MediaQuery.of(context);
    final width = viewportWidth - data.padding.horizontal;
    final seam = _crease(data, vertical: true);
    if (seam != null) {
      final left = seam.left - data.padding.left;
      final right = width - left - seam.width;
      if (math.min(left, right) >= 310) {
        return TrainingPanels._(left - 6, seam.width + 12, right - 6, true);
      }
      return null;
    }
    final largeText = data.textScaler.scale(14) > 19;
    if (width < (largeText ? 820 : 660)) return null;
    final gutter = width >= 960 ? 28.0 : 16.0;
    final inner = math.min(1240.0, width - (width >= 880 ? 48 : 24)) - gutter;
    final left = (inner * .47).clamp(304.0, 540.0);
    return TrainingPanels._(left, gutter, inner - left, false);
  }

  Widget layout(
    BuildContext context, {
    Key? key,
    required Widget first,
    required Widget second,
  }) {
    final media = MediaQuery.of(context);
    Widget pane(double width, Widget child) => SizedBox(
      width: width,
      child: MediaQuery(
        data: media.copyWith(
          size: Size(width, media.size.height),
          displayFeatures: const [],
        ),
        child: child,
      ),
    );
    return Row(
      key: key,
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        pane(left, first),
        SizedBox(width: gap),
        pane(right, second),
      ],
    );
  }
}
