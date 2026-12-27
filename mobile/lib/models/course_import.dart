import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'exercise_catalog.dart';
import 'workout_plan.dart';

enum ImportKind {
  strength('计次'),
  hold('计时'),
  cardio('有氧');

  const ImportKind(this.label);
  final String label;
}

// Do not substitute an arbitrary exercise variant on a substring match.
// Ambiguous names remain editable custom movements with their original name.
String _normalized(String name) =>
    name.toLowerCase().replaceAll(RegExp(r'[\s_\-·]'), '');

final _catalogMatches = () {
  final entries = <String, Set<String>>{};
  void add(String name, String slug) {
    if (name.trim().isEmpty) return;
    (entries[_normalized(name)] ??= {}).add(slug);
  }

  for (final e in exerciseCatalog) {
    add(exerciseDisplayNameForEntry(e), e.slug);
    add(e.name, e.slug);
    add(e.slug, e.slug);
    for (final alt in exerciseSearchAliasesForSlug(e.slug)) {
      add(alt, e.slug);
    }
  }
  return {
    for (final e in entries.entries)
      if (e.value.length == 1) e.key: e.value.single,
    for (final e in exerciseNames.entries) _normalized(e.value): e.key,
    for (final e in curatedExerciseCatalog)
      _normalized(exerciseDisplayNameForEntry(e)): e.slug,
    '跑步机跑步': 'ex_run_equipment',
    '跑步机': 'ex_run_equipment',
    '固定单车': 'ex_stationary_bike_run_v_3',
    '单车': 'ex_stationary_bike_run_v_3',
    '动感单车': 'ex_stationary_bike_run_v_3',
    '俯卧撑': 'push_up',
  };
}();

String? matchImportedExercise(String name, ImportKind kind) {
  final slug = _catalogMatches[_normalized(name)];
  if (slug == null || (kind == ImportKind.cardio) != isCardioExercise(slug)) {
    return null;
  }
  return slug;
}

/// A transient editable transcription. Missing values stay absent in the
/// review; starting a workout or updating usage is never part of recognition.
class ImportMovement {
  const ImportMovement({
    required this.name,
    required this.kind,
    required this.muscle,
    this.slug,
    this.sets = 0,
    this.repsMin = 0,
    this.repsMax = 0,
    this.seconds = 0,
    this.loadKg,
    this.restSeconds,
    this.note = '',
  });
  final String name;
  final ImportKind kind;
  final String muscle;
  final String? slug;
  final int sets;
  final int repsMin;
  final int repsMax;
  final int seconds;
  final double? loadKg;
  final int? restSeconds;
  final String note;

  bool get timed => kind != ImportKind.strength;
  String get displayName =>
      slug == null ? name : exerciseDisplayName(slug!, fallbackName: name);

  factory ImportMovement.fromJson(Map<String, dynamic> data) {
    int n(String key) => (data[key] as num?)?.toInt() ?? 0;
    final name = (data['name'] as String).trim();
    final seconds = n('duration_seconds');
    final kind = ImportKind.values.byName(data['kind'] as String);
    final slug = matchImportedExercise(name, kind);
    final inputMuscle = data['muscle'] as String?;
    final muscle = kind == ImportKind.cardio
        ? '有氧'
        : slug != null
        ? muscleForExercise(slug)
        : exerciseMuscleOrder.contains(inputMuscle) && inputMuscle != '有氧'
        ? inputMuscle!
        : '全身';
    final load = (data['load_kg'] as num?)?.toDouble();
    final rest = (data['rest_seconds'] as num?)?.toInt();
    final reps = n('reps_min');
    final max = n('reps_max');
    return ImportMovement(
      name: name,
      slug: slug,
      kind: kind,
      muscle: muscle,
      sets: n('sets'),
      repsMin: reps == 0 ? max : reps,
      repsMax: max == 0 ? reps : max,
      seconds: seconds,
      loadKg: kind != ImportKind.cardio && load != null && load >= 0
          ? load
          : null,
      restSeconds: rest != null && rest >= 0 ? rest : null,
      note: (data['note'] as String?)?.trim() ?? '',
    );
  }

  String? get issue {
    if (name.isEmpty || name.runes.length > 80) return '请填写动作名称，最多 80 字';
    if (sets == 0) return '请补充组数';
    if (sets < 1 || sets > 8) return '每项支持 1–8 组，可拆分为多项';
    if (timed && seconds == 0) return '请补充每组时长';
    if (timed && (seconds < 1 || seconds > 10800)) return '每组时长需在 1 秒到 180 分钟内';
    if (!timed && repsMin == 0) return '请补充每组次数';
    if (!timed && (repsMin < 1 || repsMax < repsMin || repsMax > 180)) {
      return '每组支持 1–180 次，请核对次数范围';
    }
    if (timed && (repsMin != 0 || repsMax != 0) || !timed && seconds != 0) {
      return '请核对计时或计次方式';
    }
    if (loadKg != null && (!loadKg!.isFinite || loadKg! < 0 || loadKg! > 500)) {
      return '请核对重量，支持 0–500 kg';
    }
    if (restSeconds != null && (restSeconds! < 0 || restSeconds! > 600)) {
      return '请核对休息时间，支持 0–600 秒';
    }
    return null;
  }

  WorkoutExercise toExercise(int index) {
    if (issue != null) throw StateError(issue!);
    final key = sha256
        .convert(utf8.encode('${kind.name}/${_normalized(name)}'))
        .toString()
        .substring(0, 20);
    final minutes = (seconds / 60).round().clamp(1, 180);
    return WorkoutExercise(
      slug: slug ?? 'custom_$key',
      customMuscle: slug == null ? muscle : null,
      name: displayName,
      itemId: 'item_${index + 1}',
      blockType: kind == ImportKind.cardio ? 'cardio' : 'strength',
      sets: sets,
      repsMin: timed ? minutes : repsMin,
      repsMax: timed ? minutes : repsMax,
      targetDurationSeconds: timed ? seconds : null,
      restSeconds: restSeconds ?? 0,
      loadKg: kind == ImportKind.cardio ? 0 : loadKg ?? 0,
      loadBasis: kind == ImportKind.cardio || loadKg == null
          ? 'explore'
          : 'user_input',
      cue: note,
      cueIsCourseNote: note.trim().isNotEmpty,
    );
  }
}

class ImportDraft {
  ImportDraft(this.name, this.movements);
  String name;
  final List<ImportMovement> movements;
  bool get ready =>
      name.trim().isNotEmpty &&
      name.trim().runes.length <= 60 &&
      movements.isNotEmpty &&
      movements.length <= 20 &&
      movements.every((m) => m.issue == null);
  List<WorkoutExercise> get exercises => [
    for (final (i, m) in movements.indexed) m.toExercise(i),
  ];

  static List<ImportDraft> parse(Map<String, dynamic> payload) {
    final list = payload['packs'];
    if (list is! List || list.isEmpty || list.length > 4) {
      throw const FormatException();
    }
    return list.map((item) {
      final rows = item['exercises'];
      if (rows is! List || rows.isEmpty || rows.length > 20) {
        throw const FormatException();
      }
      return ImportDraft(
        (item['name'] as String).trim(),
        rows
            .map((raw) => ImportMovement.fromJson(raw as Map<String, dynamic>))
            .toList(),
      );
    }).toList();
  }
}
