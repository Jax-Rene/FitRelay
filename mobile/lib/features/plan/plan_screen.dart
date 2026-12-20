import 'package:flutter/material.dart';

import '../../models/exercise_catalog.dart';
import '../../models/workout_plan.dart';
import '../../services/api_client.dart';
import '../../theme/app_theme.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../workout/workout_screen.dart';

class PlanScreen extends StatefulWidget {
  const PlanScreen({super.key, required this.plan});
  final WorkoutPlan plan;

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  late WorkoutPlan _plan;
  bool _adjusting = false;

  @override
  void initState() {
    super.initState();
    _plan = widget.plan;
  }

  Future<void> _adjust({
    required String type,
    int? remainingMinutes,
    String? rawText,
  }) async {
    setState(() => _adjusting = true);
    final adjusted = await ApiClient().adjustPlan(
      _plan,
      type: type,
      remainingMinutes: remainingMinutes,
      rawText: rawText,
    );
    if (!mounted) return;
    setState(() {
      _plan = adjusted;
      _adjusting = false;
    });
  }

  Future<void> _shorten(int minutes) async {
    Navigator.pop(context);
    await _adjust(
      type: 'shorten',
      remainingMinutes: minutes,
      rawText: '临时只剩 $minutes 分钟。',
    );
  }

