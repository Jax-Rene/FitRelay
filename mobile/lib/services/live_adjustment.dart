import 'dart:math' as math;

import '../models/workout_plan.dart';
import '../models/workout_record.dart';

/// Ensures every exercise slot has a unique non-empty itemId so live
/// adjustments can remap per-slot state across drops, shifts, and duplicates.
List<WorkoutExercise> ensureUniqueWorkoutItemIds(
  List<WorkoutExercise> exercises,
) {
  final existingIds = <String>{};
  for (final item in exercises) {
    final id = item.itemId?.trim();
    if (id != null && id.isNotEmpty) existingIds.add(id);
  }
  final seen = <String>{};
  final result = <WorkoutExercise>[];
  var counter = 1;
  for (final ex in exercises) {
    final rawId = ex.itemId?.trim();
    if (rawId != null && rawId.isNotEmpty && seen.add(rawId)) {
      result.add(ex);
      continue;
    }
    var candidate = 'slot_$counter';
    while (seen.contains(candidate) || existingIds.contains(candidate)) {
      counter++;
      candidate = 'slot_$counter';
    }
    seen.add(candidate);
    counter++;
    result.add(ex.copyWith(itemId: candidate));
  }
  return result;
}

/// Reconstructs progress for old sessions without per-slot counts. Set indices
/// distinguish repeated instances of the same exercise.
Map<int, int> reconstructLegacyCompletedSets({
  required List<WorkoutExercise> exercises,
  required List<CompletedSetLog> logs,
  required Map<int, int> setIndexByExercise,
  required int currentExerciseIndex,
}) {
  final result = <int, int>{};
  final totalBySlug = <String, int>{};
  for (final log in logs) {
    totalBySlug.update(
      log.exerciseSlug,
      (count) => count + 1,
      ifAbsent: () => 1,
    );
  }
  final slotsBySlug = <String, List<int>>{};
  for (var i = 0; i < exercises.length; i++) {
    slotsBySlug.putIfAbsent(exercises[i].slug, () => []).add(i);
  }

  for (final entry in slotsBySlug.entries) {
    final slug = entry.key;
    final slots = entry.value;
    var remaining = totalBySlug[slug] ?? 0;
    if (remaining <= 0) continue;

    if (slots.length == 1) {
      result[slots.first] = remaining;
      continue;
    }

    // First allocate sets clearly implied by per-slot set indices (> 1).
    for (final idx in slots) {
      if (remaining <= 0) break;
      final safeSets = exercises[idx].sets < 1 ? 1 : exercises[idx].sets;
      final setIdx = setIndexByExercise[idx] ?? 1;
      final impliedDone = (setIdx - 1).clamp(0, safeSets);
      final grant = math.min(impliedDone, remaining);
      if (grant > 0) {
        result[idx] = grant;
        remaining -= grant;
      }
    }

    // Next allocate remaining sets to slots that reached their final set,
    // prioritizing non-current slots first.
    final completionCandidates = <int>[
      for (final idx in slots)
        if (idx != currentExerciseIndex &&
            (setIndexByExercise[idx] ?? 1) >=
                (exercises[idx].sets < 1 ? 1 : exercises[idx].sets))
          idx,
      for (final idx in slots)
        if (idx == currentExerciseIndex &&
            (setIndexByExercise[idx] ?? 1) >=
                (exercises[idx].sets < 1 ? 1 : exercises[idx].sets))
          idx,
    ];
    for (final idx in completionCandidates) {
      if (remaining <= 0) break;
      final safeSets = exercises[idx].sets < 1 ? 1 : exercises[idx].sets;
      final currentDone = result[idx] ?? 0;
      final need = (safeSets - currentDone).clamp(0, remaining);
      if (need > 0) {
        result[idx] = currentDone + need;
        remaining -= need;
      }
    }

    // Finally distribute any leftover logs in slot order up to planned sets.
    for (final idx in slots) {
      if (remaining <= 0) break;
      final safeSets = exercises[idx].sets < 1 ? 1 : exercises[idx].sets;
      final currentDone = result[idx] ?? 0;
      final need = (safeSets - currentDone).clamp(0, remaining);
      if (need > 0) {
        result[idx] = currentDone + need;
        remaining -= need;
      }
    }
  }
  return result;
}

