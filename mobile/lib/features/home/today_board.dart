import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/exercise_catalog.dart';
import '../../models/workout_plan.dart';
import '../../services/account_preferences.dart';
import '../../services/api_client.dart';
import '../../services/checkin_parser.dart';
import '../../services/local_planner.dart';
import '../../services/local_store.dart';
import '../../services/voice_input_service.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/coach_companion.dart';
import '../../widgets/kimo_floating_chat.dart';
import '../../widgets/voice_hold_button.dart';
import '../../widgets/start_training_button.dart';
import '../exercise_library/exercise_library_screen.dart';
import 'today_plan.dart';
import 'training_adjustment.dart';
import 'training_cover.dart';
import 'training_gallery.dart';
import 'workout_controls.dart';

class TodayBoard extends StatefulWidget {
  const TodayBoard({
    super.key,
    required this.planning,
    required this.saved,
    required this.date,
    required this.api,
    required this.store,
    required this.voice,
    required this.busy,
    required this.onStart,
    required this.onGenerate,
    required this.onOpenPlan,
    required this.onCalendar,
    required this.utilities,
    required this.panels,
    required this.information,
    this.meta = const [],
    this.onCancelSaved,
    this.banner,
  });

  final WorkoutPlanningContext planning;
  final WorkoutPlan? saved;
  final DateTime date;
  final ApiClient api;
  final FitRelayStore store;
  final VoiceInputService voice;
  final bool busy;
  final void Function(WorkoutPlan, ParsedCheckIn) onStart;
  final ValueChanged<ParsedCheckIn> onGenerate;
  final ValueChanged<WorkoutPlan> onOpenPlan;
  final VoidCallback onCalendar;
  final Widget utilities;
  final TrainingPanels? panels;
  final Widget information;
  final List<String> meta;
  final ValueChanged<WorkoutPlan>? onCancelSaved;
  final Widget? banner;

  @override
  State<TodayBoard> createState() => _TodayBoardState();
}

class _TodayBoardState extends State<TodayBoard> {
  final _undo = <TodayDraft>[];
  late TodayPreview _preview = _buildPreview(_initial);
  TodayDraft? _beforeDrag;
  final _epoch = AccountPreferences.currentEpoch;
  bool? _preferredList;
  bool get _list =>
      _preferredList ?? MediaQuery.textScalerOf(context).scale(14) > 19;
  int _reaction = 0;
  int? _changed;
  String? _note;
  Timer? _noticeTimer;
  Timer? _accentTimer;
  final _scroll = ScrollController();

  bool get _enabled =>
      mounted &&
      _epoch == AccountPreferences.currentEpoch &&
      !AccountPreferences.isTransitioning &&
      !widget.busy &&
      TickerMode.valuesOf(context).enabled;

  TodayDraft get _initial {
    final input = widget.planning.parsedCheckIn;
    return TodayDraft(
      TodayOptions(
        minutes: widget.saved?.sessionMaxMinutes ?? input.availableMinutes,
        energy: input.energyLevel,
        text: widget.saved?.trainingStyle?.title ?? '',
        avoid: {...?widget.saved?.sessionAvoidedFocus},
      ),
      useSaved: widget.saved != null,
    );
  }

  TodayPreview _buildPreview(TodayDraft draft) =>
      TodayPreview(widget.planning, draft, saved: widget.saved);

  @override
  void didUpdateWidget(covariant TodayBoard old) {
    super.didUpdateWidget(old);
    if (old.panels?.left != widget.panels?.left && _beforeDrag != null) {
      _preview = _buildPreview(_beforeDrag!);
      _beforeDrag = null;
    }
    if (old.saved?.id != widget.saved?.id) {
      _undo.clear();
      _beforeDrag = null;
      _preview = _buildPreview(_initial);
      _note = null;
    } else if (old.planning != widget.planning || old.saved != widget.saved) {
      _preview = _buildPreview(_preview.draft);
    }
  }

