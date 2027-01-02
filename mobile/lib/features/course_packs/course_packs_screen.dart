import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/course_pack.dart';
import '../../models/course_pack_filter.dart';
import '../../models/set_timer.dart';
import '../../models/exercise_catalog.dart';
import '../../models/exercise_preset.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_record.dart';
import '../../services/account_preferences.dart';
import '../../services/api_client.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../programs/program_screen.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/course_pack_cover.dart';
import '../../widgets/editorial_widgets.dart';
import '../../widgets/interaction_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../plan/plan_screen.dart';
import '../workout/workout_screen.dart';
import 'course_import_screen.dart';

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

class _CoverPreview extends StatelessWidget {
  const _CoverPreview(this.exercises);
  final List<WorkoutExercise> exercises;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(12),
    child: SizedBox.square(
      dimension: 68,
      child: CoursePackCover(
        pack: WorkoutCoursePack(
          id: 'preview',
          name: '',
          exercises: exercises,
          createdAtMs: 0,
          updatedAtMs: 0,
        ),
      ),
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
              Row(
                children: [
                  _CoverPreview(exercises),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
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
                                (e) => exerciseDisplayName(
                                  e.slug,
                                  fallbackName: e.name,
                                ),
                              )
                              .take(5)
                              .join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.colors.muted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                widget.store.hasRemoteSync
                    ? '保存后会根据训练内容自动配图，可直接开练。'
                    : '封面会根据训练内容自动搭配。',
                style: TextStyle(fontSize: 12, color: context.colors.muted),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('course_pack_name_input'),
                controller: _controller,
                autofocus: false,
                maxLength: 60,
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
      maxLength: 60,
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
              maxLength: 60,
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
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Row(
                  children: [
                    _CoverPreview(_selectedExercises),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Text(
                        widget.store.hasRemoteSync
                            ? '保存后会根据训练内容自动配图，可直接开练。'
                            : '封面会根据训练内容自动搭配。',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: context.colors.muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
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
  final ScrollController _scrollController = ScrollController();
  List<WorkoutCoursePack> _packs = const [];
  Map<String, ExerciseTrainingPreset> _presets = const {};
  Map<String, ExerciseCapability> _capabilities = const {};
  CoursePackFilter _filter = CoursePackFilter.empty;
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
    _scrollController.dispose();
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

  bool _openingImport = false;

  Future<void> _openImport() async {
    if (_openingImport || AccountPreferences.isTransitioning) return;
    final client = widget.apiClient;
    if (client == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请先连接服务端，再导入课程')));
      return;
    }
    final epoch = AccountPreferences.currentEpoch;
    _openingImport = true;
    var pendingSync = false;
    int? count;
    try {
      count = await Navigator.of(context).push<int>(
        MaterialPageRoute(
          builder: (_) => CourseImportScreen(
            client: client,
            store: _store,
            onPendingSync: () => pendingSync = true,
          ),
        ),
      );
    } finally {
      _openingImport = false;
    }
    if (!mounted ||
        epoch != AccountPreferences.currentEpoch ||
        count == null ||
        count < 1) {
      return;
    }
    _resetFilter();
    await _load();
    if (!mounted || epoch != AccountPreferences.currentEpoch) return;
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已保存 $count 个课程包${pendingSync ? '，部分待同步' : ''}'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Widget _importButton() {
    final c = context.colors;
    return Material(
      color: c.accentSoft,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: c.accentBorder),
      ),
      child: InkWell(
        onTap: _openImport,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            children: [
              Icon(Icons.auto_awesome_rounded, size: 20, color: c.accent),
              const SizedBox(width: 12),
              Expanded(
                child: Wrap(
                  spacing: 10,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'AI 导入',
                      style: TextStyle(
                        color: c.text,
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                    Text(
                      '从截图或文字整理课程',
                      style: TextStyle(color: c.textSecondary, fontSize: 12.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.chevron_right_rounded,
                color: c.textSecondary,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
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
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: context.colors.panel,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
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

  void _resetFilter() {
    if (!_filter.isActive) return;
    HapticFeedback.selectionClick();
    setState(() => _filter = CoursePackFilter.empty);
  }

  Future<void> _pickMuscleFilter(List<WorkoutCoursePack> allPacks) async {
    HapticFeedback.selectionClick();
    final muscles = availableCoursePackMuscles(
      allPacks,
      includeMuscle: _filter.muscle,
    );
    final options = <_FilterOption<String?>>[
      _FilterOption<String?>(
        value: null,
        label: '全部部位',
        count: _filter.copyWith(clearMuscle: true).apply(allPacks).length,
        icon: Icons.apps_rounded,
      ),
      for (final muscle in muscles)
        _FilterOption<String?>(
          value: muscle,
          label: muscle,
          count: _filter.copyWith(muscle: muscle).apply(allPacks).length,
        ),
    ];
    final picked = await showModalBottomSheet<_FilterPickResult<String?>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.colors.panel,
      builder: (_) => _CoursePackFilterSheet<String?>(
        title: '训练部位',
        selectedValue: _filter.muscle,
        options: options,
      ),
    );
    if (picked == null || !mounted) return;
    final nextMuscle = picked.value == _filter.muscle ? null : picked.value;
    setState(() {
      _filter = nextMuscle == null
          ? _filter.copyWith(clearMuscle: true)
          : _filter.copyWith(muscle: nextMuscle);
    });
  }

  Future<void> _pickTypeFilter(List<WorkoutCoursePack> allPacks) async {
    HapticFeedback.selectionClick();
    final options = <_FilterOption<CoursePackTypeFilter?>>[
      _FilterOption<CoursePackTypeFilter?>(
        value: null,
        label: '全部类型',
        subtitle: '显示全部课程包',
        count: _filter.copyWith(clearType: true).apply(allPacks).length,
        icon: Icons.apps_rounded,
      ),
      for (final type in CoursePackTypeFilter.values)
        _FilterOption<CoursePackTypeFilter?>(
          value: type,
          label: type.label,
          subtitle: type.description,
          count: _filter.copyWith(type: type).apply(allPacks).length,
          icon: _iconForPackType(type),
        ),
    ];
    final picked =
        await showModalBottomSheet<_FilterPickResult<CoursePackTypeFilter?>>(
          context: context,
          isScrollControlled: true,
          backgroundColor: context.colors.panel,
          builder: (_) => _CoursePackFilterSheet<CoursePackTypeFilter?>(
            title: '训练类型',
            selectedValue: _filter.type,
            options: options,
          ),
        );
    if (picked == null || !mounted) return;
    final nextType = picked.value == _filter.type ? null : picked.value;
    setState(() {
      _filter = nextType == null
          ? _filter.copyWith(clearType: true)
          : _filter.copyWith(type: nextType);
    });
  }

  IconData _iconForPackType(CoursePackTypeFilter type) => switch (type) {
    CoursePackTypeFilter.strength => Icons.fitness_center_rounded,
    CoursePackTypeFilter.cardio => Icons.directions_run_rounded,
    CoursePackTypeFilter.mixed => Icons.layers_rounded,
    CoursePackTypeFilter.timed => Icons.timer_outlined,
  };

  double _horizontalPaddingForWidth(double width) {
    final base = width < 360 ? 14.0 : 20.0;
    if (width <= coursePackMaxContentWidth) return base;
    return math.max(base, (width - coursePackMaxContentWidth) / 2);
  }

  @override
  Widget build(BuildContext context) {
    final allPacks = <WorkoutCoursePack>[..._packs, ..._starterPacks];
    final visibleMyPacks = _filter.apply(_packs);
    final visibleStarterPacks = _filter.apply(_starterPacks);
    final totalMatched = visibleMyPacks.length + visibleStarterPacks.length;
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;

    final size = MediaQuery.sizeOf(context);
    final panels = TrainingPanels.resolve(context, size.width);
    final split = panels != null && panels.hinged;
    final compact = size.width < 380 || textScale >= 1.3;
    void openPrograms() {
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(builder: (_) => ProgramScreen(store: _store)),
      );
    }

    return Scaffold(
      appBar: AppBar(
        centerTitle: split ? false : null,
        title: const FittedBox(fit: BoxFit.scaleDown, child: Text('课程包')),
        actions: [
          if (compact)
            IconButton(
              tooltip: '专项训练',
              onPressed: openPrograms,
              icon: const Icon(Icons.track_changes),
            ),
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
        child: LayoutBuilder(
          builder: (context, constraints) {
            final contentWidth = split
                ? math.min(panels.left, panels.right)
                : constraints.maxWidth;
            final columns = resolveCoursePackColumns(
              contentWidth: contentWidth,
              textScale: textScale,
            );
            final horizontalPadding = _horizontalPaddingForWidth(contentWidth);
            // A section with one item uses a row even on a multi-column screen.
            final stackedRow = contentWidth < 360 || textScale >= 1.4;

            final fold = split ? panels : null;
            final tools = <Widget>[
              if (!compact)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    Icons.track_changes,
                    color: context.colors.accent,
                  ),
                  title: const Text('专项训练'),
                  subtitle: const Text('分阶段计划 · 间歇跟练 · 成绩复测'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: openPrograms,
                ),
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
                              ? '已同步云端'
                              : '已存本机，联网后自动同步',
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
            ];
            final filterBar = _CoursePackFilterBar(
              filter: _filter,
              matchedCount: totalMatched,
              totalCount: allPacks.length,
              onSelectMuscle: () => _pickMuscleFilter(allPacks),
              onSelectType: () => _pickTypeFilter(allPacks),
              onReset: _resetFilter,
            );
            final mine = StaggeredEntrance(
              index: 0,
              child: _CoursePackSection(
                apiClient: widget.apiClient,
                fold: fold,
                key: const Key('course_pack_my_section'),
                title: '我的课程包',
                meta: _filter.isActive
                    ? '${visibleMyPacks.length} / ${_packs.length} 个'
                    : '${_packs.length} 个',
                packs: visibleMyPacks,
                columns: columns,
                stackedRow: stackedRow,
                emptyMessage: _packs.isEmpty
                    ? '可以导入教练发来的课程截图，也可以从训练复盘中保存。'
                    : '当前筛选下暂无匹配的我的课程包。',
                onTapPack: (pack) => _launchPack(pack, startImmediately: false),
                onStartPack: (pack) =>
                    _launchPack(pack, startImmediately: true),
                onMorePack: _showPackMenu,
              ),
            );
            final templates = StaggeredEntrance(
              index: 1,
              child: _CoursePackSection(
                apiClient: widget.apiClient,
                fold: fold,
                key: const Key('course_pack_starter_section'),
                title: '常见训练模板',
                meta: _filter.isActive
                    ? '${visibleStarterPacks.length} / ${_starterPacks.length} 个'
                    : '快速开练',
                packs: visibleStarterPacks,
                columns: columns,
                stackedRow: stackedRow,
                emptyMessage: '当前筛选下暂无匹配的训练模板。',
                onTapPack: (pack) => _launchPack(pack, startImmediately: false),
                onStartPack: (pack) =>
                    _launchPack(pack, startImmediately: true),
                onMorePack: _showPackMenu,
              ),
            );
            // One collection and one scroll position, including on a device
            // with a physical gap. Actions and cards never straddle that gap.
            Widget inset(Widget child) => Padding(
              padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
              child: child,
            );
            final empty = _filter.isActive && totalMatched == 0;
            final emptyState = _CoursePackEmptyFilterState(
              filter: _filter,
              onReset: _resetFilter,
            );
            return RefreshIndicator(
              onRefresh: () => _syncNow(),
              child: ListView(
                key: const PageStorageKey<String>('course_packs_list'),
                controller: _scrollController,
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.symmetric(
                  horizontal: split ? 0 : horizontalPadding,
                ).add(const EdgeInsets.only(top: 10, bottom: 32)),
                children: [
                  if (fold != null)
                    fold.layout(
                      context,
                      key: const ValueKey('courses_hinge_layout'),
                      first: inset(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [...tools, filterBar],
                        ),
                      ),
                      second: inset(_importButton()),
                      alignment: CrossAxisAlignment.center,
                    )
                  else ...[
                    ...tools,
                    if (contentWidth >= 800 && textScale < 1.3)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: filterBar),
                          const SizedBox(width: 16),
                          SizedBox(width: 292, child: _importButton()),
                        ],
                      )
                    else ...[
                      _importButton(),
                      const SizedBox(height: 12),
                      filterBar,
                    ],
                  ],
                  const SizedBox(height: 16),
                  if (empty)
                    fold == null
                        ? emptyState
                        : fold.layout(
                            context,
                            first: inset(emptyState),
                            second: const SizedBox.shrink(),
                            alignment: CrossAxisAlignment.start,
                          )
                  else ...[
                    mine,
                    const SizedBox(height: 26),
                    templates,
                  ],
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class CourseStartButton extends StatelessWidget {
  const CourseStartButton({
    super.key,
    required this.pack,
    required this.onStart,
  });

  final WorkoutCoursePack pack;
  final VoidCallback? onStart;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // Keep the full tap target even though the visible pill is slimmer.
    // Only saved packs use the solid brand colour in a list of templates.
    final template = pack.isBuiltIn;
    return TactilePress(
      enabled: onStart != null,
      haptic: true,
      pressedScale: .94,
      child: FilledButton(
        onPressed: onStart,
        style: FilledButton.styleFrom(
          backgroundColor: template ? c.panelSoft : c.accent,
          foregroundColor: template ? c.text : c.onAccent,
          shape: const StadiumBorder(),
          side: template ? BorderSide(color: c.lineStrong, width: .8) : null,
          minimumSize: const Size(68, 34),
          padding: const EdgeInsets.fromLTRB(9, 5, 13, 5),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
          textStyle: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            height: 1.15,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.play_arrow_rounded,
              size: MediaQuery.textScalerOf(
                context,
              ).scale(19).clamp(19.0, 28.0),
              color: template && onStart != null ? c.accent : null,
            ),
            const SizedBox(width: 2),
            Text('开练', semanticsLabel: '开练 ${pack.name}'),
          ],
        ),
      ),
    );
  }
}

class _CoursePackRow extends StatelessWidget {
  const _CoursePackRow({
    super.key,
    required this.apiClient,
    required this.pack,
    required this.onTap,
    required this.onStart,
    required this.onMore,
    this.cardLayout = false,
    this.stackedRow = false,
  });

  final WorkoutCoursePack pack;
  final VoidCallback onTap;
  final VoidCallback? onStart;
  final VoidCallback onMore;
  final bool cardLayout;
  final bool stackedRow;
  final ApiClient? apiClient;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final metaParts = [
      '${pack.exercises.length} 个动作',
      if (pack.strengthSets > 0) '${pack.strengthSets} 组',
      if (pack.cardioSeconds > 0) '有氧 ${formatSetDuration(pack.cardioSeconds)}',
      '约 ${pack.estimatedMinutes} 分钟',
      if (!pack.isBuiltIn && pack.usageCount > 0) '已练 ${pack.usageCount} 次',
    ];

    final infoColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          pack.name,
          maxLines: (cardLayout || stackedRow) ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: c.text,
          ),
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
                  color: c.textSecondary,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
          ],
        ),
        if (pack.exercisePreview.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            pack.exercisePreview,
            maxLines: (cardLayout || stackedRow) ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: c.muted),
          ),
        ],
      ],
    );

    final startButton = CourseStartButton(pack: pack, onStart: onStart);

    final moreButton = IconButton(
      tooltip: '更多操作 ${pack.name}',
      onPressed: onMore,
      visualDensity: VisualDensity.standard,
      icon: Icon(Icons.more_horiz_rounded, size: 20, color: c.muted),
    );

    final cover = ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: cardLayout ? double.infinity : 66,
        height: cardLayout
            ? (MediaQuery.sizeOf(context).height * .15).clamp(124.0, 182.0)
            : 72,
        child: CoursePackCover(pack: pack, apiClient: apiClient),
      ),
    );

    if (cardLayout) {
      final radius = BorderRadius.circular(AppRadius.md);
      return Material(
        color: c.panel,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: c.cardBorder, width: .75),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: radius,
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Stack(
                  alignment: Alignment.bottomRight,
                  children: [
                    cover,
                    Padding(
                      padding: const EdgeInsets.only(right: 10, bottom: 3),
                      child: startButton,
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(width: 4),
                    Expanded(child: infoColumn),
                    moreButton,
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (stackedRow) {
      return InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  cover,
                  const SizedBox(width: 12),
                  Expanded(child: infoColumn),
                ],
              ),
              const SizedBox(height: 8),
              Row(children: [startButton, const Spacer(), moreButton]),
            ],
          ),
        ),
      );
    }

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            cover,
            const SizedBox(width: 12),
            Expanded(child: infoColumn),
            const SizedBox(width: 8),
            startButton,
            moreButton,
          ],
        ),
      ),
    );
  }
}

