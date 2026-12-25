import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/coach_memory.dart';
import '../../models/exercise_catalog.dart';
import '../../models/exercise_preset.dart';
import '../../models/workout_plan.dart';
import '../../services/api_client.dart';
import '../../services/local_planner.dart';
import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/editorial_widgets.dart';
import '../../widgets/interaction_widgets.dart';
import '../../widgets/motion_widgets.dart';
import '../course_packs/course_packs_screen.dart';
import '../exercise_library/exercise_library_screen.dart';
import '../workout/workout_screen.dart';

class PlanScreen extends StatefulWidget {
  const PlanScreen({super.key, required this.plan, this.store});
  final WorkoutPlan plan;
  final FitRelayStore? store;

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  late final FitRelayStore _store = widget.store ?? FitRelayStore();
  late WorkoutPlan _plan;
  bool _adjusting = false;
  bool _timelineMode = false;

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
    final adjusted = await ApiClient(store: _store).adjustPlan(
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
        builder: (_) => ExerciseLibraryScreen(
          selectionMode: true,
          store: _store,
        ),
      ),
    );
    if (selected == null || !mounted) return;
    final presets = await _store.loadExercisePresets();
    final capabilities = await _store.loadCapabilities();
    if (!mounted) return;
    final added = buildExerciseFromCatalog(
      selected,
      preset: presets[selected.slug],
      capability: capabilities[selected.slug],
      itemId: 'item_${DateTime.now().millisecondsSinceEpoch}',
    );
    unawaited(_store.recordExerciseChoice(selected.slug));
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
      backgroundColor: context.colors.panel,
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
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 6),
                Text(
                  '会保留核心动作并重新估算预计时长。',
                  style: TextStyle(color: context.colors.muted, fontSize: 13),
                ),
                const SizedBox(height: 14),
                ListTile(
                  leading: Icon(
                    Icons.edit_note_rounded,
                    color: context.colors.text,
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
                  leading: Icon(
                    Icons.spa_outlined,
                    color: context.colors.sage,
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
                  leading: Icon(
                    Icons.directions_run_rounded,
                    color: context.colors.accent,
                  ),
                  title: Text(hasCardio ? '取消有氧部分' : '添加 15 分钟有氧'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _toggleCardio();
                  },
                ),
                ListTile(
                  leading: Icon(
                    Icons.add_circle_outline_rounded,
                    color: context.colors.indigo,
                  ),
                  title: const Text('从动作库添加动作'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _addExerciseFromLibrary();
                  },
                ),
                ListTile(
                  leading: Icon(
                    Icons.bookmark_add_outlined,
                    color: context.colors.accent,
                  ),
                  title: const Text('保存为课程包'),
                  subtitle: const Text('自定义命名，下次直接启动这套动作'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    final saved = await showSaveCoursePackSheet(
                      context,
                      store: _store,
                      exercises: _plan.exercises,
                      suggestedName: _plan.title,
                    );
                    if (saved != null && mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            _store.lastMutationSynced
                                ? '已保存课程包「${saved.name}」并同步云端'
                                : '已保存课程包「${saved.name}」',
                          ),
                          behavior: SnackBarBehavior.floating,
                        ),
                      );
                    }
                  },
                ),
                ListTile(
                  leading: Icon(Icons.timer_outlined, color: context.colors.muted),
                  title: const Text('缩短到 30 分钟'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _shorten(30),
                ),
                ListTile(
                  leading: Icon(Icons.bolt_rounded, color: context.colors.muted),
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
        backgroundColor: context.colors.background,
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 28),
                children: [
                  // Flat Editorial Overview
                  StaggeredEntrance(
                    index: 0,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: _plan.source == 'local_fallback'
                                    ? context.colors.amber
                                    : context.colors.accent,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _adjusting
                                  ? '正在重新编排'
                                  : _plan.source == 'course_pack'
                                  ? '课程包'
                                  : _plan.source == 'local_fallback'
                                  ? '离线安排'
                                  : '今日推荐',
                              style: TextStyle(
                                color: _plan.source == 'local_fallback'
                                    ? context.colors.amber
                                    : context.colors.accent,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          _plan.title,
                          style: TextStyle(
                            color: context.colors.text,
                            fontSize: 24,
                            height: 1.2,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.5,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _plan.goalSummary,
                          style: TextStyle(
                            color: context.colors.muted,
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  StaggeredEntrance(
                    index: 1,
                    child: HairlineMetricStrip(
                      items: [
                        (value: '${_plan.estimatedMinutes}', label: '预计分钟'),
                        (value: '$sets', label: '力量组'),
                        (value: '$cardioMinutes', label: '有氧分钟'),
                      ],
                      accentFirst: context.colors.accent,
                      valueFontSize: 22,
                      verticalPadding: 10,
                      animateValues: true,
                    ),
                  ),
                  SmoothReveal(
                    child: _plan.coachMessage.trim().isNotEmpty
                        ? Padding(
                            key: ValueKey(_plan.coachMessage),
                            padding: const EdgeInsets.only(top: 12),
                            child: Container(
                              padding: const EdgeInsets.only(
                                left: 12,
                                top: 2,
                                bottom: 2,
                              ),
                              decoration: BoxDecoration(
                                border: Border(
                                  left: BorderSide(
                                    color: context.colors.accent,
                                    width: 2.5,
                                  ),
                                ),
                              ),
                              child: Text(
                                _plan.coachMessage,
                                style: TextStyle(
                                  color: context.colors.text,
                                  fontSize: 13,
                                  height: 1.45,
                                ),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(key: ValueKey('no_coach_msg')),
                  ),
                  if (_plan.source == 'local_fallback' &&
                      _plan.fallbackNotice != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.only(left: 12, top: 2, bottom: 2),
                      decoration: BoxDecoration(
                        border: Border(
                          left: BorderSide(
                            color: context.colors.amber,
                            width: 2.5,
                          ),
                        ),
                      ),
                      child: Text(
                        _plan.fallbackNotice!,
                        style: TextStyle(
                          color: context.colors.amber,
                          fontSize: 12,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  StaggeredEntrance(
                    index: 2,
                    child: EditorialSectionHeader(
                      title: '动作安排',
                      meta: '${_plan.exercises.length} 个动作',
                      trailing: ActionChip(
                        avatar: Icon(
                          _timelineMode
                              ? Icons.view_list_rounded
                              : Icons.timeline_rounded,
                          size: 15,
                          color: context.colors.accent,
                        ),
                        label: Text(
                          _timelineMode ? '列表' : '节奏卡',
                          style: const TextStyle(fontSize: 12),
                        ),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onPressed: () =>
                            setState(() => _timelineMode = !_timelineMode),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (_timelineMode)
                    SizedBox(
                      height: 360,
                      child: SnapTimelineCards(
                        itemCount: _plan.exercises.length,
                        cardHeight: 150,
                        nodePrimaryLabel: (i) => '${i + 1}'.padLeft(2, '0'),
                        nodeSecondaryLabel: (i) =>
                            _plan.exercises[i].isCardio ? '有氧' : '力量',
                        cardBuilder: (context, i, isCentered) {
                          final ex = _plan.exercises[i];
                          final c = context.colors;
                          return DecoratedBox(
                            decoration: BoxDecoration(
                              color: c.panel,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isCentered
                                    ? c.accent.withValues(alpha: 0.65)
                                    : c.line,
                                width: isCentered ? 1.3 : 0.9,
                              ),
                            ),
                            child: Material(
                              color: Colors.transparent,
                              borderRadius: BorderRadius.circular(12),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(12),
                                onTap: () => Navigator.of(context).push<void>(
                                  MaterialPageRoute(
                                    builder: (_) => ExerciseDetailScreen(
                                      entry: resolveExerciseDetailEntry(ex),
                                      store: _store,
                                      closeLabel: '返回计划',
                                    ),
                                  ),
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Row(
                                    children: [
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(8),
                                        child: ColoredBox(
                                          color: Colors.white,
                                          child: Image.asset(
                                            exerciseImageAsset(ex.slug),
                                            width: 60,
                                            height: 60,
                                            fit: BoxFit.cover,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Text(
                                              ex.name,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: c.text,
                                                fontSize: 16,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              ex.isCardio
                                                  ? '${ex.cardioMinutes} 分钟 · 稳态有氧'
                                                  : '${ex.sets} 组 × ${ex.repsLabel} · 休 ${ex.restSeconds} 秒',
                                              style: TextStyle(
                                                color: c.muted,
                                                fontSize: 12,
                                                fontFeatures:
                                                    AppTextStyles.tabular,
                                              ),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              ex.isCardio
                                                  ? '控制呼吸节奏'
                                                  : ex.loadKg > 0
                                                  ? '${_loadPrefix(ex.loadBasis)} ${_formatWeight(ex.loadKg)} kg'
                                                  : '轻重量探索起点',
                                              style: TextStyle(
                                                color: ex.isCardio
                                                    ? c.sage
                                                    : c.accent,
                                                fontSize: 12,
                                                fontWeight: FontWeight.w700,
                                                fontFeatures:
                                                    AppTextStyles.tabular,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    )
                  else ...[
                    Divider(height: 1, color: context.colors.line),
                    for (var i = 0; i < _plan.exercises.length; i++) ...[
                      if (i > 0) Divider(height: 1, color: context.colors.line),
                      StaggeredEntrance(
                        index: i + 3,
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 240),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          child: _ExerciseCard(
                            key: ValueKey(
                              '${_plan.exercises[i].slug}_${_plan.exercises[i].sets}_${_plan.exercises[i].loadKg}_${_plan.exercises[i].cardioMinutes}',
                            ),
                            index: i,
                            exercise: _plan.exercises[i],
                            store: _store,
                            onReplaceWithCatalog: (selected) =>
                                _replaceExerciseFromCatalog(i, selected),
                            onChange: (updated) =>
                                _replaceExercise(i, updated, announce: false),
                            onDislike: () => _dislikeExercise(i),
                            onRemove: () => _removeExercise(i),
                          ),
                        ),
                      ),
                    ],
                    Divider(height: 1, color: context.colors.line),
                  ],
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              decoration: BoxDecoration(
                color: context.colors.background,
                border: Border(top: BorderSide(color: context.colors.line)),
              ),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TactilePress(
                      haptic: true,
                      enabled: !_adjusting,
                      child: OutlinedButton(
                        onPressed: _adjusting ? null : _showAdjustments,
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                        ),
                        child: Text(_adjusting ? '调整中…' : '调整计划'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 3,
                    child: TactilePress(
                      haptic: true,
                      enabled: !_adjusting,
                      child: FilledButton(
                        onPressed: _adjusting
                            ? null
                            : () => Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      WorkoutScreen(plan: _plan, store: _store),
                                ),
                              ),
                        style: FilledButton.styleFrom(
                          backgroundColor: context.colors.accent,
                          foregroundColor: Colors.white,
                        ),
                        child: const Text('开始训练  →'),
                      ),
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

  Future<void> _replaceExerciseFromCatalog(
    int index,
    ExerciseCatalogEntry selected,
  ) async {
    final current = _plan.exercises[index];
    final presets = await _store.loadExercisePresets();
    final capabilities = await _store.loadCapabilities();
    if (!mounted) return;
    final replacement = buildExerciseFromCatalog(
      selected,
      preset: presets[selected.slug],
      capability: capabilities[selected.slug],
      fallbackSets: current.isCardio ? defaultStrengthSets : current.sets,
      itemId: current.itemId,
    );
    _replaceExercise(index, replacement);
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
    if (announce) {
      unawaited(_store.recordExerciseChoice(replacement.slug));
    } else if (!replacement.isCardio) {
      unawaited(
        _store.saveExercisePreset(
          slug: replacement.slug,
          loadKg: replacement.loadKg,
          sets: replacement.sets,
          restSeconds: replacement.restSeconds,
        ),
      );
    }
    if (!announce) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已换成${replacement.name}'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _dislikeExercise(int index) async {
    final target = _plan.exercises[index];
    final prefs = await _store.setDislikedExercise(target.slug, true);
    final profile = await _store.loadProfile();
    final memories = await _store.confirmedMemories();
    final capabilities = await _store.loadCapabilities();
    final presets = await _store.loadExercisePresets();
    final constraints = <String>{
      if (profile.limitation != '暂无' && profile.limitation.isNotEmpty)
        profile.limitation,
      ...memories
          .where((m) => m.type == MemoryType.constraint)
          .map((m) => m.content),
    };
    final exclude = {
      ..._plan.exercises.map((e) => e.slug),
      ...prefs.dislikedSlugs,
    };
    final replacement = const LocalWorkoutPlanner().pickReplacementExercise(
      current: target,
      excludeSlugs: exclude,
      frequentSlugs: prefs.frequentSlugs,
      constraints: constraints,
      capabilities: capabilities,
      exercisePresets: presets,
    );
    if (!mounted) return;
    final exercises = [..._plan.exercises];
    String message;
    if (replacement != null) {
      exercises[index] = replacement;
      setState(
        () => _plan = _plan.copyWith(
          exercises: exercises,
          estimatedMinutes: estimatePlanMinutes(exercises),
        ),
      );
      message = '已屏蔽${target.name}，后续不再规划，已换为${replacement.name}';
    } else if (exercises.length > 1) {
      exercises.removeAt(index);
      setState(
        () => _plan = _plan.copyWith(
          exercises: exercises,
          estimatedMinutes: estimatePlanMinutes(exercises),
        ),
      );
      message = '已屏蔽${target.name}，后续不再规划，已从今日计划移除';
    } else {
      message = '已屏蔽${target.name}，后续不再为你规划';
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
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

class _ExerciseCard extends StatelessWidget {
  const _ExerciseCard({
    super.key,
    required this.index,
    required this.exercise,
    required this.store,
    required this.onReplaceWithCatalog,
    required this.onChange,
    required this.onDislike,
    required this.onRemove,
  });
  final int index;
  final WorkoutExercise exercise;
  final FitRelayStore store;
  final ValueChanged<ExerciseCatalogEntry> onReplaceWithCatalog;
  final ValueChanged<WorkoutExercise> onChange;
  final VoidCallback onDislike;
  final VoidCallback onRemove;

  void _openDetail(BuildContext context) {
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ExerciseDetailScreen(
          entry: resolveExerciseDetailEntry(exercise),
          store: store,
          closeLabel: '返回计划',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Semantics(
          button: true,
          label: '查看${exercise.name}动作详情',
          child: Tooltip(
            message: '查看${exercise.name}动作详情',
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 64,
                height: 64,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(
                      color: Colors.white,
                      child: Image.asset(
                        exerciseImageAsset(exercise.slug),
                        width: 64,
                        height: 64,
                        fit: BoxFit.cover,
                      ),
                    ),
                    Positioned.fill(
                      child: Material(
                        type: MaterialType.transparency,
                        child: InkWell(onTap: () => _openDetail(context)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                exercise.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                  color: context.colors.text,
                  letterSpacing: -0.2,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                exercise.isCardio
                    ? '${exercise.cardioMinutes} 分钟 · 可以说完整句子的强度'
                    : '${exercise.sets} 组 × ${exercise.repsLabel} · 休 ${exercise.restSeconds} 秒',
                style: TextStyle(
                  color: context.colors.muted,
                  fontSize: 12,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                exercise.isCardio
                    ? '有氧阶段 · 稳定呼吸'
                    : exercise.loadKg > 0
                    ? '${_loadPrefix(exercise.loadBasis)} ${_formatWeight(exercise.loadKg)} kg'
                    : '从轻重量开始探索',
                style: TextStyle(
                  color: exercise.isCardio
                      ? context.colors.sage
                      : context.colors.accent,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  fontFeatures: AppTextStyles.tabular,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: '调整${exercise.name}',
          onPressed: () => _showExerciseMenu(context),
          icon: Icon(Icons.more_horiz_rounded, color: context.colors.muted),
        ),
      ],
    ),
  );

  void _showExerciseMenu(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: context.colors.panel,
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
                    Semantics(
                      button: true,
                      label: '查看${exercise.name}动作详情',
                      child: Tooltip(
                        message: '查看${exercise.name}动作详情',
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: SizedBox(
                            width: 52,
                            height: 52,
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                ColoredBox(
                                  color: Colors.white,
                                  child: Image.asset(
                                    exerciseImageAsset(exercise.slug),
                                    width: 52,
                                    height: 52,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                                Positioned.fill(
                                  child: Material(
                                    type: MaterialType.transparency,
                                    child: InkWell(
                                      onTap: () {
                                        Navigator.pop(sheetContext);
                                        _openDetail(context);
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '第 ${index + 1} 个动作',
                          style: TextStyle(
                            color: context.colors.accent,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          exercise.name,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ListTile(
                  leading: Icon(
                    Icons.swap_horiz_rounded,
                    color: context.colors.sage,
                  ),
                  title: const Text('替换动作'),
                  subtitle: const Text('按肌群、器械筛选并查看演示'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openLibrary(context, sheetContext),
                ),
                ListTile(
                  leading: Icon(Icons.tune, color: context.colors.accent),
                  title: const Text('调整重量或组数'),
                  subtitle: Text(
                    exercise.isCardio ? '只修改这个动作' : '调整后会记住该动作的重量、组数和组间休息',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _openAdjustment(context, sheetContext),
                ),
                ListTile(
                  leading: Icon(Icons.block_rounded, color: context.colors.danger),
                  title: const Text('不喜欢此动作'),
                  subtitle: const Text('后续不再规划，并立即换掉'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    onDislike();
                  },
                ),
                ListTile(
                  leading: Icon(Icons.close, color: context.colors.muted),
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
          store: store,
        ),
      ),
    );
    if (selected != null) onReplaceWithCatalog(selected);
  }

  Future<void> _openAdjustment(
    BuildContext pageContext,
    BuildContext sheetContext,
  ) async {
    Navigator.pop(sheetContext);
    var sets = exercise.sets;
    var load = exercise.loadKg;
    var step = load < 20 ? 2.5 : 5.0;
    var restSeconds = exercise.restSeconds.clamp(15, 300);
    const restOptions = <int>[30, 45, 60, 75, 90, 120, 150, 180];
    final updated = await showModalBottomSheet<WorkoutExercise>(
      context: pageContext,
      isScrollControlled: true,
      backgroundColor: pageContext.colors.panel,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '调整${exercise.name}',
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (!exercise.isCardio) ...[
                  const SizedBox(height: 6),
                  Text(
                    '保存后会记住此动作的重量、组数和组间休息，下次自动带出',
                    style: TextStyle(
                      color: context.colors.muted,
                      fontSize: 12,
                    ),
                  ),
                ],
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
                const SizedBox(height: 10),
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
                if (!exercise.isCardio) ...[
                  const SizedBox(height: 14),
                  Text(
                    '组间休息 · $restSeconds 秒',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: context.colors.text,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: restOptions.map((candidate) {
                      return ChoiceChip(
                        label: Text('$candidate秒'),
                        selected: restSeconds == candidate,
                        onSelected: (_) =>
                            setSheetState(() => restSeconds = candidate),
                      );
                    }).toList(),
                  ),
                ],
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () => Navigator.pop(
                    context,
                    exercise.copyWith(
                      sets: sets,
                      loadKg: load,
                      loadBasis: load > 0 ? 'user_input' : 'explore',
                      restSeconds: exercise.isCardio ? 0 : restSeconds,
                    ),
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
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    decoration: BoxDecoration(
      color: context.colors.panelSoft,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        IconButton(onPressed: onMinus, icon: const Icon(Icons.remove)),
        SizedBox(
          width: 72,
          child: Text(
            value,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              fontFeatures: AppTextStyles.tabular,
            ),
          ),
        ),
        IconButton(onPressed: onPlus, icon: const Icon(Icons.add)),
      ],
    ),
  );
}