  @override
  void dispose() {
    _noticeTimer?.cancel();
    _accentTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _remember(TodayDraft before, String message, {int? changed}) {
    _undo.add(before);
    if (_undo.length > 14) _undo.removeAt(0);
    _feedback(message, changed: changed);
  }

  void _feedback(String message, {int? changed}) {
    _noticeTimer?.cancel();
    _accentTimer?.cancel();
    setState(() {
      _reaction++;
      _note = message;
      _changed = changed;
    });
    if (changed != null) {
      _accentTimer = Timer(const Duration(milliseconds: 1050), () {
        if (mounted) setState(() => _changed = null);
      });
    }
    _noticeTimer = Timer(const Duration(milliseconds: 4300), () {
      if (mounted) setState(() => _note = null);
    });
  }

  void _restore() {
    if (!_enabled || _undo.isEmpty || _beforeDrag != null) return;
    AppHaptics.selection();
    _preview = _buildPreview(_undo.removeLast());
    _feedback(
      '已撤销，恢复到 ${_preview.checkIn.availableMinutes} 分钟 · ${_preview.plan?.totalSets ?? 0} 组。',
    );
  }

  void _finishTime(bool cancel) {
    final before = _beforeDrag;
    if (before == null) return;
    _beforeDrag = null;
    if (cancel ||
        before.options.checkIn.availableMinutes ==
            _preview.checkIn.availableMinutes) {
      setState(() => _preview = _buildPreview(before));
      return;
    }
    final sets = _preview.plan?.totalSets ?? 0;
    final delta = sets - (_buildPreview(before).plan?.totalSets ?? 0);
    final comment = delta == 0
        ? '保留原来的 $sets 组'
        : delta > 0
        ? '多练 $delta 组'
        : '少练 ${-delta} 组';
    _remember(before, '${_preview.checkIn.availableMinutes} 分钟，$comment。');
  }

  Future<void> _adjust() async {
    if (!_enabled || _beforeDrag != null) return;
    final prior = _preview.draft;
    final result = await showModalBottomSheet<Adjustment>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: context.colors.panel,
      builder: (_) =>
          TrainingAdjustment(initial: prior, preview: _buildPreview),
    );
    if (!mounted ||
        result == null ||
        _epoch != AccountPreferences.currentEpoch ||
        _preview.draft != prior) {
      return;
    }
    final draft = result.draft;
    if (!result.generate && identical(draft.options, prior.options)) return;
    _preview = _buildPreview(draft);
    final plan = _preview.plan;
    _remember(
      prior,
      plan == null
          ? '试着放宽训练偏好。'
          : '已调整为 ${_preview.checkIn.availableMinutes} 分钟 · ${plan.totalSets} 组。',
    );
    if (result.generate) widget.onGenerate(_preview.checkIn);
  }

  void _transcript(String text) {
    final spoken = text.trim();
    if (spoken.isEmpty || !_enabled || _beforeDrag != null) return;
    // A spoken request is a fresh check-in. Explicit duration and energy
    // override the dial, while manual exclusions still apply.
    final input = TodayOptions(
      minutes: _preview.checkIn.availableMinutes,
      energy: _preview.checkIn.energyLevel,
      avoid: _preview.draft.options.avoid,
      text: spoken,
    ).checkIn;
    widget.onGenerate(input);
  }

  Future<void> _chat() async {
    if (!_enabled) return;
    AppHaptics.selection();
    await showKimoChatSheet(
      context,
      store: widget.store,
      apiClient: widget.api,
    );
    if (mounted) setState(() => _reaction++);
  }

  WorkoutExercise? _candidate(int i) {
    final previous = _undo.isEmpty
        ? null
        : _buildPreview(_undo.last).plan?.exercises;
    return _preview.replacement(
      i,
      previous: previous != null && i < previous.length
          ? previous[i].slug
          : null,
    );
  }

  void _swap(int i, WorkoutExercise next) {
    final before = _preview.draft;
    if (i >= (_preview.plan?.exercises.length ?? 0)) return;
    final updated = _buildPreview(
      before.replace(_preview.slotKey(i), next.slug),
    );
    final items = updated.plan?.exercises;
    if (items == null || i >= items.length || items[i].slug != next.slug) {
      _feedback('计划已变化，请重新选择动作。');
      return;
    }
    AppHaptics.setComplete();
    _preview = updated;
    _remember(before, '换成${next.displayName}，组数不变。', changed: i);
  }

