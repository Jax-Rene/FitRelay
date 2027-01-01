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
import '../../widgets/coach_companion.dart';
import '../../widgets/kimo_floating_chat.dart';
import '../../widgets/voice_hold_button.dart';
import '../../widgets/voice_record_sheet.dart';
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
    required this.split,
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
  final bool split;
  final Widget? banner;

  @override
  State<TodayBoard> createState() => _TodayBoardState();
}

class _TodayBoardState extends State<TodayBoard>
    with SingleTickerProviderStateMixin {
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
  final _surface = GlobalKey();
  final _scroll = ScrollController();
  final _avatar = GlobalKey();
  final _finger = ValueNotifier(Offset.zero);
  late final AnimationController _return;

  @override
  void initState() {
    super.initState();
    _return = AnimationController(vsync: this, duration: AppMotion.medium);
  }

  Offset? _anchor;
  int? _over;
  WorkoutExercise? _suggestion;
  bool _carrying = false;
  int _voiceSeq = 0;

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
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled) _voiceSeq++;
  }

  @override
  void dispose() {
    _noticeTimer?.cancel();
    _accentTimer?.cancel();
    _return.dispose();
    _finger.dispose();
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
    if (!_enabled || _undo.isEmpty || _carrying || _beforeDrag != null) return;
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

  Future<void> _adjust({String? transcript}) async {
    if (!_enabled || _carrying || _beforeDrag != null) return;
    final prior = _preview.draft;
    final result = await showModalBottomSheet<Adjustment>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: context.colors.panel,
      builder: (_) => TrainingAdjustment(
        initial: prior,
        preview: _buildPreview,
        transcript: transcript,
      ),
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

  Future<void> _voice() async {
    if (!_enabled) return;
    final seq = ++_voiceSeq;
    final text = await showVoiceRecordSheet(
      context,
      apiClient: widget.api,
      voiceService: widget.voice,
      prompt: '说说今天有多少时间、状态如何、想避开哪里',
    );
    if (mounted && seq == _voiceSeq) _transcript(text ?? '');
  }

  void _transcript(String text) {
    if (text.trim().isEmpty || !_enabled) return;
    _adjust(transcript: text.trim());
  }

  void _chat() {
    if (!_enabled) return;
    AppHaptics.selection();
    setState(() => _reaction++);
    showKimoChatSheet(context, store: widget.store, apiClient: widget.api);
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

  void _pickUp() {
    final avatar = _avatar.currentContext!.findRenderObject()! as RenderBox;
    final surface = _surface.currentContext!.findRenderObject()! as RenderBox;
    _anchor = surface.globalToLocal(
      avatar.localToGlobal(avatar.size.center(Offset.zero)),
    );
    _return.stop();
    _return.value = 0;
    _finger.value = _anchor!;
    AppHaptics.selection();
    setState(() => _carrying = true);
  }

  void _hover(int? index) {
    if (!_carrying || index == _over) return;
    if (index != null) AppHaptics.selection();
    setState(() {
      _over = index;
      _suggestion = index == null ? null : _candidate(index);
    });
  }

  void _drop(int index) {
    if (!_enabled || _over != index) return;
    final offer = _suggestion;
    if (offer != null) {
      _swap(index, offer);
    } else {
      _feedback('这个动作暂时没有合适的替代。');
    }
  }

  Future<void> _putDown() async {
    if (!mounted) return;
    setState(() {
      _carrying = false;
      _over = null;
      _suggestion = null;
    });
    if (!MediaQuery.disableAnimationsOf(context)) await _return.forward();
    if (mounted) setState(() => _anchor = null);
  }

  Future<void> _openExercise(int index) async {
    if (!_enabled || _carrying) return;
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
    if (_carrying) {
      if (_over == null) return '拖到动作上，移开就取消。';
      return _suggestion == null
          ? '当前没有合适的替代动作。'
          : '松手换成「${_suggestion!.displayName}」';
    }
    if (_beforeDrag != null) {
      return '${_preview.plan?.exercises.length ?? 0} 个动作 · ${_preview.plan?.totalSets ?? 0} 组';
    }
    return _note ?? '拖我到动作上，试试换一个。';
  }

  Widget _coach({required bool compact}) {
    final c = context.colors;
    final muted = c.textSecondary;
    return Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(12, 2, 14, 3)
          : const EdgeInsets.fromLTRB(13, 5, 15, 6),
      child: Row(
        children: [
          Draggable<String>(
            key: const ValueKey('home_kimo_drag'),
            data: 'kimo',
            dragAnchorStrategy: pointerDragAnchorStrategy,
            maxSimultaneousDrags: widget.busy || _beforeDrag != null ? 0 : 1,
            feedback: const SizedBox.shrink(),
            onDragStarted: _pickUp,
            onDragUpdate: (e) {
              final box =
                  _surface.currentContext?.findRenderObject() as RenderBox?;
              if (box != null) {
                _finger.value = box.globalToLocal(e.globalPosition);
              }
            },
            onDragEnd: (_) => _putDown(),
            child: GestureDetector(
              key: _avatar,
              onTap: _chat,
              behavior: HitTestBehavior.opaque,
              child: Semantics(
                label: '拖动 Kimo 到动作上替换，点按打开教练对话',
                button: true,
                excludeSemantics: true,
                child: Opacity(
                  opacity: _carrying ? .18 : 1,
                  child: SizedBox(
                    width: compact ? 57 : 66,
                    height: compact ? 56 : 64,
                    child: Stack(
                      alignment: Alignment.topCenter,
                      children: [
                        CoachCompanionAvatar(
                          size: compact ? 51 : 59,
                          mood: _reaction == 0
                              ? CoachMood.wave
                              : CoachMood.cheer,
                          triggerKey: _reaction,
                        ),
                        Positioned(
                          bottom: 0,
                          child: Row(
                            children: [
                              for (var i = 0; i < 3; i++)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  child: CircleAvatar(
                                    radius: 1.5,
                                    backgroundColor: c.muted,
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
                          color: _carrying ? c.text : muted,
                          fontWeight: _carrying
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
            label: '按住说话，上滑取消',
            child: HoldToTalkVoiceButton(
              key: const ValueKey('home_voice_orb'),
              apiClient: widget.api,
              voiceService: widget.voice,
              prompt: '说说今天有多少时间、状态如何、想避开哪里',
              enabled: !widget.busy,
              onTapFallback: _voice,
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
    final count = _preview.plan?.exercises.length ?? 0;
    return Padding(
      padding: compact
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

  Widget _main(BoxConstraints box) {
    final c = context.colors;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final plan = _preview.plan;
    final input = _preview.checkIn;
    final list = _list;
    final top = MediaQuery.paddingOf(context).top;
    // Keep the dose on each poster above the fixed handle, even inside
    // the four-tab shell on a 320 × 640 screen.
    final compact = box.maxHeight - top < 570;
    final minCover = top + (compact ? 213 : 235);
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
        _toolbar(compact: compact),
        if (plan != null)
          Padding(
            padding: EdgeInsets.symmetric(horizontal: list ? 20 : 15),
            child: TrainingGallery(
              plan: plan,
              list: list,
              cardHeight: cardHeight,
              compact: compact,
              carrying: _carrying,
              hovered: _over,
              canReplace: _suggestion != null,
              onHover: _hover,
              onDrop: _drop,
              onOpen: _openExercise,
              changed: _changed,
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.all(21),
            child: Text(input.highRiskMessage ?? '没有符合当前限制的动作。请调整时长或训练偏好。'),
          ),
        if (plan != null)
          TextButton.icon(
            onPressed: () => widget.onOpenPlan(plan),
            icon: const Icon(Icons.edit_note_rounded),
            label: const Text('查看与编辑完整计划'),
          ),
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
                child: TrainingCover(
                  date: widget.date,
                  height: height,
                  minutes: input.availableMinutes,
                  energy: input.energyLevel,
                  plan: plan,
                  scrubbing: _beforeDrag != null,
                  onCalendar: widget.onCalendar,
                  onAdjust: _adjust,
                  ruler: MinuteRuler(
                    minutes: input.availableMinutes,
                    onAdjust: _adjust,
                    onBegin: () => setState(() => _beforeDrag = _preview.draft),
                    onChanged: (value) {
                      final initial = _beforeDrag;
                      if (initial != null) {
                        setState(
                          () => _preview = _buildPreview(initial.retime(value)),
                        );
                      }
                    },
                    onEnd: _finishTime,
                  ),
                ),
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
          if (!widget.split)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
              child: widget.utilities,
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

  @override
  Widget build(BuildContext context) {
    final plan = _preview.plan;
    final c = context.colors;
    final main = Column(
      children: [
        Expanded(child: LayoutBuilder(builder: (_, box) => _main(box))),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 11),
          child: plan == null
              ? FilledButton(onPressed: _adjust, child: const Text('调整训练'))
              : IgnorePointer(
                  ignoring: _beforeDrag != null || _carrying,
                  child: PullToTrain(
                    onStart: widget.busy
                        ? null
                        : () {
                            if (_enabled && !_carrying && _beforeDrag == null) {
                              widget.onStart(plan, _preview.checkIn);
                            }
                          },
                  ),
                ),
        ),
      ],
    );
    return Scaffold(
      backgroundColor: c.background,
      body: SafeArea(
        top: widget.split,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: widget.split ? 1120 : 650),
            child: Stack(
              key: _surface,
              fit: StackFit.expand,
              children: [
                if (widget.split)
                  Row(
                    key: const ValueKey('home_wide_layout'),
                    children: [
                      Expanded(child: main),
                      Expanded(
                        child: SafeArea(
                          bottom: false,
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(24),
                            child: widget.utilities,
                          ),
                        ),
                      ),
                    ],
                  )
                else
                  main,
                if (_anchor != null)
                  IgnorePointer(
                    child: _DragOverlay(
                      start: _anchor!,
                      finger: _finger,
                      returning: _return,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DragOverlay extends StatelessWidget {
  const _DragOverlay({
    required this.start,
    required this.finger,
    required this.returning,
  });
  final Offset start;
  final ValueNotifier<Offset> finger;
  final Animation<double> returning;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: AnimatedBuilder(
        animation: Listenable.merge([finger, returning]),
        child: const CoachCompanionAvatar(size: 76),
        builder: (_, child) {
          final t = Curves.easeOutCubic.transform(returning.value);
          final end = Offset.lerp(finger.value, start, t)!;
          return Stack(
            children: [
              if (t == 0)
                Positioned.fill(child: CustomPaint(painter: _Rope(start, end))),
              Positioned(
                left: end.dx - 38,
                top: end.dy - 83 + 48 * t,
                child: Opacity(
                  opacity: 1 - t,
                  child: Transform.rotate(
                    angle: ((end.dx - start.dx) * .001).clamp(-.15, .15),
                    child: child,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Rope extends CustomPainter {
  const _Rope(this.start, this.end);
  final Offset start;
  final Offset end;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(start.dx, start.dy)
      ..quadraticBezierTo(
        (start.dx + end.dx) / 2,
        math.max(start.dy, end.dy) + 38,
        end.dx,
        end.dy,
      );
    final paint = Paint()..color = trainingOrange;
    for (final contour in path.computeMetrics()) {
      for (var d = 0.0; d < contour.length; d += 8) {
        canvas.drawCircle(contour.getTangentForOffset(d)!.position, 1.6, paint);
      }
    }
    canvas.drawCircle(end, 8, Paint()..color = Colors.white);
    canvas.drawCircle(end, 6, paint);
  }

  @override
  bool shouldRepaint(_Rope old) => old.end != end || old.start != start;
}
