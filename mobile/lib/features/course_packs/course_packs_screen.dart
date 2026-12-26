import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/course_pack.dart';
import '../../models/set_timer.dart';
import '../../models/exercise_catalog.dart';
import '../../models/exercise_preset.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_record.dart';
import '../../services/account_preferences.dart';
import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/editorial_widgets.dart';
import '../../widgets/interaction_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../plan/plan_screen.dart';
import '../workout/workout_screen.dart';

const _quickPackNames = ['推胸日', '练背日', '腿臀日', '全身力量', '下班快练'];

/// Both quick-start surfaces use the same check before recording usage
/// or creating a workout. The stored template is never changed here.
Future<void> openCoursePackPlan({
  required BuildContext context,
  required WorkoutCoursePack pack,
  required WorkoutPlan plan,
  required FitRelayStore store,
  required ApiClient? apiClient,
  required bool startImmediately,
}) async {
  final epoch = AccountPreferences.currentEpoch;
  if (startImmediately && plan.exercises.isEmpty) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('该课程包暂无动作，无法开始训练')));
    return;
  }
  var start = startImmediately;
  if (start) {
    final conflict = await checkWorkoutStartCardioConflict(plan, store);
    if (!context.mounted ||
        epoch != AccountPreferences.currentEpoch ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    if (conflict != WorkoutStartCardioConflict.none) {
      final edit = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          title: const Text('先调整训练计划'),
          content: Text(workoutStartCardioConflictMessage(conflict)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('知道了'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('去调整计划'),
            ),
          ],
        ),
      );
      if (!context.mounted ||
          edit != true ||
          epoch != AccountPreferences.currentEpoch) {
        return;
      }
      start = false;
    }
  }
  if (start && await offerExistingWorkout(context, store, apiClient)) return;
  if (start == startImmediately &&
      !pack.isBuiltIn &&
      plan.exercises.isNotEmpty) {
    unawaited(store.recordCoursePackUsed(pack.id));
  }
  if (!context.mounted) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => start
          ? WorkoutScreen(plan: plan, store: store, apiClient: apiClient)
          : PlanScreen(plan: plan, store: store, apiClient: apiClient),
    ),
  );
}

Future<WorkoutCoursePack?> showSaveCoursePackSheet(
  BuildContext context, {
  required FitRelayStore store,
  required List<WorkoutExercise> exercises,
  String? suggestedName,
  String? existingPackId,
}) {
  if (exercises.isEmpty) return Future.value(null);
  final sessionEpoch = AccountPreferences.currentEpoch;
  final initialName = suggestCoursePackName(
    planTitle: suggestedName,
    exercises: exercises,
  );
  return showModalBottomSheet<WorkoutCoursePack>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.colors.panel,
    builder: (_) => _SaveCoursePackSheet(
      store: store,
      exercises: exercises,
      initialName: initialName,
      existingPackId: existingPackId,
      sessionEpoch: sessionEpoch,
    ),
  );
}

class _SaveCoursePackSheet extends StatefulWidget {
  const _SaveCoursePackSheet({
    required this.store,
    required this.exercises,
    required this.initialName,
    required this.sessionEpoch,
    this.existingPackId,
  });

  final FitRelayStore store;
  final List<WorkoutExercise> exercises;
  final String initialName;
  final int sessionEpoch;
  final String? existingPackId;

  @override
  State<_SaveCoursePackSheet> createState() => _SaveCoursePackSheetState();
}

