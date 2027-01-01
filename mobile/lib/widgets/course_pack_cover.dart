import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/course_pack.dart';
import '../services/account_preferences.dart';
import '../services/api_client.dart';
import 'atlas_tile.dart';

/// An instant, equipment-specific cover, replaced in place when the server
/// finishes the photograph. Artwork is decorative and never intercepts taps.
class CoursePackCover extends StatefulWidget {
  const CoursePackCover({super.key, required this.pack, this.apiClient});

  final WorkoutCoursePack pack;
  final ApiClient? apiClient;

  @override
  State<CoursePackCover> createState() => _CoursePackCoverState();
}

class _CoursePackCoverState extends State<CoursePackCover> {
  Future<Uint8List?>? _photo;
  late int _epoch;
  int? _revision;
  late String _source;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final pack = widget.pack;
    _epoch = AccountPreferences.currentEpoch;
    _revision = widget.apiClient?.courseCoverRevision;
    _source = ApiClient.coverSource(pack);
    _photo = pack.isBuiltIn ? null : widget.apiClient?.fetchCourseCover(pack);
  }

  @override
  void didUpdateWidget(covariant CoursePackCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.apiClient != oldWidget.apiClient ||
        _epoch != AccountPreferences.currentEpoch ||
        (!widget.pack.isBuiltIn &&
            _revision != widget.apiClient?.courseCoverRevision) ||
        oldWidget.pack.id != widget.pack.id ||
        oldWidget.pack.isBuiltIn != widget.pack.isBuiltIn ||
        oldWidget.pack.updatedAtMs != widget.pack.updatedAtMs ||
        _source != ApiClient.coverSource(widget.pack)) {
      _load();
    }
  }

  int _artwork(WorkoutCoursePack pack) {
    final scores = List<int>.filled(9, 0);
    var winner = 3;
    for (final exercise in pack.exercises) {
      final slug = exercise.slug;
      final index = switch (slug) {
        _ when exercise.isCardio => 4,
        _ when slug.contains('dumbbell') => 1,
        _ when slug.contains('kettlebell') => 5,
        _ when slug.contains('band_') => 6,
        _ when slug.contains('ball') => 7,
        _
            when slug.contains('cable') ||
                slug.contains('row') ||
                slug.contains('pulldown') =>
          2,
        _ when slug.contains('bench') || slug.contains('chest') => 8,
        _
            when slug.contains('squat') ||
                slug.contains('leg_') ||
                slug.contains('barbell') ||
                slug.contains('deadlift') =>
          0,
        _ => 3,
      };
      scores[index]++;
      if (scores[index] > scores[winner]) winner = index;
    }
    return winner;
  }

  @override
  Widget build(BuildContext context) {
    final template = switch (widget.pack.id) {
      'builtin_full_body' => 0,
      'builtin_chest_push' => 1,
      'builtin_back_shoulders' => 2,
      'builtin_lower_body' => 3,
      _ => null,
    };
    return ExcludeSemantics(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (template != null && widget.pack.isBuiltIn)
            AtlasTile(
              asset: 'assets/today/courses.webp',
              rows: 2,
              columns: 2,
              index: template,
              inset: 1,
            )
          else
            AtlasTile(
              asset: 'assets/today/studio.webp',
              rows: 3,
              columns: 3,
              index: _artwork(widget.pack),
              inset: 2,
            ),
          if (_photo != null)
            FutureBuilder<Uint8List?>(
              key: ValueKey((_epoch, widget.pack.id, _source)),
              future: _photo,
              builder: (context, snapshot) {
                final bytes = snapshot.data;
                if (bytes == null ||
                    _epoch != AccountPreferences.currentEpoch ||
                    AccountPreferences.isTransitioning) {
                  return const SizedBox.shrink();
                }
                return Image.memory(
                  bytes,
                  key: ValueKey('course_photo_${widget.pack.id}'),
                  cacheWidth: 480,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  frameBuilder: (context, child, frame, synchronous) =>
                      synchronous
                      ? child
                      : AnimatedOpacity(
                          opacity: frame == null ? 0 : 1,
                          duration: const Duration(milliseconds: 340),
                          child: child,
                        ),
                );
              },
            ),
        ],
      ),
    );
  }
}