class _CoursePackSection extends StatelessWidget {
  const _CoursePackSection({
    super.key,
    this.fold,
    required this.apiClient,
    required this.title,
    required this.meta,
    required this.packs,
    required this.columns,
    required this.stackedRow,
    required this.emptyMessage,
    required this.onTapPack,
    required this.onStartPack,
    required this.onMorePack,
  });

  final TrainingPanels? fold;
  final String title;
  final String meta;
  final List<WorkoutCoursePack> packs;
  final int columns;
  final bool stackedRow;
  final ApiClient? apiClient;
  final String emptyMessage;
  final ValueChanged<WorkoutCoursePack> onTapPack;
  final ValueChanged<WorkoutCoursePack> onStartPack;
  final ValueChanged<WorkoutCoursePack> onMorePack;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final panels = fold;
    if (panels != null) {
      Widget inset(Widget child) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: child,
      );
      Widget tile(int i) => i < packs.length
          ? inset(_buildRow(packs[i], cardLayout: true))
          : const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          panels.layout(
            context,
            alignment: CrossAxisAlignment.center,
            first: inset(EditorialSectionHeader(title: title, meta: meta)),
            second: packs.isNotEmpty
                ? const SizedBox.shrink()
                : inset(
                    Text(
                      emptyMessage,
                      style: TextStyle(
                        color: c.muted,
                        fontSize: 13,
                        height: 1.5,
                      ),
                    ),
                  ),
          ),
          for (var start = 0; start < packs.length; start += 2) ...[
            const SizedBox(height: 12),
            IntrinsicHeight(
              child: panels.layout(
                context,
                first: tile(start),
                second: tile(start + 1),
              ),
            ),
          ],
        ],
      );
    }
    // Fit each section to its item count, including before a filter is set.
    final visibleColumns = packs.length.clamp(1, columns);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        EditorialSectionHeader(title: title, meta: meta),
        SizedBox(height: visibleColumns > 1 && packs.isNotEmpty ? 10 : 8),
        if (packs.isEmpty) ...[
          Divider(height: 1, color: c.line),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              emptyMessage,
              style: TextStyle(color: c.muted, fontSize: 13, height: 1.5),
            ),
          ),
          Divider(height: 1, color: c.line),
        ] else if (visibleColumns == 1) ...[
          Divider(height: 1, color: c.line),
          for (var i = 0; i < packs.length; i++) ...[
            if (i > 0) Divider(height: 1, color: c.line),
            _buildRow(packs[i], cardLayout: false),
          ],
          Divider(height: 1, color: c.line),
        ] else ...[
          for (
            var start = 0;
            start < packs.length;
            start += visibleColumns
          ) ...[
            if (start > 0) const SizedBox(height: 12),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var col = 0; col < visibleColumns; col++) ...[
                    if (col > 0) const SizedBox(width: 12),
                    Expanded(
                      child: start + col < packs.length
                          ? _buildRow(packs[start + col], cardLayout: true)
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildRow(WorkoutCoursePack pack, {required bool cardLayout}) {
    final keyPrefix = pack.isBuiltIn ? 'template' : 'mine';
    return _CoursePackRow(
      apiClient: apiClient,
      key: ValueKey('course_pack_row_${keyPrefix}_${pack.id}'),
      pack: pack,
      cardLayout: cardLayout,
      stackedRow: stackedRow,
      onTap: () => onTapPack(pack),
      onStart: pack.exercises.isEmpty ? null : () => onStartPack(pack),
      onMore: () => onMorePack(pack),
    );
  }
}

class _CoursePackFilterBar extends StatelessWidget {
  const _CoursePackFilterBar({
    required this.filter,
    required this.matchedCount,
    required this.totalCount,
    required this.onSelectMuscle,
    required this.onSelectType,
    required this.onReset,
  });

  final CoursePackFilter filter;
  final int matchedCount;
  final int totalCount;
  final VoidCallback onSelectMuscle;
  final VoidCallback onSelectType;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _FilterTriggerButton(
              key: const Key('course_pack_muscle_filter_button'),
              icon: Icons.accessibility_new_rounded,
              label: filter.muscle == null ? '训练部位' : '训练部位 · ${filter.muscle}',
              selected: filter.muscle != null,
              onPressed: onSelectMuscle,
            ),
            _FilterTriggerButton(
              key: const Key('course_pack_type_filter_button'),
              icon: Icons.fitness_center_rounded,
              label: filter.type == null
                  ? '训练类型'
                  : '训练类型 · ${filter.type!.label}',
              selected: filter.type != null,
              onPressed: onSelectType,
            ),
            if (filter.isActive)
              _FilterResetButton(
                key: const Key('course_pack_filter_reset_button'),
                onPressed: onReset,
              ),
          ],
        ),
        if (filter.isActive) ...[
          const SizedBox(height: 8),
          Text(
            '已筛选 · 共 $matchedCount / $totalCount 个课程包',
            style: TextStyle(
              fontSize: 12,
              color: c.muted,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ],
      ],
    );
  }
}

