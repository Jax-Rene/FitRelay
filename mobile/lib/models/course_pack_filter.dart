import 'dart:math' as math;

import 'course_pack.dart';
import 'exercise_catalog.dart';

const double coursePackTwoColumnBreakpoint = 680;
const double coursePackThreeColumnBreakpoint = 1080;
const double coursePackMaxContentWidth = 1200;
const double coursePackLargeTextScaleThreshold = 1.3;

enum CoursePackTypeFilter {
  strength('力量', '含力量动作'),
  cardio('有氧', '含有氧动作'),
  mixed('混合', '力量与有氧均有'),
  timed('计时', '含计时动作');

  const CoursePackTypeFilter(this.label, this.description);

  final String label;
  final String description;
}

/// Returns all unique muscle groups across every exercise in [pack].
/// Uses the full list of movements so full-body and 4th+ muscle groups are never dropped.
Set<String> coursePackMuscles(WorkoutCoursePack pack) {
  final muscles = <String>{};
  for (final exercise in pack.exercises) {
    final muscle = exercise.primaryMuscle.trim();
    if (muscle.isNotEmpty) {
      muscles.add(muscle);
    }
  }
  return muscles;
}

/// Collects available muscle filter options from [packs] in canonical display order.
List<String> availableCoursePackMuscles(
  Iterable<WorkoutCoursePack> packs, {
  String? includeMuscle,
}) {
  final found = <String>{};
  for (final pack in packs) {
    found.addAll(coursePackMuscles(pack));
  }
  final active = includeMuscle?.trim();
  if (active != null && active.isNotEmpty) {
    found.add(active);
  }
  final ordered = <String>[
    for (final muscle in exerciseMuscleOrder)
      if (found.remove(muscle)) muscle,
  ];
  if (found.isNotEmpty) {
    final extras = found.toList()..sort();
    ordered.addAll(extras);
  }
  return ordered;
}

/// Evaluates whether [pack] satisfies the selected training type filter.
bool matchesCoursePackType(WorkoutCoursePack pack, CoursePackTypeFilter type) {
  if (pack.exercises.isEmpty) return false;
  var hasStrength = false;
  var hasCardio = false;
  var hasTimed = false;
  for (final exercise in pack.exercises) {
    if (exercise.isCardio) {
      hasCardio = true;
    } else {
      hasStrength = true;
    }
    if (exercise.isTimed) {
      hasTimed = true;
    }
  }
  return switch (type) {
    CoursePackTypeFilter.strength => hasStrength,
    CoursePackTypeFilter.cardio => hasCardio,
    CoursePackTypeFilter.mixed => hasStrength && hasCardio,
    CoursePackTypeFilter.timed => hasTimed,
  };
}

class CoursePackFilter {
  const CoursePackFilter({this.muscle, this.type});

  static const empty = CoursePackFilter();

  final String? muscle;
  final CoursePackTypeFilter? type;

  bool get isActive => muscle != null || type != null;

  int get activeCount => (muscle != null ? 1 : 0) + (type != null ? 1 : 0);

  CoursePackFilter copyWith({
    String? muscle,
    bool clearMuscle = false,
    CoursePackTypeFilter? type,
    bool clearType = false,
  }) => CoursePackFilter(
    muscle: clearMuscle ? null : (muscle ?? this.muscle),
    type: clearType ? null : (type ?? this.type),
  );

  bool matches(WorkoutCoursePack pack) {
    if (muscle != null && !coursePackMuscles(pack).contains(muscle)) {
      return false;
    }
    if (type != null && !matchesCoursePackType(pack, type!)) {
      return false;
    }
    return true;
  }

  List<WorkoutCoursePack> apply(Iterable<WorkoutCoursePack> packs) {
    if (!isActive) return List<WorkoutCoursePack>.of(packs);
    return [
      for (final pack in packs)
        if (matches(pack)) pack,
    ];
  }

  @override
  bool operator ==(Object other) =>
      other is CoursePackFilter && other.muscle == muscle && other.type == type;

  @override
  int get hashCode => Object.hash(muscle, type);
}

/// Computes adaptive column count for course pack lists across phones,
/// unfolded foldables, and tablets while degrading columns under large fonts.
int resolveCoursePackColumns({
  required double contentWidth,
  required double textScale,
}) {
  if (!contentWidth.isFinite || contentWidth <= 0) return 1;
  final effectiveScale =
      textScale.isFinite && textScale >= coursePackLargeTextScaleThreshold
      ? textScale
      : 1.0;
  final clampedWidth = math.min(contentWidth, coursePackMaxContentWidth);
  final effectiveWidth = clampedWidth / effectiveScale;
  if (effectiveWidth >= coursePackThreeColumnBreakpoint) return 3;
  if (effectiveWidth >= coursePackTwoColumnBreakpoint) return 2;
  return 1;
}
