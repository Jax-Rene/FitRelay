import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/course_import.dart';
import '../../models/exercise_catalog.dart';
import '../../services/account_preferences.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../exercise_library/exercise_library_screen.dart';

class ImportMovementEditor extends StatefulWidget {
  const ImportMovementEditor({super.key, required this.store, this.movement});
  final FitRelayStore store;
  final ImportMovement? movement;

  @override
  State<ImportMovementEditor> createState() => _ImportMovementEditorState();
}

class _ImportMovementEditorState extends State<ImportMovementEditor> {
  ImportMovement get _initial =>
      widget.movement ??
      const ImportMovement(name: '', kind: ImportKind.strength, muscle: '全身');
  late ImportKind _kind = _initial.kind;
  late String _muscle = _initial.muscle;
  late String? _slug = _initial.slug;
  late final bool _showMissingHint = widget.movement?.issue != null;
  bool _edited = false;
  bool _picking = false;
  bool _submitting = false;
  String? _error;
  late final _name = TextEditingController(text: _initial.name);
  late final _sets = _number(_initial.sets);
  late final _reps = _number(_initial.repsMin);
  late final _upper = _number(
    _initial.repsMax == _initial.repsMin ? 0 : _initial.repsMax,
  );
  late final _minutes = _number(_initial.seconds ~/ 60);
  late final _seconds = _number(_initial.seconds % 60);
  late final _weight = _number(
    _initial.kind == ImportKind.cardio ? null : _initial.loadKg,
    optional: true,
  );
  late final _rest = _number(_initial.restSeconds, optional: true);
  late final _note = TextEditingController(text: _initial.note);

  final _epoch = AccountPreferences.currentEpoch;
  bool get _busy =>
      _picking || _submitting || _epoch != AccountPreferences.currentEpoch;

  int _readInt(TextEditingController field) =>
      int.tryParse(field.text.trim()) ?? 0;

  TextEditingController _number(num? value, {bool optional = false}) =>
      TextEditingController(
        text: value == null || (!optional && value == 0)
            ? ''
            : value.toString().replaceFirst(RegExp(r'\.0$'), ''),
      );

  @override
  void dispose() {
    for (final ctrl in [
      _name,
      _sets,
      _reps,
      _upper,
      _minutes,
      _seconds,
      _weight,
      _rest,
      _note,
    ]) {
      ctrl.dispose();
    }
    super.dispose();
  }