class _SaveCoursePackSheetState extends State<_SaveCoursePackSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );
  String? _errorText;
  bool _saving = false;

  bool get _isStaleSession =>
      widget.sessionEpoch != AccountPreferences.currentEpoch;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _validateBeforeSave() {
    if (_saving || _isStaleSession) return false;
    final name = _controller.text.trim();
    if (name.isEmpty) {
      setState(() => _errorText = '请输入课程包名称');
      return false;
    }
    return true;
  }

  Future<void> _save() async {
    if (_saving || _isStaleSession) return;
    final name = _controller.text.trim();
    if (name.isEmpty) {
      setState(() => _errorText = '请输入课程包名称');
      return;
    }
    setState(() => _saving = true);
    final now = DateTime.now().millisecondsSinceEpoch;
    final pack = WorkoutCoursePack(
      id: widget.existingPackId ?? 'pack_$now',
      name: name,
      exercises: [
        for (var i = 0; i < widget.exercises.length; i++)
          widget.exercises[i].copyWith(itemId: 'item_${i + 1}'),
      ],
      createdAtMs: now,
      updatedAtMs: now,
    );
    await widget.store.saveCoursePack(pack);
    if (!mounted || _isStaleSession) return;
    Navigator.pop(context, pack);
  }

  @override
  Widget build(BuildContext context) {
    final exercises = widget.exercises;
    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 16, 22, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '保存为课程包',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: context.colors.text,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${exercises.length} 个动作 · 约 ${estimatePlanMinutes(exercises)} 分钟',
                style: TextStyle(
                  color: context.colors.accent,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                exercises
                    .map(
                      (e) => exerciseDisplayName(e.slug, fallbackName: e.name),
                    )
                    .take(5)
                    .join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.colors.muted, fontSize: 12),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('course_pack_name_input'),
                controller: _controller,
                autofocus: false,
                maxLength: 24,
                decoration: InputDecoration(
                  labelText: '课程包名称',
                  hintText: '例如：周三推胸 / 上班族 30 分钟',
                  errorText: _errorText,
                  suffixIcon: IconButton(
                    tooltip: '清空',
                    onPressed: () {
                      _controller.clear();
                      setState(() => _errorText = null);
                    },
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ),
                onChanged: (_) {
                  if (_errorText != null) {
                    setState(() => _errorText = null);
                  }
                },
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _quickPackNames.map((presetName) {
                  return ActionChip(
                    label: Text(
                      presetName,
                      style: const TextStyle(fontSize: 12),
                    ),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onPressed: () {
                      HapticFeedback.selectionClick();
                      _controller.text = presetName;
                      _controller.selection = TextSelection.fromPosition(
                        TextPosition(offset: presetName.length),
                      );
                      setState(() => _errorText = null);
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 18),
              CompletionFeedbackButton(
                key: const ValueKey('save_course_pack_button'),
                label: '保存课程包',
                onValidate: _validateBeforeSave,
                onPressed: _saving ? null : _save,
                resetAfterComplete: false,
                delayCallbackUntilComplete: true,
                height: 50,
                borderRadius: 8,
                duration: const Duration(milliseconds: 580),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<String?> showRenameCoursePackDialog(
  BuildContext context, {
  required String currentName,
}) => showDialog<String>(
  context: context,
  builder: (_) => _RenameCoursePackDialog(currentName: currentName),
);

class _RenameCoursePackDialog extends StatefulWidget {
  const _RenameCoursePackDialog({required this.currentName});

  final String currentName;

  @override
  State<_RenameCoursePackDialog> createState() =>
      _RenameCoursePackDialogState();
}

class _RenameCoursePackDialogState extends State<_RenameCoursePackDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.currentName,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('重命名课程包'),
    content: TextField(
      controller: _controller,
      autofocus: true,
      maxLength: 24,
      decoration: const InputDecoration(hintText: '输入新名称'),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () {
          final text = _controller.text.trim();
          if (text.isEmpty) return;
          Navigator.pop(context, text);
        },
        child: const Text('保存'),
      ),
    ],
  );
}

class _CreateCoursePackSheet extends StatefulWidget {
  const _CreateCoursePackSheet({
    required this.store,
    required this.presets,
    required this.capabilities,
  });

  final FitRelayStore store;
  final Map<String, ExerciseTrainingPreset> presets;
  final Map<String, ExerciseCapability> capabilities;

  @override
  State<_CreateCoursePackSheet> createState() => _CreateCoursePackSheetState();
}

class _CreateCoursePackSheetState extends State<_CreateCoursePackSheet> {
  final TextEditingController _nameController = TextEditingController();
  final List<WorkoutExercise> _selectedExercises = [];
  String? _errorText;
  bool _saving = false;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _addExercise() async {
    final picked = await Navigator.of(context).push<ExerciseCatalogEntry>(
      MaterialPageRoute(
        builder: (_) =>
            ExerciseLibraryScreen(selectionMode: true, store: widget.store),
      ),
    );
    if (picked == null || !mounted) return;
    final ex = buildExerciseFromCatalog(
      picked,
      preset: widget.presets[picked.slug],
      capability: widget.capabilities[picked.slug],
      itemId: 'item_${_selectedExercises.length + 1}',
    );
    setState(() {
      _selectedExercises.add(ex);
      _errorText = null;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _errorText = '请输入课程包名称');
      return;
    }
    if (_selectedExercises.isEmpty) {
      setState(() => _errorText = '请至少添加一个动作');
      return;
    }
    setState(() => _saving = true);
    final now = DateTime.now().millisecondsSinceEpoch;
    final pack = WorkoutCoursePack(
      id: 'pack_$now',
      name: name,
      exercises: [
        for (var i = 0; i < _selectedExercises.length; i++)
          _selectedExercises[i].copyWith(itemId: 'item_${i + 1}'),
      ],
      createdAtMs: now,
      updatedAtMs: now,
    );
    await widget.store.saveCoursePack(pack);
    if (!mounted) return;
    Navigator.pop(context, pack);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
    child: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 16, 22, 22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '新建课程包',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: context.colors.text,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _nameController,
              maxLength: 24,
              decoration: InputDecoration(
                labelText: '课程包名称',
                hintText: '例如：胸肩组合 / 周末全身',
                errorText: _errorText,
              ),
              onChanged: (_) {
                if (_errorText != null) {
                  setState(() => _errorText = null);
                }
              },
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: _quickPackNames.map((presetName) {
                return ActionChip(
                  label: Text(presetName, style: const TextStyle(fontSize: 12)),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onPressed: () {
                    _nameController.text = presetName;
                    setState(() => _errorText = null);
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '已选动作（${_selectedExercises.length}）',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: context.colors.text,
                  ),
                ),
                TextButton.icon(
                  onPressed: _addExercise,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('添加动作'),
                ),
              ],
            ),
            if (_selectedExercises.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  '从动作库添加动作。计时动作按时长记录，其他动作会带入常用重量和组数。',
                  style: TextStyle(
                    color: context.colors.muted,
                    fontSize: 12.5,
                    height: 1.45,
                  ),
                ),
              )
            else ...[
              Divider(height: 1, color: context.colors.line),
              for (var i = 0; i < _selectedExercises.length; i++) ...[
                if (i > 0) Divider(height: 1, color: context.colors.line),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              exerciseDisplayName(
                                _selectedExercises[i].slug,
                                fallbackName: _selectedExercises[i].name,
                              ),
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: context.colors.text,
                              ),
                            ),
                            Text(
                              formatCoursePackExerciseSummary(
                                _selectedExercises[i],
                              ),
                              style: TextStyle(
                                fontSize: 12,
                                color: context.colors.muted,
                                fontFeatures: AppTextStyles.tabular,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '移除动作',
                        onPressed: () =>
                            setState(() => _selectedExercises.removeAt(i)),
                        icon: Icon(
                          Icons.close_rounded,
                          size: 18,
                          color: context.colors.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              Divider(height: 1, color: context.colors.line),
            ],
            const SizedBox(height: 18),
            FilledButton(
              onPressed: _saving ? null : _save,
              style: FilledButton.styleFrom(
                backgroundColor: context.colors.accent,
                foregroundColor: context.colors.onAccent,
                minimumSize: const Size.fromHeight(50),
              ),
              child: const Text('保存课程包'),
            ),
          ],
        ),
      ),
    ),
  );
}

