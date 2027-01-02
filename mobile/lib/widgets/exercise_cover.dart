import 'package:flutter/material.dart';

import '../models/exercise_catalog.dart';
import '../models/workout_plan.dart';
import '../services/cdn_media.dart';
import 'atlas_tile.dart';

/// Catalog and legacy names share the same photograph. An unrecognized custom
/// movement must not inherit a leg press (or any other exercise's pose).
class ExerciseCover extends StatelessWidget {
  const ExerciseCover(
    this.exercise, {
    super.key,
    this.alignment = const Alignment(0, -.4),
  });
  final WorkoutExercise exercise;
  final Alignment alignment;

  Widget _fallbackTile() {
    final code = exercise.slug.codeUnits.fold<int>(
      0,
      (v, c) => (v * 31 + c) & 0xffff,
    );
    final gear = exercise.isCardio
        ? 4
        : switch (exercise.primaryMuscle) {
            '核心' => 3,
            '背部' => 2,
            '胸部' => 8,
            '腿部' => 0,
            _ => [0, 1, 3, 5, 6, 7, 8][code % 7],
          };
    return ClipRect(
      child: Transform.scale(
        scale: 1.05 + code % 23 / 100,
        alignment: Alignment(
          (code % 37) / 18.0 - 1,
          ((code >> 5) % 25) / 12.0 - 1,
        ),
        child: AtlasTile(
          asset: 'assets/today/studio.webp',
          columns: 3,
          rows: 3,
          index: gear,
          inset: 1,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final asset = exerciseCoverAsset(exercise.slug);
    return asset == null
        ? _fallbackTile()
        : ExercisePhoto(asset, alignment: alignment);
  }
}

/// Both resolutions show the same movement, even on the first offline launch.
/// Keep the preview out of the CDN cache so a failed request can be retried.
class ExercisePhoto extends StatelessWidget {
  const ExercisePhoto(
    this.path, {
    super.key,
    this.alignment = Alignment.center,
    this.semanticLabel,
    this.cacheWidth,
  });

  final String path;
  final Alignment alignment;
  final String? semanticLabel;
  final int? cacheWidth;

  String get previewPath {
    assert(path.startsWith('assets/exercise_covers/'));
    return 'assets/cover_previews/${path.split('/').last}';
  }

  @override
  Widget build(BuildContext context) {
    final preview = Image.asset(
      previewPath,
      fit: BoxFit.cover,
      alignment: alignment,
      excludeFromSemantics: true,
      filterQuality: FilterQuality.medium,
    );
    return Image(
      key: ValueKey(path),
      image: exerciseImageProvider(path, cacheWidth: cacheWidth),
      fit: BoxFit.cover,
      alignment: alignment,
      excludeFromSemantics: semanticLabel == null,
      semanticLabel: semanticLabel,
      filterQuality: FilterQuality.medium,
      frameBuilder: (context, child, frame, loaded) =>
          loaded || frame != null ? child : preview,
      errorBuilder: (_, _, _) => semanticLabel == null
          ? preview
          : Semantics(image: true, label: semanticLabel, child: preview),
    );
  }
}
