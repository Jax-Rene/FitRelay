import 'dart:math' as math;
import 'dart:ui' show DisplayFeatureType, DisplayFeatureState;

import 'package:flutter/material.dart';

/// A fully open, flexible display can still report a fold line. It does
/// not occlude content. Only reserve space for a hinge or a bent display.
Rect? _crease(MediaQueryData data, {required bool vertical}) {
  for (final feature in data.displayFeatures) {
    final r = feature.bounds;
    if (feature.type != DisplayFeatureType.hinge &&
        feature.type != DisplayFeatureType.fold) {
      continue;
    }
    if (feature.type == DisplayFeatureType.fold &&
        feature.state != DisplayFeatureState.postureHalfOpened &&
        (vertical ? r.width : r.height) == 0) {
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

/// Measure inside the system insets. A spread can share a single canvas
/// while putting controls on either side of a physical hinge.
class TrainingPanels {
  const TrainingPanels._(this.left, this.gap, this.right, this.hinged);
  final double left;
  final double gap;
  final double right;
  final bool hinged;
  double get width => left + gap + right;

  /// Inset the outside edges of a centred spread without moving its hinge.
  TrainingPanels inset(double horizontal) {
    assert(horizontal >= 0 && horizontal < math.min(left, right));
    return TrainingPanels._(left - horizontal, gap, right - horizontal, hinged);
  }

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
    if (width < (largeText ? 820 : 600)) return null;
    final gutter = width >= 960 ? 28.0 : 16.0;
    final inner = math.min(1240.0, width - (width >= 880 ? 48 : 24)) - gutter;
    final left = (inner * .47).clamp(270.0, 540.0);
    return TrainingPanels._(left, gutter, inner - left, false);
  }

  Widget layout(
    BuildContext context, {
    Key? key,
    required Widget first,
    required Widget second,
    CrossAxisAlignment alignment = CrossAxisAlignment.stretch,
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
      crossAxisAlignment: alignment,
      children: [
        pane(left, first),
        SizedBox(width: gap),
        pane(right, second),
      ],
    );
  }
}

/// Constrain the form itself, even in split-screen or a resized desktop window.
class TrainingFormArea extends StatelessWidget {
  const TrainingFormArea({
    super.key,
    required this.child,
    this.maxHeight = double.infinity,
  });
  final Widget child;
  final double maxHeight;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Center(
      child: SizedBox(width: 618, height: maxHeight, child: child),
    ),
  );
}