  Future<void> _openExercise(int index) async {
    if (!_enabled) return;
    final current = _preview;
    final item = current.plan!.exercises[index];
    final next = _candidate(index);
    final entry = resolveExerciseDetailEntry(item);
    final c = context.colors;
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: c.panel,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      item.displayName,
                      style: TextStyle(
                        fontSize: 23,
                        fontWeight: FontWeight.w800,
                        color: c.text,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              Text(
                '${item.dose}  ·  组间休息 ${item.restSeconds} 秒',
                style: TextStyle(color: c.textSecondary),
              ),
              const SizedBox(height: 16),
              if (catalogEntryForSlug(item.slug) != null ||
                  exerciseAssets.containsKey(item.slug))
                AnimatedExercisePreview(entry: entry),
              if (item.cue.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    item.cue,
                    style: TextStyle(color: c.textSecondary, height: 1.5),
                  ),
                ),
              if (next != null)
                FilledButton(
                  key: const ValueKey('home_swap_button'),
                  onPressed: () => Navigator.pop(ctx, 'swap'),
                  child: Text(
                    '换成${next.displayName}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'detail'),
                child: const Text('查看完整动作说明'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted ||
        current != _preview ||
        _epoch != AccountPreferences.currentEpoch) {
      return;
    }
    if (action == 'swap' && next != null) _swap(index, next);
    if (action == 'detail') {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => ExerciseDetailScreen(
            entry: entry,
            store: widget.store,
            closeLabel: '返回今天',
          ),
        ),
      );
    }
  }

  String get _message {
    if (_beforeDrag != null) {
      return '${_preview.plan?.exercises.length ?? 0} 个动作 · ${_preview.plan?.totalSets ?? 0} 组';
    }
    if (_note != null) return _note!;
    if (widget.saved != null && _preview.draft.useSaved) return '计划已就绪，按你的节奏来。';
    if (_preview.checkIn.energyLevel <= 2) return '今天放轻松，留点余力。';
    return '按住说出需求，松手生成计划。';
  }

