import 'exercise_catalog.dart';

class ExercisePreferences {
  const ExercisePreferences({
    this.dislikedSlugs = const {},
    this.pinnedFrequentSlugs = const {},
    this.unmarkedFrequentSlugs = const {},
    this.manualChoiceCounts = const {},
    this.completedWorkoutCounts = const {},
  });

  final Set<String> dislikedSlugs;
  final Set<String> pinnedFrequentSlugs;
  final Set<String> unmarkedFrequentSlugs;
  final Map<String, int> manualChoiceCounts;
  final Map<String, int> completedWorkoutCounts;

  int _countFor(String slug) =>
      (completedWorkoutCounts[slug] ?? 0) + (manualChoiceCounts[slug] ?? 0);

  int usageCount(String slug) {
    final alias = alternateExerciseSlug(slug);
    return _countFor(slug) + (alias == null ? 0 : _countFor(alias));
  }

  bool isDisliked(String slug) => containsExerciseSlug(dislikedSlugs, slug);

  bool isFrequent(String slug) =>
      !isDisliked(slug) &&
      (containsExerciseSlug(pinnedFrequentSlugs, slug) ||
          (usageCount(slug) > 0 &&
              !containsExerciseSlug(unmarkedFrequentSlugs, slug)));

  int frequentRank(String slug) =>
      (containsExerciseSlug(pinnedFrequentSlugs, slug) ? 1000 : 0) +
      usageCount(slug);

  Iterable<String> get _frequentCandidates => <String>{
    ...pinnedFrequentSlugs,
    ...manualChoiceCounts.keys,
    ...completedWorkoutCounts.keys,
  }.where(isFrequent);

  List<String> get frequentSlugsOrdered {
    final candidates = _frequentCandidates.toList();
    candidates.sort((a, b) {
      final cmp = frequentRank(b).compareTo(frequentRank(a));
      if (cmp != 0) return cmp;
      return a.compareTo(b);
    });
    return candidates;
  }

  Set<String> get frequentSlugs => frequentSlugsOrdered.toSet();

  // The profile opens a filtered catalog. Only count entries it can display.
  int _libraryCount(Iterable<String> slugs) => slugs
      .map(catalogSlugForExercise)
      .where((slug) => catalogEntryForSlug(slug) != null)
      .toSet()
      .length;

  int get frequentCount => _libraryCount(_frequentCandidates);

  int get dislikedCount => _libraryCount(dislikedSlugs);

  ExercisePreferences copyWith({
    Set<String>? dislikedSlugs,
    Set<String>? pinnedFrequentSlugs,
    Set<String>? unmarkedFrequentSlugs,
    Map<String, int>? manualChoiceCounts,
    Map<String, int>? completedWorkoutCounts,
  }) => ExercisePreferences(
    dislikedSlugs: dislikedSlugs ?? this.dislikedSlugs,
    pinnedFrequentSlugs: pinnedFrequentSlugs ?? this.pinnedFrequentSlugs,
    unmarkedFrequentSlugs: unmarkedFrequentSlugs ?? this.unmarkedFrequentSlugs,
    manualChoiceCounts: manualChoiceCounts ?? this.manualChoiceCounts,
    completedWorkoutCounts:
        completedWorkoutCounts ?? this.completedWorkoutCounts,
  );

  Map<String, dynamic> toJson() => {
    'disliked_slugs': dislikedSlugs.toList()..sort(),
    'pinned_frequent_slugs': pinnedFrequentSlugs.toList()..sort(),
    'unmarked_frequent_slugs': unmarkedFrequentSlugs.toList()..sort(),
    'manual_choice_counts': manualChoiceCounts,
  };

  factory ExercisePreferences.fromJson(
    Map<String, dynamic> json, {
    Map<String, int> completedWorkoutCounts = const {},
  }) {
    Set<String> readSet(String key) {
      final raw = json[key];
      if (raw is! List) return <String>{};
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toSet();
    }

    final rawCounts = json['manual_choice_counts'];
    final manualCounts = <String, int>{};
    if (rawCounts is Map) {
      for (final entry in rawCounts.entries) {
        final slug = entry.key.toString().trim();
        final value = (entry.value as num?)?.toInt() ?? 0;
        if (slug.isNotEmpty && value > 0) {
          manualCounts[slug] = value;
        }
      }
    }

    return ExercisePreferences(
      dislikedSlugs: readSet('disliked_slugs'),
      pinnedFrequentSlugs: readSet('pinned_frequent_slugs'),
      unmarkedFrequentSlugs: readSet('unmarked_frequent_slugs'),
      manualChoiceCounts: manualCounts,
      completedWorkoutCounts: completedWorkoutCounts,
    );
  }
}
