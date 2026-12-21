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

  int usageCount(String slug) =>
      (completedWorkoutCounts[slug] ?? 0) + (manualChoiceCounts[slug] ?? 0);

  bool isDisliked(String slug) => dislikedSlugs.contains(slug);

  bool isFrequent(String slug) =>
      !isDisliked(slug) &&
      (pinnedFrequentSlugs.contains(slug) ||
          (usageCount(slug) > 0 && !unmarkedFrequentSlugs.contains(slug)));

  List<String> get frequentSlugsOrdered {
    final candidates = <String>{
      ...pinnedFrequentSlugs,
      ...manualChoiceCounts.keys,
      ...completedWorkoutCounts.keys,
    }.where(isFrequent).toList();
    candidates.sort((a, b) {
      final scoreA = (pinnedFrequentSlugs.contains(a) ? 1000 : 0) + usageCount(a);
      final scoreB = (pinnedFrequentSlugs.contains(b) ? 1000 : 0) + usageCount(b);
      final cmp = scoreB.compareTo(scoreA);
      if (cmp != 0) return cmp;
      return a.compareTo(b);
    });
    return candidates;
  }

  Set<String> get frequentSlugs => frequentSlugsOrdered.toSet();

  int get frequentCount => frequentSlugsOrdered.length;

  int get dislikedCount => dislikedSlugs.length;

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