class _FilterTriggerButton extends StatelessWidget {
  const _FilterTriggerButton({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final radius = BorderRadius.circular(AppRadius.sm);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? c.accentSoft : c.panel,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected ? c.accentBorder : c.lineStrong,
            width: selected ? 1.1 : 0.85,
          ),
        ),
        child: InkWell(
          onTap: onPressed,
          borderRadius: radius,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 15, color: selected ? c.accent : c.muted),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w600,
                        color: selected ? c.accent : c.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 16,
                    color: selected ? c.accent : c.muted,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FilterResetButton extends StatelessWidget {
  const _FilterResetButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final radius = BorderRadius.circular(AppRadius.sm);
    return Semantics(
      button: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          onTap: onPressed,
          borderRadius: radius,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.refresh_rounded, size: 15, color: c.muted),
                  const SizedBox(width: 4),
                  Text(
                    '重置',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CoursePackEmptyFilterState extends StatelessWidget {
  const _CoursePackEmptyFilterState({
    required this.filter,
    required this.onReset,
  });

  final CoursePackFilter filter;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final activeLabels = <String>[
      if (filter.muscle != null) filter.muscle!,
      if (filter.type != null) filter.type!.label,
    ];
    return SoftCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.search_off_rounded, size: 28, color: c.muted),
          const SizedBox(height: 10),
          Text(
            '没有符合条件的课程包',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          if (activeLabels.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '当前筛选：${activeLabels.join(' · ')}',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: c.muted),
            ),
          ],
          const SizedBox(height: 16),
          OutlinedButton.icon(
            key: const Key('course_pack_empty_clear_filter_button'),
            onPressed: onReset,
            style: OutlinedButton.styleFrom(
              foregroundColor: c.accent,
              side: BorderSide(color: c.accentBorder),
              backgroundColor: c.accentSoft,
              minimumSize: const Size(116, 44),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            ),
            icon: const Icon(Icons.refresh_rounded, size: 17),
            label: const Text('清空筛选'),
          ),
        ],
      ),
    );
  }
}

