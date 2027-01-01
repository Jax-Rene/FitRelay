import 'package:flutter/material.dart';

import '../models/exercise_catalog.dart';
import '../models/workout_plan.dart';
import '../services/cdn_media.dart';
import 'atlas_tile.dart';

/// Catalog and legacy names share the same photograph. An unrecognized custom
/// movement must not inherit a leg press (or any other exercise's pose).
class ExerciseCover extends StatelessWidget {
  const ExerciseCover(this.exercise, {super.key});
  final WorkoutExercise exercise;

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
    if (asset != null) {
      return Image(
        image: exerciseImageProvider(asset),
        key: ValueKey(asset),
        fit: BoxFit.cover,
        alignment: const Alignment(0, -.4),
        excludeFromSemantics: true,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded || frame != null) return child;
          return _fallbackTile();
        },
        errorBuilder: (_, _, _) => _fallbackTile(),
      );
    }
    return _fallbackTile();
  }
}