class LiveAdjustmentState {
  const LiveAdjustmentState({
    required this.exercises,
    required this.exerciseIndex,
    required this.setIndexByExercise,
    required this.completedSetsBySlot,
    this.lastLogIndexBySlot = const {},
    required this.loadByExercise,
    required this.repsByExercise,
    required this.restByExercise,
    required this.skippedIndices,
    required this.currentExerciseChanged,
  });

  final List<WorkoutExercise> exercises;
  final int exerciseIndex;
  final Map<int, int> setIndexByExercise;
  final Map<int, int> completedSetsBySlot;
  final Map<int, int> lastLogIndexBySlot;
  final Map<int, double> loadByExercise;
  final Map<int, int> repsByExercise;
  final Map<int, int> restByExercise;
  final Set<int> skippedIndices;
  final bool currentExerciseChanged;
}

final _sequentialItemIdPattern = RegExp(r'^([a-zA-Z_-]*)(\d+)$');

bool _hasSequentialRemoteItemIds(List<WorkoutExercise> exercises) {
  if (exercises.isEmpty) return false;
  String? prefix;
  var matchedCount = 0;
  for (var i = 0; i < exercises.length; i++) {
    final id = exercises[i].itemId?.trim();
    if (id == null || id.isEmpty) continue;
    final match = _sequentialItemIdPattern.firstMatch(id);
    if (match == null) return false;
    final currentPrefix = match.group(1)!;
    final number = int.tryParse(match.group(2)!);
    prefix ??= currentPrefix;
    if (currentPrefix != prefix || number != i + 1) {
      return false;
    }
    matchedCount++;
  }
  return matchedCount > 0;
}