  Future<void> _pick() async {
    if (_busy) return;
    setState(() => _picking = true);
    try {
      final selected = await Navigator.of(context).push<ExerciseCatalogEntry>(
        MaterialPageRoute(
          builder: (_) =>
              ExerciseLibraryScreen(selectionMode: true, store: widget.store),
        ),
      );
      if (!mounted ||
          _epoch != AccountPreferences.currentEpoch ||
          selected == null) {
        return;
      }
      setState(() {
        _name.text = exerciseDisplayNameForEntry(selected);
        _slug = selected.slug;
        if (isCardioExercise(selected.slug)) {
          _kind = ImportKind.cardio;
        } else if (_kind == ImportKind.cardio) {
          _kind = ImportKind.strength;
        }
        _muscle = selected.muscle;
        _edited = true;
        _error = null;
      });
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  (ImportMovement, String?) _buildMovement() {
    final reps = _readInt(_reps);
    final counted = _kind == ImportKind.strength;
    final cardio = _kind == ImportKind.cardio;
    final weight = _weight.text.trim();
    final seconds = _readInt(_seconds);
    final name = _name.text.trim();
    final activeSlug = _slug != null && cardio == isCardioExercise(_slug!)
        ? _slug
        : null;
    final matched = activeSlug ?? matchImportedExercise(name, _kind);
    final next = ImportMovement(
      name: name,
      kind: _kind,
      slug: matched,
      muscle: cardio
          ? '有氧'
          : matched == null
          ? _muscle
          : muscleForExercise(matched),
      sets: _readInt(_sets),
      repsMin: counted ? reps : 0,
      repsMax: counted
          ? (_upper.text.trim().isEmpty ? reps : _readInt(_upper))
          : 0,
      seconds: counted ? 0 : (_readInt(_minutes) * 60 + seconds),
      loadKg: cardio || weight.isEmpty
          ? null
          : double.tryParse(weight.replaceAll(',', '.')) ?? -1,
      restSeconds: _rest.text.trim().isEmpty ? null : _readInt(_rest),
      note: _note.text.trim(),
    );
    final issue = !counted && seconds > 59
        ? '秒数请填 0–59，超过一分钟的部分填在分钟栏'
        : next.issue;
    return (next, issue);
  }

  String? _missingPrompt() {
    if (!_showMissingHint) return null;
    final missing = <String>[];
    if (_name.text.trim().isEmpty) missing.add('动作名称');
    if (_readInt(_sets) == 0) missing.add('组数');
    if (_kind == ImportKind.strength) {
      if (_readInt(_reps) == 0) missing.add('每组次数');
    } else if (_readInt(_minutes) == 0 && _readInt(_seconds) == 0) {
      missing.add('每组时长');
    }
    if (missing.isNotEmpty) return '需补充：${missing.join('、')}';
    return _buildMovement().$2 ?? (_edited ? null : _initial.issue);
  }

  void _submit() {
    if (_busy) return;
    final (next, issue) = _buildMovement();
    if (issue != null) {
      setState(() => _error = issue);
      return;
    }
    setState(() => _submitting = true);
    Navigator.pop(context, next);
  }

  Widget _input(
    TextEditingController ctrl,
    String label, {
    String? hint,
    bool decimal = false,
  }) => TextField(
    controller: ctrl,
    keyboardType: TextInputType.numberWithOptions(decimal: decimal),
    textInputAction: TextInputAction.next,
    onChanged: (_) {
      if (_error != null || _showMissingHint) {
        setState(() {
          _edited = true;
          _error = null;
        });
      } else {
        _edited = true;
      }
    },
    inputFormatters: [
      decimal
          ? FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))
          : FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(decimal ? 8 : 4),
    ],
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      border: const OutlineInputBorder(),
    ),
  );

  Widget _pair(Widget a, Widget b) => LayoutBuilder(
    builder: (context, box) {
      if (box.maxWidth < 300 ||
          MediaQuery.textScalerOf(context).scale(14) > 18) {
        return Column(children: [a, const SizedBox(height: 18), b]);
      }
      return Row(
        children: [
          Expanded(child: a),
          const SizedBox(width: 12),
          Expanded(child: b),
        ],
      );
    },
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: AccountPreferences.epochChanges,
    builder: (context, epoch, _) => epoch == _epoch
        ? _contents(context)
        : Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('登录已变化，请返回重新导入')),
          ),
  );

  Widget _contents(BuildContext context) {
    final c = context.colors;
    final timed = _kind != ImportKind.strength;
    final cardio = _kind == ImportKind.cardio;
    final missingPrompt = _missingPrompt();
    return Scaffold(
      appBar: AppBar(title: Text(widget.movement == null ? '补充动作' : '核对动作')),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                if (missingPrompt != null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: c.panel,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.amber),
                    ),
                    child: Text(
                      missingPrompt,
                      style: TextStyle(
                        color: c.amber,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                TextField(
                  controller: _name,
                  maxLength: 80,
                  onChanged: (_) => setState(() {
                    _slug = null;
                    _edited = true;
                    _error = null;
                  }),
                  decoration: InputDecoration(
                    labelText: '动作名称',
                    counterText: '',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: '从动作库选择',
                      onPressed: _busy ? null : _pick,
                      icon: const Icon(Icons.search_rounded),
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy ? null : _pick,
                    icon: const Icon(Icons.fitness_center_rounded, size: 17),
                    label: Text(
                      _slug == null
                          ? '从动作库选择'
                          : '已匹配 · ${exerciseDisplayName(_slug!, fallbackName: _name.text)}',
                    ),
                  ),
                ),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final type in ImportKind.values)
                      ChoiceChip(
                        label: Text(type.label),
                        selected: type == _kind,
                        onSelected: _busy
                            ? null
                            : (_) {
                                if (type == _kind) return;
                                setState(() {
                                  final nextCardio = type == ImportKind.cardio;
                                  if (_slug != null) {
                                    if (nextCardio !=
                                        isCardioExercise(_slug!)) {
                                      _slug = null;
                                    }
                                  } else {
                                    _slug = matchImportedExercise(
                                      _name.text,
                                      type,
                                    );
                                  }
                                  _kind = type;
                                  if (!nextCardio && _slug != null) {
                                    _muscle = muscleForExercise(_slug!);
                                  } else if (!nextCardio && _muscle == '有氧') {
                                    _muscle = '全身';
                                  }
                                  _edited = true;
                                  _error = null;
                                });
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                _pair(_input(_sets, '组数'), _input(_rest, '休息（秒）', hint: '可不填')),
                const SizedBox(height: 20),
                if (timed)
                  _pair(
                    _input(_minutes, '每组分钟', hint: '0'),
                    _input(_seconds, '另加秒数', hint: '0–59'),
                  )
                else
                  _pair(
                    _input(_reps, '每组次数'),
                    _input(_upper, '最多次数', hint: '固定次数留空'),
                  ),
                if (!cardio) ...[
                  const SizedBox(height: 20),
                  _input(
                    _weight,
                    '重量（kg）',
                    hint: '自重填 0，未记录可留空',
                    decimal: true,
                  ),
                ],
                if (!cardio && _slug == null) ...[
                  const SizedBox(height: 16),
                  Text(
                    '训练部位',
                    style: TextStyle(
                      color: c.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 2,
                    children: [
                      for (final area in exerciseMuscleOrder.where(
                        (e) => e != '有氧',
                      ))
                        ChoiceChip(
                          label: Text(area),
                          selected: area == _muscle,
                          onSelected: _busy
                              ? null
                              : (_) => setState(() {
                                  _muscle = area;
                                  _edited = true;
                                  _error = null;
                                }),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 20),
                TextField(
                  controller: _note,
                  maxLength: 140,
                  minLines: 1,
                  maxLines: 3,
                  textInputAction: TextInputAction.done,
                  onChanged: (_) => setState(() {
                    _edited = true;
                    _error = null;
                  }),
                  decoration: InputDecoration(
                    labelText: '备注（选填）',
                    hintText: '左右各 3 组，每只 12.5 kg',
                    counterText: '',
                    border: const OutlineInputBorder(),
                    suffixIcon: _note.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空备注',
                            onPressed: _busy
                                ? null
                                : () => setState(() {
                                    _note.clear();
                                    _edited = true;
                                    _error = null;
                                  }),
                            icon: const Icon(Icons.close_rounded),
                          ),
                  ),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(_error!, style: TextStyle(color: c.danger)),
                    ),
                  ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  child: const Text('确认动作'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