  Future<void> _addExerciseFromLibrary() async {
    final selected = await Navigator.of(context).push<ExerciseCatalogEntry>(
      MaterialPageRoute(
        builder: (_) => const ExerciseLibraryScreen(selectionMode: true),
      ),
    );
    if (selected == null || !mounted) return;
    final added = WorkoutExercise(
      itemId: 'item_${DateTime.now().millisecondsSinceEpoch}',
      slug: selected.slug,
      name: selected.name,
      blockType: isCardioExercise(selected.slug) ? 'cardio' : 'strength',
      sets: isCardioExercise(selected.slug) ? 1 : 3,
      repsMin: selected.repsMin,
      repsMax: selected.repsMax,
      targetDurationSeconds: isCardioExercise(selected.slug) ? 900 : null,
      restSeconds: selected.restSeconds,
      loadKg: selected.defaultLoadKg,
      loadBasis: 'explore',
      cue: selected.cue,
    );
    final exercises = [..._plan.exercises, added];
    setState(
      () => _plan = _plan.copyWith(
        exercises: exercises,
        estimatedMinutes: estimatePlanMinutes(exercises),
      ),
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已添加${added.name}'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _toggleCardio() {
    final hasCardio = _plan.exercises.any((item) => item.isCardio);
    final exercises = [..._plan.exercises];
    if (hasCardio) {
      if (exercises.length <= 1) return;
      exercises.removeWhere((item) => item.isCardio);
    } else {
      exercises.add(
        const WorkoutExercise(
          itemId: 'item_cardio_added',
          slug: 'incline_treadmill_walk',
          name: '跑步机快走',
          blockType: 'cardio',
          sets: 1,
          repsMin: 15,
          repsMax: 15,
          targetDurationSeconds: 900,
          restSeconds: 0,
          loadKg: 0,
          loadBasis: 'explore',
          cue: '保持能够说完整句子的强度。',
        ),
      );
    }
    setState(
      () => _plan = _plan.copyWith(
        exercises: exercises,
        estimatedMinutes: estimatePlanMinutes(exercises),
      ),
    );
  }

  Future<void> _showFreeTextAdjust() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('一句话调整计划'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: 2,
          decoration: const InputDecoration(
            hintText: '例如：今天太累轻松一点 / 腿举被占了 / 只剩25分钟',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text.trim()),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (text == null || text.isEmpty || !mounted) return;
    await _adjust(type: 'free_text', rawText: text);
  }

  void _showAdjustments() {
    final hasCardio = _plan.exercises.any((item) => item.isCardio);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.panel,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '调整今天的计划',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 8),
                const Text(
                  '会保留核心动作并重新估算预计时长。',
                  style: TextStyle(color: AppColors.muted),
                ),
                const SizedBox(height: 14),
                ListTile(
                  leading: const Icon(
                    Icons.edit_note_rounded,
                    color: AppColors.text,
                  ),
                  title: const Text('一句话调整'),
                  subtitle: const Text('例如：今天累了、换掉某动作或缩短时间'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _showFreeTextAdjust();
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.spa_outlined,
                    color: AppColors.sage,
                  ),
                  title: const Text('轻松一点'),
                  subtitle: const Text('减少组数并小幅下调参考重量'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _adjust(type: 'reduce_intensity', rawText: '今天轻松一点');
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.directions_run_rounded,
                    color: AppColors.accent,
                  ),
                  title: Text(hasCardio ? '取消有氧部分' : '添加 15 分钟有氧'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _toggleCardio();
                  },
                ),
                ListTile(
                  leading: const Icon(
                    Icons.add_circle_outline_rounded,
                    color: AppColors.violet,
                  ),
                  title: const Text('从动作库添加动作'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _addExerciseFromLibrary();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.timer_outlined, color: AppColors.muted),
                  title: const Text('缩短到 30 分钟'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _shorten(30),
                ),
                ListTile(
                  leading: const Icon(Icons.bolt_rounded, color: AppColors.muted),
                  title: const Text('临时只剩 15 分钟'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _shorten(15),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strengthExercises = _plan.exercises.where((item) => !item.isCardio);
    final sets = strengthExercises.fold<int>(0, (sum, item) => sum + item.sets);
    final cardioMinutes = _plan.exercises
        .where((item) => item.isCardio)
        .fold<int>(0, (sum, item) => sum + item.cardioMinutes);
    return Scaffold(
      appBar: AppBar(
        title: const Text('今日计划'),
        backgroundColor: AppColors.background,
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(22, 12, 22, 120),
                children: [
                  Text(
                    _adjusting
                        ? '正在重新编排'
                        : _plan.source == 'local_fallback'
                        ? '本机安排'
                        : '今日推荐',
                    style: const TextStyle(
                      color: AppColors.accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _plan.title,
                    style: Theme.of(context).textTheme.displaySmall,
                  ),
                  const SizedBox(height: 14),
                  Text(
                    _plan.goalSummary,
                    style: const TextStyle(color: AppColors.muted, height: 1.5),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _plan.coachMessage,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  if (_plan.source == 'local_fallback' &&
                      _plan.fallbackNotice != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.amberSoft,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: AppColors.amber.withValues(alpha: .35),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.offline_bolt_outlined,
                            color: AppColors.amber,
                            size: 16,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _plan.fallbackNotice!,
                              style: const TextStyle(
                                color: AppColors.amber,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.panel,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AppColors.line),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _Metric('${_plan.estimatedMinutes}', '预计分钟'),
                        _Metric('$sets', '力量组'),
                        _Metric('$cardioMinutes', '有氧分钟'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),
                  ..._plan.exercises.indexed.map(
                    (entry) => _ExerciseRow(
                      index: entry.$1,
                      exercise: entry.$2,
                      onReplace: (replacement) =>
                          _replaceExercise(entry.$1, replacement),
                      onChange: (updated) =>
                          _replaceExercise(entry.$1, updated, announce: false),
                      onRemove: () => _removeExercise(entry.$1),
                    ),
                  ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(22, 12, 22, 18),
              decoration: const BoxDecoration(
                color: AppColors.panel,
                border: Border(top: BorderSide(color: AppColors.line)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _adjusting ? null : _showAdjustments,
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(54),
                        side: const BorderSide(color: AppColors.lineStrong),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: Text(_adjusting ? '调整中…' : '调整计划'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      onPressed: _adjusting
                          ? null
                          : () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => WorkoutScreen(plan: _plan),
                              ),
                            ),
                      child: const Text('开始训练  →'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _replaceExercise(
    int index,
    WorkoutExercise replacement, {
    bool announce = true,
  }) {
    final exercises = [..._plan.exercises];
    exercises[index] = replacement;
    setState(
      () => _plan = _plan.copyWith(
        exercises: exercises,
        estimatedMinutes: estimatePlanMinutes(exercises),
      ),
    );
    if (!announce) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已换成${replacement.name}'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _removeExercise(int index) {
    if (_plan.exercises.length <= 1) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('计划至少要保留一个动作')));
      return;
    }
    final removed = _plan.exercises[index];
    final exercises = [..._plan.exercises]..removeAt(index);
    setState(
      () => _plan = _plan.copyWith(
        exercises: exercises,
        estimatedMinutes: estimatePlanMinutes(exercises),
      ),
    );
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已从计划中移除${removed.name}'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric(this.value, this.label);
  final String value;
  final String label;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text(
        value,
        style: const TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.w800,
          color: AppColors.text,
          fontFeatures: AppTextStyles.tabular,
        ),
      ),
      Text(label, style: const TextStyle(color: AppColors.muted, fontSize: 11)),
    ],
  );
}

class _ExerciseRow extends StatelessWidget {
  const _ExerciseRow({
    required this.index,
    required this.exercise,
    required this.onReplace,
    required this.onChange,
    required this.onRemove,
  });
  final int index;
  final WorkoutExercise exercise;
  final ValueChanged<WorkoutExercise> onReplace;
  final ValueChanged<WorkoutExercise> onChange;
  final VoidCallback onRemove;
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.panel,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: AppColors.line),
    ),
    child: Row(
      children: [
        Container(
          width: 66,
          height: 66,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: Image.asset(
            exerciseImageAsset(exercise.slug),
            width: 66,
            height: 66,
            fit: BoxFit.cover,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 20,
                    height: 20,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.panelSoft,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '${index + 1}',
                      style: const TextStyle(
                        color: AppColors.text,
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        fontFeatures: AppTextStyles.tabular,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      exercise.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                exercise.isCardio
                    ? '${exercise.cardioMinutes} 分钟 · 可以说完整句子的强度'
                    : '${exercise.sets} 组 × ${exercise.repsMin}–${exercise.repsMax} 次 · 休息 ${exercise.restSeconds} 秒',
                style: const TextStyle(
                  color: AppColors.muted,
                  fontSize: 12,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                exercise.isCardio
                    ? '有氧阶段 · 保持稳定呼吸'
                    : exercise.loadKg > 0
                    ? '${_loadPrefix(exercise.loadBasis)} ${_formatWeight(exercise.loadKg)} kg'
                    : '从轻重量开始探索',
                style: const TextStyle(
                  color: AppColors.accent,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: '调整${exercise.name}',
          onPressed: () => _showExerciseMenu(context),
          icon: const Icon(Icons.more_horiz, color: AppColors.muted),
        ),
      ],
    ),
  );

  void _showExerciseMenu(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.panel,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.asset(
                        exerciseImageAsset(exercise.slug),
                        width: 52,
                        height: 52,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '调整动作 ${index + 1}',
                          style: const TextStyle(
                            color: AppColors.accent,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          exercise.name,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ListTile(
                  leading: const Icon(
                    Icons.swap_horiz_rounded,
                    color: AppColors.sky,
                  ),
                  title: const Text('替换动作'),
                  subtitle: const Text('按肌群、器械筛选并查看演示'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openLibrary(context, sheetContext),
                ),
                ListTile(
                  leading: const Icon(Icons.tune, color: AppColors.lime),
                  title: const Text('调整重量或组数'),
                  subtitle: const Text('只修改这个动作'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openAdjustment(context, sheetContext),
                ),
                ListTile(
                  leading: const Icon(Icons.close, color: AppColors.danger),
                  title: const Text('从计划中移除'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _confirmRemove(context, sheetContext),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openLibrary(
    BuildContext pageContext,
    BuildContext sheetContext,
  ) async {
    Navigator.pop(sheetContext);
    final selected = await Navigator.of(pageContext).push<ExerciseCatalogEntry>(
      MaterialPageRoute(
        builder: (_) => ExerciseLibraryScreen(
          initialMuscle: muscleForExercise(exercise.slug),
          currentSlug: exercise.slug,
          selectionMode: true,
        ),
      ),
    );
    if (selected != null) onReplace(selected.replace(exercise));
  }

  Future<void> _openAdjustment(
    BuildContext pageContext,
    BuildContext sheetContext,
  ) async {
    Navigator.pop(sheetContext);
    var sets = exercise.sets;
    var load = exercise.loadKg;
    var step = load < 20 ? 2.5 : 5.0;
    final updated = await showModalBottomSheet<WorkoutExercise>(
      context: pageContext,
      backgroundColor: AppColors.panel,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '调整${exercise.name}',
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 18),
                _AdjustmentRow(
                  label: '训练组数',
                  value: '$sets 组',
                  onMinus: () =>
                      setSheetState(() => sets = (sets - 1).clamp(1, 8)),
                  onPlus: () =>
                      setSheetState(() => sets = (sets + 1).clamp(1, 8)),
                ),
                const SizedBox(height: 10),
                _AdjustmentRow(
                  label: '建议重量',
                  value: '${_formatWeight(load)} kg',
                  onMinus: () =>
                      setSheetState(() => load = (load - step).clamp(0, 500)),
                  onPlus: () => setSheetState(() => load += step),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  children: [1.0, 2.5, 5.0].map((candidate) {
                    return ChoiceChip(
                      label: Text('步进 ${_formatWeight(candidate)} kg'),
                      selected: step == candidate,
                      onSelected: (_) => setSheetState(() => step = candidate),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    context,
                    exercise.copyWith(sets: sets, loadKg: load),
                  ),
                  child: const Text('保存调整'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (updated != null) onChange(updated);
  }

  Future<void> _confirmRemove(
    BuildContext pageContext,
    BuildContext sheetContext,
  ) async {
    Navigator.pop(sheetContext);
    final confirmed = await showDialog<bool>(
      context: pageContext,
      builder: (context) => AlertDialog(
        title: Text('移除${exercise.name}？'),
        content: const Text('移除后，其余动作顺序会自动向前调整。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认移除'),
          ),
        ],
      ),
    );
    if (confirmed == true) onRemove();
  }
}

String _loadPrefix(String basis) => switch (basis) {
  'previous_session' => '上次记录',
  'conservative_adjustment' => '保守建议',
  'user_input' => '当前设定',
  _ => '参考重量',
};

String _formatWeight(double value) =>
    value % 1 == 0 ? value.toStringAsFixed(0) : value.toStringAsFixed(1);

class _AdjustmentRow extends StatelessWidget {
  const _AdjustmentRow({
    required this.label,
    required this.value,
    required this.onMinus,
    required this.onPlus,
  });

  final String label;
  final String value;
  final VoidCallback onMinus;
  final VoidCallback onPlus;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
    decoration: BoxDecoration(
      color: AppColors.panelSoft,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        IconButton(onPressed: onMinus, icon: const Icon(Icons.remove)),
        SizedBox(
          width: 72,
          child: Text(
            value,
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w900),
          ),
        ),
        IconButton(onPressed: onPlus, icon: const Icon(Icons.add)),
      ],
    ),
  );
}