class _FilterOption<T> {
  const _FilterOption({
    required this.value,
    required this.label,
    required this.count,
    this.subtitle,
    this.icon,
  });

  final T value;
  final String label;
  final int count;
  final String? subtitle;
  final IconData? icon;
}

class _FilterPickResult<T> {
  const _FilterPickResult(this.value);

  final T value;
}

class _CoursePackFilterSheet<T> extends StatelessWidget {
  const _CoursePackFilterSheet({
    required this.title,
    required this.selectedValue,
    required this.options,
  });

  final String title;
  final T selectedValue;
  final List<_FilterOption<T>> options;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 12),
              Divider(height: 1, color: c.line),
              for (var i = 0; i < options.length; i++) ...[
                if (i > 0) Divider(height: 1, color: c.line),
                _FilterOptionTile<T>(
                  option: options[i],
                  selected: options[i].value == selectedValue,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    Navigator.pop(
                      context,
                      _FilterPickResult<T>(options[i].value),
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
}

class _FilterOptionTile<T> extends StatelessWidget {
  const _FilterOptionTile({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final _FilterOption<T> option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final countColor = selected
        ? c.accent
        : (option.count == 0 ? c.muted.withValues(alpha: 0.7) : c.muted);
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          child: Row(
            children: [
              if (option.icon != null) ...[
                Icon(
                  option.icon,
                  size: 18,
                  color: selected ? c.accent : c.muted,
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      option.label,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w600,
                        color: selected ? c.accent : c.text,
                      ),
                    ),
                    if (option.subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        option.subtitle!,
                        style: TextStyle(fontSize: 12, color: c.muted),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Text(
                '${option.count} 个',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: countColor,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 18,
                child: selected
                    ? Icon(Icons.check_rounded, size: 18, color: c.accent)
                    : null,
              ),
            ],
          ),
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