  Widget _coach({required bool compact}) {
    final c = context.colors;
    final muted = c.textSecondary;
    return Padding(
      padding: widget.panels != null
          ? const EdgeInsets.fromLTRB(0, 4, 8, 5)
          : compact
          ? const EdgeInsets.fromLTRB(12, 2, 14, 3)
          : const EdgeInsets.fromLTRB(13, 5, 15, 6),
      child: Row(
        children: [
          Semantics(
            label: '打开 Kimo 教练对话',
            button: true,
            excludeSemantics: true,
            onTap: _chat,
            child: GestureDetector(
              key: const ValueKey('home_kimo_avatar'),
              onTap: _chat,
              behavior: HitTestBehavior.opaque,
              child: CoachCompanionAvatar(
                size: compact ? 55 : 63,
                mood: _reaction == 0 ? CoachMood.wave : CoachMood.cheer,
                triggerKey: _reaction,
              ),
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: InkWell(
              key: const ValueKey('home_kimo_button'),
              borderRadius: BorderRadius.circular(12),
              onTap: _chat,
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: compact ? 3 : 7),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        children: [
                          Text(
                            'Kimo',
                            style: TextStyle(
                              color: c.text,
                              fontSize: 17,
                              fontStyle: FontStyle.italic,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -.6,
                            ),
                          ),
                          const Text(
                            '  /  ',
                            style: TextStyle(
                              color: trainingOrange,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          Text(
                            'AI 教练',
                            style: TextStyle(color: muted, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 3),
                    Semantics(
                      liveRegion: _note != null,
                      child: Text(
                        _message,
                        maxLines: compact ? 3 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: compact ? 13 : 13.5,
                          height: 1.35,
                          color: muted,
                          fontWeight: _note != null
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Semantics(
            button: true,
            label: '按住说话，松手生成计划，上滑取消',
            child: HoldToTalkVoiceButton(
              key: const ValueKey('home_voice_orb'),
              apiClient: widget.api,
              voiceService: widget.voice,
              prompt: '比如「今天练背 30 分钟，不做有氧」',
              releaseLabel: '松手生成计划',
              enabled: !widget.busy,
              onTranscript: _transcript,
              child: SizedBox.square(
                dimension: 48,
                child: Center(
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: c.backgroundRaised,
                    ),
                    child: Icon(
                      Icons.graphic_eq_rounded,
                      color: c.text,
                      size: 23,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _toolbar({required bool compact}) {
    final c = context.colors;
    final plan = _preview.plan;
    final count = plan?.exercises.length ?? 0;
    final panels = widget.panels;
    return Padding(
      padding: panels != null
          ? const EdgeInsets.symmetric(vertical: 4)
          : compact
          ? const EdgeInsets.symmetric(horizontal: 17)
          : const EdgeInsets.fromLTRB(21, 3, 17, 4),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  children: [
                    Text(
                      '训练动作',
                      style: TextStyle(
                        color: c.text,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -.5,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      count.toString().padLeft(2, '0'),
                      style: TextStyle(
                        color: c.textSecondary,
                        fontSize: 13,
                        fontFeatures: AppTextStyles.tabular,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (panels != null && plan != null)
            if (panels.right >= 398 &&
                MediaQuery.textScalerOf(context).scale(14) <= 18)
              TextButton.icon(
                key: const ValueKey('home_full_plan'),
                onPressed: () => widget.onOpenPlan(plan),
                icon: const Icon(Icons.edit_note_rounded, size: 18),
                label: const Text('查看与编辑完整计划'),
              )
            else
              IconButton(
                key: const ValueKey('home_full_plan'),
                tooltip: '查看与编辑完整计划',
                icon: const Icon(Icons.edit_note_rounded),
                onPressed: () => widget.onOpenPlan(plan),
              ),
          if (_undo.isNotEmpty)
            IconButton(
              tooltip: '撤销上次修改',
              onPressed: _restore,
              icon: const Icon(Icons.undo_rounded, size: 20),
            ),
          IconButton(
            tooltip: _list ? '切换卡片' : '切换列表',
            onPressed: () {
              AppHaptics.selection();
              setState(() => _preferredList = !_list);
            },
            icon: Icon(
              _list ? Icons.view_carousel_outlined : Icons.menu_rounded,
              size: 21,
            ),
          ),
          TextButton.icon(
            key: const ValueKey('home_adjust'),
            style: TextButton.styleFrom(
              backgroundColor: c.backgroundRaised,
              foregroundColor: c.text,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              visualDensity: VisualDensity.standard,
              minimumSize: const Size(72, 36),
              shape: const StadiumBorder(),
            ),
            icon: const Icon(Icons.tune_rounded, size: 17),
            onPressed: _adjust,
            label: const Text(
              '调整',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _exercises({required bool compact, required double cardHeight}) {
    final plan = _preview.plan;
    final input = _preview.checkIn;
    final list = _list;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _toolbar(compact: compact),
        if (plan != null)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: widget.panels != null ? 0 : (list ? 20 : 15),
            ),
            child: TrainingGallery(
              plan: plan,
              list: list,
              cardHeight: cardHeight,
              panels: widget.panels,
              compact: compact,
              onOpen: _openExercise,
              changed: _changed,
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.all(21),
            child: Text(input.highRiskMessage ?? '没有符合当前限制的动作。请调整时长或训练偏好。'),
          ),
        if (widget.panels == null && plan != null)
          TextButton.icon(
            onPressed: () => widget.onOpenPlan(plan),
            icon: const Icon(Icons.edit_note_rounded),
            label: const Text('查看与编辑完整计划'),
          ),
      ],
    );
  }

  TrainingCover _cover(double height) {
    final input = _preview.checkIn;
    return TrainingCover(
      date: widget.date,
      panels: widget.panels,
      height: height,
      minutes: input.availableMinutes,
      energy: input.energyLevel,
      plan: _preview.plan,
      scrubbing: _beforeDrag != null,
      onCalendar: widget.onCalendar,
      onAdjust: _adjust,
      meta: widget.meta,
      ruler: MinuteRuler(
        minutes: input.availableMinutes,
        onAdjust: _adjust,
        onBegin: () => setState(() => _beforeDrag = _preview.draft),
        onChanged: (value) {
          final initial = _beforeDrag;
          if (initial != null) {
            setState(() => _preview = _buildPreview(initial.retime(value)));
          }
        },
        onEnd: _finishTime,
      ),
    );
  }

  Widget _main(BoxConstraints box) {
    final c = context.colors;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final list = _list;
    final top = MediaQuery.paddingOf(context).top;
    // Keep the dose on each poster above the start button, even inside
    // the four-tab shell on a 320 × 640 screen.
    final compact = box.maxHeight - top < 570;
    final minCover = top + (compact ? 222 : 244);
    final rows = compact ? 68 + 48 + 22 : 75 + 55 + 36;
    final room = box.maxHeight - rows - 5 + 26;
    final cardHeight = math
        .min(
          math.min(box.maxWidth * .54, box.maxHeight * .287),
          room - minCover,
        )
        .clamp(compact ? 116.0 : 152.0, 248.0);
    final cover = (room - cardHeight).clamp(
      minCover,
      math.max(475.0, minCover),
    );
    final height = list
        ? math.min(cover.toDouble(), top + 267.0)
        : cover.toDouble();
    final paper = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _coach(compact: compact),
        Divider(indent: 21, endIndent: 21, height: 1, color: c.line),
        _exercises(compact: compact, cardHeight: cardHeight),
      ],
    );
    final content = SingleChildScrollView(
      controller: _scroll,
      key: const ValueKey('home_scroll'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.banner != null)
            SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: widget.banner,
              ),
            ),
          Stack(
            children: [
              AnnotatedRegion<SystemUiOverlayStyle>(
                value: SystemUiOverlayStyle.light.copyWith(
                  statusBarColor: Colors.transparent,
                ),
                child: _cover(height),
              ),
              Padding(
                padding: EdgeInsets.only(top: height - 26),
                child: Material(
                  color: c.background,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(26),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: reduced ? 1 : 0, end: 1),
                    duration: reduced
                        ? Duration.zero
                        : const Duration(milliseconds: 590),
                    curve: Curves.easeOutQuart,
                    child: paper,
                    builder: (_, t, child) => Opacity(
                      opacity: t,
                      child: Transform.translate(
                        offset: Offset(0, 22 * (1 - t)),
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                widget.information,
                const SizedBox(height: 18),
                widget.utilities,
              ],
            ),
          ),
        ],
      ),
    );
    if (top == 0) return content;
    return Stack(
      children: [
        content,
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: top,
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: _scroll,
              builder: (_, _) {
                if (_scroll.positions.length != 1 || _scroll.offset <= 0) {
                  return const SizedBox.shrink();
                }
                final onPaper = _scroll.offset + top >= height - 26;
                final color = onPaper ? c.background : Colors.black;
                final icons = onPaper && !c.isDark
                    ? SystemUiOverlayStyle.dark
                    : SystemUiOverlayStyle.light;
                return AnnotatedRegion<SystemUiOverlayStyle>(
                  value: icons.copyWith(statusBarColor: Colors.transparent),
                  child: ColoredBox(
                    color: color.withValues(
                      alpha: (_scroll.offset / 36).clamp(0, 1),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _start() {
    final c = context.colors;
    final plan = _preview.plan;
    if (plan == null) {
      return FilledButton(onPressed: _adjust, child: const Text('调整训练'));
    }
    final saved = widget.saved != null && _preview.draft.useSaved
        ? widget.saved
        : null;
    final savedTitle = saved?.title.trim();
    final button = IgnorePointer(
      ignoring: _beforeDrag != null,
      child: StartTrainingButton(
        key: const ValueKey('home_direct_start'),
        label: saved != null ? '继续今日计划' : '开始训练',
        subtitle: saved == null
            ? null
            : (savedTitle != null && savedTitle.isNotEmpty
                  ? savedTitle
                  : '今日训练'),
        onStart: widget.busy
            ? null
            : () {
                if (_enabled && _beforeDrag == null) {
                  widget.onStart(plan, _preview.checkIn);
                }
              },
      ),
    );
    if (saved == null || widget.onCancelSaved == null) {
      return button;
    }
    return Row(
      children: [
        Expanded(child: button),
        const SizedBox(width: 8),
        Tooltip(
          message: '取消今日计划',
          child: Material(
            color: c.panel,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: c.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const ValueKey('cancel_today_plan_button'),
              onTap: widget.busy ? null : () => widget.onCancelSaved!(saved),
              child: SizedBox(
                width: 52,
                height: 56,
                child: Icon(Icons.close_rounded, size: 20, color: c.muted),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _spread(
    BuildContext context,
    TrainingPanels panels,
    BoxConstraints box,
  ) {
    final c = context.colors;
    final plan = _preview.plan;
    final compact = box.maxHeight < 660;
    // The banner is the masthead of one page. Leave room for the first
    // distribution rows above the pinned coach and start action.
    final height = math
        .min(panels.width * .265, box.maxHeight * .29)
        .clamp(196.0, 240.0);
    final cardHeight = math
        .min(panels.width * .24, box.maxHeight - height - 170)
        .clamp(150.0, 240.0);
    final info = Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (plan != null) ...[
            _MuscleVolume(plan),
            Divider(height: 33, color: c.line),
          ],
          widget.information,
        ],
      ),
    );
    return Column(
      key: const ValueKey('home_wide_layout'),
      children: [
        Expanded(
          child: SingleChildScrollView(
            key: const ValueKey('home_scroll'),
            controller: _scroll,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.banner != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: SizedBox(width: panels.right, child: widget.banner),
                  ),
                Padding(
                  padding: EdgeInsets.only(
                    top: compact ? 6 : 12,
                    bottom: compact ? 0 : 4,
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: _cover(height),
                  ),
                ),
                _exercises(compact: compact, cardHeight: cardHeight),
                Divider(color: c.line, height: 25),
                Padding(
                  padding: const EdgeInsets.only(bottom: 24),
                  child: panels.layout(
                    context,
                    alignment: CrossAxisAlignment.start,
                    first: info,
                    second: Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: widget.utilities,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Divider(color: c.line, height: 1),
        panels.layout(
          context,
          alignment: CrossAxisAlignment.center,
          first: _coach(compact: compact || panels.left < 365),
          second: Padding(
            padding: const EdgeInsets.fromLTRB(8, 7, 0, 9),
            child: _start(),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final panels = widget.panels;
    return Scaffold(
      backgroundColor: context.colors.background,
      body: SafeArea(
        top: panels != null,
        child: Center(
          child: SizedBox(
            width: panels?.width ?? 650,
            child: panels != null
                ? LayoutBuilder(
                    builder: (context, box) => _spread(context, panels, box),
                  )
                : Column(
                    children: [
                      Expanded(
                        child: LayoutBuilder(builder: (_, box) => _main(box)),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 6, 20, 11),
                        child: _start(),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _MuscleVolume extends StatelessWidget {
  const _MuscleVolume(this.plan);
  final WorkoutPlan plan;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final groups = <String, int>{};
    for (final item in plan.exercises) {
      final target = item.isCardio ? '有氧' : item.primaryMuscle;
      groups[target] = (groups[target] ?? 0) + item.sets;
    }
    if (groups.isEmpty) return const SizedBox.shrink();
    final total = plan.totalSets;
    final scale = MediaQuery.textScalerOf(context);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppMotion.short;
    final numberStyle = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w700,
      height: 1.45,
      color: c.text,
      fontFeatures: AppTextStyles.tabular,
    );
    return Column(
      key: const ValueKey('home_distribution'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '训练分配',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: c.text,
                  ),
                ),
              ),
              Text(
                '共 $total 组',
                style: numberStyle.copyWith(
                  fontSize: 13,
                  color: c.textSecondary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
        // Each muscle has one baseline, even when the last item is cardio.
        // Keep the same order as the workout, including when the dial moves.
        for (final entry in groups.entries)
          Semantics(
            key: ValueKey('home_volume_${entry.key}'),
            label: '${entry.key}，${entry.value} 组',
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Row(
                children: [
                  SizedBox(
                    width: scale.scale(14) * 2.4,
                    child: Text(
                      entry.key,
                      style: numberStyle.copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TweenAnimationBuilder<double>(
                      duration: duration,
                      tween: Tween(end: total > 0 ? entry.value / total : 0.0),
                      curve: Curves.easeOutCubic,
                      builder: (context, share, _) => LinearProgressIndicator(
                        value: share,
                        minHeight: 5,
                        stopIndicatorRadius: 0,
                        borderRadius: BorderRadius.circular(3),
                        backgroundColor: c.lineStrong,
                        color: trainingOrange,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  SizedBox(
                    width: scale.scale(14) * 3.3,
                    child: Text(
                      '${entry.value} 组',
                      textAlign: TextAlign.right,
                      style: numberStyle,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