/// Maps each adjusted exercise index to at most one pre-adjustment slot index
/// in [sentExercises] via reference identity, stable itemId, or remote
/// renumbering/omission fallback.
List<int?> matchLiveAdjustmentSlots({
  required List<WorkoutExercise> sentExercises,
  required List<WorkoutExercise> adjustedExercises,
  required Set<int> oldCompletedIndices,
  bool isLocalFallback = false,
}) {
  final newCount = adjustedExercises.length;
  final matchedOldIndex = List<int?>.filled(newCount, null);
  final usedOldIndices = <int>{};

  // Pass 1: exact object reference identity (LocalWorkoutPlanner untouched items).
  for (var newIdx = 0; newIdx < newCount; newIdx++) {
    final newEx = adjustedExercises[newIdx];
    for (var oldIdx = 0; oldIdx < sentExercises.length; oldIdx++) {
      if (usedOldIndices.contains(oldIdx)) continue;
      if (identical(newEx, sentExercises[oldIdx])) {
        matchedOldIndex[newIdx] = oldIdx;
        usedOldIndices.add(oldIdx);
        break;
      }
    }
  }

  // Pass 2: exact stable itemId + same exercise slug.
  final oldIndexByItemId = <String, int>{};
  for (var oldIdx = 0; oldIdx < sentExercises.length; oldIdx++) {
    final id = sentExercises[oldIdx].itemId?.trim();
    if (id != null && id.isNotEmpty && !oldIndexByItemId.containsKey(id)) {
      oldIndexByItemId[id] = oldIdx;
    }
  }
  for (var newIdx = 0; newIdx < newCount; newIdx++) {
    if (matchedOldIndex[newIdx] != null) continue;
    final newEx = adjustedExercises[newIdx];
    final id = newEx.itemId?.trim();
    if (id == null || id.isEmpty) continue;
    final oldIdx = oldIndexByItemId[id];
    if (oldIdx != null &&
        !usedOldIndices.contains(oldIdx) &&
        sentExercises[oldIdx].slug == newEx.slug) {
      matchedOldIndex[newIdx] = oldIdx;
      usedOldIndices.add(oldIdx);
    }
  }

  // Detect sequential remote renumbering after an untouched prefix so
  // unambiguous same-slug slots preserve in-progress state without letting
  // in-place replacements inherit another slot's progress.
  var lastPreservedNewIdx = -1;
  final unmatchedNewBySlug = <String, int>{};
  for (var newIdx = 0; newIdx < newCount; newIdx++) {
    if (matchedOldIndex[newIdx] != null) {
      lastPreservedNewIdx = newIdx;
    } else {
      final slug = adjustedExercises[newIdx].slug;
      unmatchedNewBySlug.update(slug, (count) => count + 1, ifAbsent: () => 1);
    }
  }
  final unmatchedOldBySlug = <String, int>{};
  for (var oldIdx = 0; oldIdx < sentExercises.length; oldIdx++) {
    if (usedOldIndices.contains(oldIdx)) continue;
    final slug = sentExercises[oldIdx].slug;
    unmatchedOldBySlug.update(slug, (count) => count + 1, ifAbsent: () => 1);
  }
  final isRemoteSequentiallyRenumbered =
      !isLocalFallback && _hasSequentialRemoteItemIds(adjustedExercises);

  // Pass 3: fallback by same slug for remote responses that omit or renumber itemIds.
  for (var newIdx = 0; newIdx < newCount; newIdx++) {
    if (matchedOldIndex[newIdx] != null) continue;
    final newEx = adjustedExercises[newIdx];
    final id = newEx.itemId?.trim();
    final hasKnownId =
        id != null && id.isNotEmpty && oldIndexByItemId.containsKey(id);
    final canMatchRenumberedKnownId =
        isRemoteSequentiallyRenumbered &&
        newIdx > lastPreservedNewIdx &&
        (unmatchedOldBySlug[newEx.slug] ?? 0) == 1 &&
        (unmatchedNewBySlug[newEx.slug] ?? 0) == 1;
    for (var oldIdx = 0; oldIdx < sentExercises.length; oldIdx++) {
      if (usedOldIndices.contains(oldIdx)) continue;
      if (sentExercises[oldIdx].slug != newEx.slug) continue;
      if (hasKnownId &&
          !canMatchRenumberedKnownId &&
          (isLocalFallback || !oldCompletedIndices.contains(oldIdx))) {
        continue;
      }
      matchedOldIndex[newIdx] = oldIdx;
      usedOldIndices.add(oldIdx);
      break;
    }
  }

  // Pass 4: in-place replacement (same itemId, different exercise slug).
  for (var newIdx = 0; newIdx < newCount; newIdx++) {
    if (matchedOldIndex[newIdx] != null) continue;
    final newEx = adjustedExercises[newIdx];
    final id = newEx.itemId?.trim();
    if (id == null || id.isEmpty) continue;
    final oldIdx = oldIndexByItemId[id];
    if (oldIdx != null && !usedOldIndices.contains(oldIdx)) {
      matchedOldIndex[newIdx] = oldIdx;
      usedOldIndices.add(oldIdx);
    }
  }

  return matchedOldIndex;
}

/// Returns adjusted exercise indices that exclusively preserve an already
/// completed slot from [sentExercises] with the same exercise slug.
Set<int> matchPreservedCompletedSlots({
  required List<WorkoutExercise> sentExercises,
  required List<WorkoutExercise> adjustedExercises,
  required Set<int> oldCompletedIndices,
  bool isLocalFallback = false,
}) {
  if (oldCompletedIndices.isEmpty ||
      sentExercises.isEmpty ||
      adjustedExercises.isEmpty) {
    return const {};
  }
  final matchedOldIndex = matchLiveAdjustmentSlots(
    sentExercises: sentExercises,
    adjustedExercises: adjustedExercises,
    oldCompletedIndices: oldCompletedIndices,
    isLocalFallback: isLocalFallback,
  );
  final preserved = <int>{};
  for (var newIdx = 0; newIdx < matchedOldIndex.length; newIdx++) {
    final oldIdx = matchedOldIndex[newIdx];
    if (oldIdx != null &&
        oldCompletedIndices.contains(oldIdx) &&
        sentExercises[oldIdx].slug == adjustedExercises[newIdx].slug) {
      preserved.add(newIdx);
    }
  }
  return preserved;
}