class CoursePacksScreen extends StatefulWidget {
  const CoursePacksScreen({super.key, this.store, this.apiClient});

  final FitRelayStore? store;
  final ApiClient? apiClient;

  @override
  State<CoursePacksScreen> createState() => _CoursePacksScreenState();
}

class _CoursePacksScreenState extends State<CoursePacksScreen> {
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  List<WorkoutCoursePack> _packs = const [];
  Map<String, ExerciseTrainingPreset> _presets = const {};
  Map<String, ExerciseCapability> _capabilities = const {};
  bool _syncing = false;
  bool _launchingPack = false;
  late final List<WorkoutCoursePack> _starterPacks = buildStarterCoursePacks();

  @override
  void initState() {
    super.initState();
    FitRelayStore.revision.addListener(_load);
    _store.lastSyncSucceeded.addListener(_onSyncChanged);
    unawaited(_load());
    if (_store.hasRemoteSync) {
      unawaited(_syncNow(silent: true));
    }
  }

  @override
  void dispose() {
    FitRelayStore.revision.removeListener(_load);
    _store.lastSyncSucceeded.removeListener(_onSyncChanged);
    super.dispose();
  }

  void _onSyncChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _syncNow({bool silent = false}) async {
    if (!_store.hasRemoteSync || _syncing) return;
    setState(() => _syncing = true);
    final ok = await _store.syncWithRemote();
    if (!mounted) return;
    setState(() => _syncing = false);
    await _load();
    if (!mounted || silent) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(ok ? '已与服务端同步最新课程包与重量记忆' : '暂时无法连接服务端，已保留本地缓存'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _load() async {
    final results = await Future.wait([
      _store.loadCoursePacks(),
      _store.loadExercisePresets(),
      _store.loadCapabilities(),
    ]);
    if (!mounted) return;
    setState(() {
      _packs = results[0] as List<WorkoutCoursePack>;
      _presets = results[1] as Map<String, ExerciseTrainingPreset>;
      _capabilities = results[2] as Map<String, ExerciseCapability>;
    });
  }

  Future<void> _launchPack(
    WorkoutCoursePack pack, {
    required bool startImmediately,
  }) async {
    if (_launchingPack) return;
    _launchingPack = true;
    try {
      HapticFeedback.selectionClick();
      final plan = pack.toWorkoutPlan(
        presets: _presets,
        capabilities: _capabilities,
      );
      final epoch = AccountPreferences.currentEpoch;
      await openCoursePackPlan(
        context: context,
        pack: pack,
        plan: plan,
        store: _store,
        apiClient: widget.apiClient,
        startImmediately: startImmediately,
      );
      if (mounted && epoch == AccountPreferences.currentEpoch) await _load();
    } finally {
      _launchingPack = false;
    }
  }

  Future<void> _openCreatePackSheet() async {
    final created = await showModalBottomSheet<WorkoutCoursePack>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.colors.panel,
      builder: (_) => _CreateCoursePackSheet(
        store: _store,
        presets: _presets,
        capabilities: _capabilities,
      ),
    );
    if (created != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _store.lastMutationSynced
                ? '已创建课程包「${created.name}」并同步云端'
                : '已创建课程包「${created.name}」',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _showPackMenu(WorkoutCoursePack pack) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.colors.panel,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                pack.name,
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: context.colors.text,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                pack.exercisePreview,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.colors.muted, fontSize: 12.5),
              ),
              const SizedBox(height: 12),
              ListTile(
                enabled: pack.exercises.isNotEmpty,
                leading: Icon(Icons.bolt_rounded, color: context.colors.accent),
                title: const Text('直接开练'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: pack.exercises.isEmpty
                    ? null
                    : () {
                        Navigator.pop(sheetContext);
                        unawaited(_launchPack(pack, startImmediately: true));
                      },
              ),
              ListTile(
                leading: Icon(Icons.tune_rounded, color: context.colors.text),
                title: const Text('查看并调整计划'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () {
                  Navigator.pop(sheetContext);
                  unawaited(_launchPack(pack, startImmediately: false));
                },
              ),
              if (pack.isBuiltIn)
                ListTile(
                  leading: Icon(
                    Icons.bookmark_add_outlined,
                    color: context.colors.sage,
                  ),
                  title: const Text('另存为我的课程包'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    final saved = await showSaveCoursePackSheet(
                      context,
                      store: _store,
                      exercises: pack.exercises,
                      suggestedName: pack.name,
                    );
                    if (saved != null && mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('已保存为「${saved.name}」'),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    }
                  },
                )
              else ...[
                ListTile(
                  leading: Icon(
                    Icons.edit_outlined,
                    color: context.colors.sage,
                  ),
                  title: const Text('重命名'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    final nextName = await showRenameCoursePackDialog(
                      context,
                      currentName: pack.name,
                    );
                    if (nextName == null || !mounted) return;
                    await _store.renameCoursePack(pack.id, nextName);
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('已重命名为「$nextName」'),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                ),
                ListTile(
                  leading: Icon(
                    Icons.delete_outline_rounded,
                    color: context.colors.danger,
                  ),
                  title: Text(
                    '删除课程包',
                    style: TextStyle(color: context.colors.danger),
                  ),
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (dialogContext) => AlertDialog(
                        title: Text('删除「${pack.name}」？'),
                        content: const Text('删除后不影响已有训练记录。'),
                        actions: [
                          TextButton(
                            onPressed: () =>
                                Navigator.pop(dialogContext, false),
                            child: const Text('取消'),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(dialogContext, true),
                            child: Text(
                              '删除',
                              style: TextStyle(color: context.colors.danger),
                            ),
                          ),
                        ],
                      ),
                    );
                    if (confirmed != true || !mounted) return;
                    await _store.deleteCoursePack(pack.id);
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('已删除课程包'),
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('课程包'),
        actions: [
          if (_store.hasRemoteSync)
            IconButton(
              tooltip: '同步云端',
              onPressed: _syncing ? null : () => _syncNow(),
              icon: _syncing
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_sync_outlined, size: 21),
            ),
          TextButton(
            onPressed: _openCreatePackSheet,
            child: const Text('新建 +'),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: RefreshIndicator(
          onRefresh: () => _syncNow(),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 32),
            children: [
              if (_store.hasRemoteSync) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      Icon(
                        _store.lastSyncSucceeded.value
                            ? Icons.cloud_done_outlined
                            : Icons.cloud_off_outlined,
                        size: 14,
                        color: _store.lastSyncSucceeded.value
                            ? context.colors.sage
                            : context.colors.muted,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _store.lastSyncSucceeded.value
                              ? '已同步服务端，换机或重装登录同一访问密钥自动恢复'
                              : '当前离线缓存，联网后自动同步至服务端',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: context.colors.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              StaggeredEntrance(
                index: 0,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    EditorialSectionHeader(
                      title: '我的课程包',
                      meta: '${_packs.length} 个',
                    ),
                    const SizedBox(height: 8),
                    Divider(height: 1, color: context.colors.line),
                    if (_packs.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          '还没有自定义课程包。每次练完可在复盘页保存，或点右上角「新建 +」编排常用训练。',
                          style: TextStyle(
                            color: context.colors.muted,
                            fontSize: 13,
                            height: 1.5,
                          ),
                        ),
                      )
                    else
                      for (var i = 0; i < _packs.length; i++) ...[
                        if (i > 0)
                          Divider(height: 1, color: context.colors.line),
                        _CoursePackRow(
                          pack: _packs[i],
                          onTap: () =>
                              _launchPack(_packs[i], startImmediately: false),
                          onStart: _packs[i].exercises.isEmpty
                              ? null
                              : () => _launchPack(
                                  _packs[i],
                                  startImmediately: true,
                                ),
                          onMore: () => _showPackMenu(_packs[i]),
                        ),
                      ],
                    Divider(height: 1, color: context.colors.line),
                  ],
                ),
              ),
              const SizedBox(height: 26),
              StaggeredEntrance(
                index: 1,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const EditorialSectionHeader(title: '常见训练模板', meta: '快速开练'),
                    const SizedBox(height: 8),
                    Divider(height: 1, color: context.colors.line),
                    for (var i = 0; i < _starterPacks.length; i++) ...[
                      if (i > 0) Divider(height: 1, color: context.colors.line),
                      _CoursePackRow(
                        pack: _starterPacks[i],
                        onTap: () => _launchPack(
                          _starterPacks[i],
                          startImmediately: false,
                        ),
                        onStart: _starterPacks[i].exercises.isEmpty
                            ? null
                            : () => _launchPack(
                                _starterPacks[i],
                                startImmediately: true,
                              ),
                        onMore: () => _showPackMenu(_starterPacks[i]),
                      ),
                    ],
                    Divider(height: 1, color: context.colors.line),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CoursePackRow extends StatelessWidget {
  const _CoursePackRow({
    required this.pack,
    required this.onTap,
    required this.onStart,
    required this.onMore,
  });

  final WorkoutCoursePack pack;
  final VoidCallback onTap;
  final VoidCallback? onStart;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final metaParts = [
      '${pack.exercises.length} 个动作',
      if (pack.strengthSets > 0) '${pack.strengthSets} 组',
      if (pack.cardioSeconds > 0) '有氧 ${formatSetDuration(pack.cardioSeconds)}',
      '约 ${pack.estimatedMinutes} 分钟',
      if (!pack.isBuiltIn && pack.usageCount > 0) '已练 ${pack.usageCount} 次',
    ];
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          pack.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w800,
                            color: context.colors.text,
                          ),
                        ),
                      ),
                      if (pack.isBuiltIn) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: context.colors.accentSoft,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '模板',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: context.colors.accent,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Wrap(
                    spacing: 11,
                    runSpacing: 3,
                    children: [
                      for (final part in metaParts)
                        Text(
                          part,
                          style: TextStyle(
                            fontSize: 12,
                            color: context.colors.textSecondary,
                            fontFeatures: AppTextStyles.tabular,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    pack.exercisePreview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: context.colors.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            TactilePress(
              haptic: true,
              child: FilledButton(
                onPressed: onStart,
                style: FilledButton.styleFrom(
                  backgroundColor: context.colors.accent,
                  foregroundColor: context.colors.onAccent,
                  minimumSize: const Size(48, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  tapTargetSize: MaterialTapTargetSize.padded,
                  textStyle: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                child: const Text('开练'),
              ),
            ),
            IconButton(
              tooltip: '更多操作 ${pack.name}',
              onPressed: onMore,
              visualDensity: VisualDensity.standard,
              icon: Icon(
                Icons.more_horiz_rounded,
                size: 20,
                color: context.colors.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Formats compact set/duration/load summary for selected course pack rows.
String formatCoursePackExerciseSummary(WorkoutExercise exercise) {
  final loadSuffix = !exercise.isCardio && exercise.loadKg > 0
      ? ' · ${_fmtPackWeight(exercise.loadKg)} kg'
      : '';
  if (exercise.isTimed) {
    final duration = formatSetDuration(
      exercise.timedSeconds(exercise.initialReps),
    );
    final base = exercise.sets > 1
        ? '${exercise.sets} 组 × $duration'
        : duration;
    return '$base$loadSuffix';
  }
  return '${exercise.sets} 组 × ${exercise.repsLabel}$loadSuffix';
}

String _fmtPackWeight(double value) =>
    value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);