/// Reconciles per-slot workout state after a live adjustment by mapping each
/// adjusted exercise back to its pre-adjustment slot via reference identity or
/// unique stable itemId instead of positional indices.
LiveAdjustmentState reconcileLiveAdjustment({
  required List<WorkoutExercise> sentExercises,
  required List<WorkoutExercise> adjustedExercises,
  bool isLocalFallback = false,
  required int oldExerciseIndex,
  required Set<int> oldCompletedIndices,
  required Map<int, int> oldCompletedSetsBySlot,
  Map<int, int> oldLastLogIndexBySlot = const {},
  required Map<int, int> oldSetIndexByExercise,
  required Map<int, double> oldLoadByExercise,
  required Map<int, int> oldRepsByExercise,
  required Map<int, int> oldRestByExercise,
  required Set<int> oldSkippedIndices,
}) {
  assert(adjustedExercises.isNotEmpty);
  final newCount = adjustedExercises.length;
  final matchedOldIndex = matchLiveAdjustmentSlots(
    sentExercises: sentExercises,
    adjustedExercises: adjustedExercises,
    oldCompletedIndices: oldCompletedIndices,
    isLocalFallback: isLocalFallback,
  );

  final nextExercises = <WorkoutExercise>[];
  final nextSetIndexByExercise = <int, int>{};
  final nextCompletedSetsBySlot = <int, int>{};
  final nextLastLogIndexBySlot = <int, int>{};
  final nextLoadByExercise = <int, double>{};
  final nextRepsByExercise = <int, int>{};
  final nextRestByExercise = <int, int>{};
  final nextSkippedIndices = <int>{};
  final nextCompletedIndices = <int>{};

  for (var newIdx = 0; newIdx < newCount; newIdx++) {
    final adjustedEx = adjustedExercises[newIdx];
    final oldIdx = matchedOldIndex[newIdx];
    final oldEx = oldIdx != null ? sentExercises[oldIdx] : null;
    if (oldIdx != null && oldEx != null && oldEx.slug == adjustedEx.slug) {
      if (oldCompletedIndices.contains(oldIdx)) {
        // Never overwrite an already-completed exercise or its recorded state.
        final safeSets = oldEx.sets < 1 ? 1 : oldEx.sets;
        nextExercises.add(oldEx);
        nextSetIndexByExercise[newIdx] =
            (oldSetIndexByExercise[oldIdx] ?? safeSets).clamp(1, safeSets);
        nextCompletedSetsBySlot[newIdx] =
            oldCompletedSetsBySlot[oldIdx] ?? safeSets;
        final lastLogIdx = oldLastLogIndexBySlot[oldIdx];
        if (lastLogIdx != null && lastLogIdx >= 0) {
          nextLastLogIndexBySlot[newIdx] = lastLogIdx;
        }
        nextLoadByExercise[newIdx] = oldLoadByExercise[oldIdx] ?? oldEx.loadKg;
        nextRepsByExercise[newIdx] =
            oldRepsByExercise[oldIdx] ?? oldEx.initialReps;
        nextRestByExercise[newIdx] =
            oldRestByExercise[oldIdx] ?? oldEx.restSeconds;
        if (oldSkippedIndices.contains(oldIdx)) {
          nextSkippedIndices.add(newIdx);
        }
        nextCompletedIndices.add(newIdx);
        continue;
      }

      final safeSets = adjustedEx.sets < 1 ? 1 : adjustedEx.sets;
      nextExercises.add(adjustedEx);

      final doneSets = oldCompletedSetsBySlot[oldIdx] ?? 0;
      final fallbackSetIdx = (doneSets + 1).clamp(1, safeSets);
      nextSetIndexByExercise[newIdx] =
          (oldSetIndexByExercise[oldIdx] ?? fallbackSetIdx).clamp(1, safeSets);
      if (doneSets > 0) {
        nextCompletedSetsBySlot[newIdx] = doneSets;
        final lastLogIdx = oldLastLogIndexBySlot[oldIdx];
        if (lastLogIdx != null && lastLogIdx >= 0) {
          nextLastLogIndexBySlot[newIdx] = lastLogIdx;
        }
      }
      if (doneSets >= safeSets) {
        nextCompletedIndices.add(newIdx);
      }

      final oldLoad = oldLoadByExercise[oldIdx] ?? oldEx.loadKg;
      // Keep the user's live load when remote AI omits suggested_load_kg (0).
      final loadChanged =
          adjustedEx.loadKg != oldEx.loadKg &&
          (adjustedEx.loadKg > 0 || isLocalFallback);
      nextLoadByExercise[newIdx] = loadChanged ? adjustedEx.loadKg : oldLoad;

      final oldReps = oldRepsByExercise[oldIdx] ?? oldEx.initialReps;
      final repsChanged = adjustedEx.initialReps != oldEx.initialReps;
      nextRepsByExercise[newIdx] = repsChanged
          ? adjustedEx.initialReps
          : oldReps;

      final oldRest = oldRestByExercise[oldIdx] ?? oldEx.restSeconds;
      final restChanged = adjustedEx.restSeconds != oldEx.restSeconds;
      nextRestByExercise[newIdx] = restChanged
          ? adjustedEx.restSeconds
          : oldRest;

      if (oldSkippedIndices.contains(oldIdx)) {
        nextSkippedIndices.add(newIdx);
      }
      continue;
    }

    // Newly replaced or inserted exercise: never inherit prior slot volume.
    nextExercises.add(adjustedEx);
    nextSetIndexByExercise[newIdx] = 1;
    nextLoadByExercise[newIdx] = adjustedEx.loadKg;
    nextRepsByExercise[newIdx] = adjustedEx.initialReps;
    nextRestByExercise[newIdx] = adjustedEx.restSeconds;
  }

  // Ensure every exercise keeps a unique stable itemId for subsequent adjustments.
  final normalizedExercises = ensureUniqueWorkoutItemIds(nextExercises);

  final clampedOldIdx = sentExercises.isEmpty
      ? 0
      : oldExerciseIndex.clamp(0, sentExercises.length - 1);
  final oldCurrentNewIdx = matchedOldIndex.indexOf(clampedOldIdx);
  final oldCurrentWasCompleted = oldCompletedIndices.contains(clampedOldIdx);

  int? findFirstUncompleted({
    required bool onlyAfterOldCurrent,
    required bool excludeSkipped,
  }) {
    for (var newIdx = 0; newIdx < newCount; newIdx++) {
      if (nextCompletedIndices.contains(newIdx)) continue;
      if (excludeSkipped && nextSkippedIndices.contains(newIdx)) continue;
      if (onlyAfterOldCurrent) {
        final mappedOld = matchedOldIndex[newIdx];
        if (mappedOld != null && mappedOld <= clampedOldIdx) continue;
      }
      return newIdx;
    }
    return null;
  }

  int nextExerciseIndex;
  if (oldCurrentNewIdx >= 0 &&
      (!nextCompletedIndices.contains(oldCurrentNewIdx) ||
          oldCurrentWasCompleted)) {
    nextExerciseIndex = oldCurrentNewIdx;
  } else {
    nextExerciseIndex =
        findFirstUncompleted(onlyAfterOldCurrent: true, excludeSkipped: true) ??
        findFirstUncompleted(
          onlyAfterOldCurrent: true,
          excludeSkipped: false,
        ) ??
        findFirstUncompleted(
          onlyAfterOldCurrent: false,
          excludeSkipped: true,
        ) ??
        findFirstUncompleted(
          onlyAfterOldCurrent: false,
          excludeSkipped: false,
        ) ??
        (oldCurrentNewIdx >= 0
            ? oldCurrentNewIdx
            : clampedOldIdx.clamp(0, newCount - 1));
  }

  final oldCurrentEx =
      clampedOldIdx >= 0 && clampedOldIdx < sentExercises.length
      ? sentExercises[clampedOldIdx]
      : null;
  final currentExerciseChanged =
      oldCurrentNewIdx != nextExerciseIndex ||
      oldCurrentEx == null ||
      normalizedExercises[nextExerciseIndex].slug != oldCurrentEx.slug;

  return LiveAdjustmentState(
    exercises: normalizedExercises,
    exerciseIndex: nextExerciseIndex,
    setIndexByExercise: nextSetIndexByExercise,
    completedSetsBySlot: nextCompletedSetsBySlot,
    lastLogIndexBySlot: nextLastLogIndexBySlot,
    loadByExercise: nextLoadByExercise,
    repsByExercise: nextRepsByExercise,
    restByExercise: nextRestByExercise,
    skippedIndices: nextSkippedIndices,
    currentExerciseChanged: currentExerciseChanged,
  );
}
