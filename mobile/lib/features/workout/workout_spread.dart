part of 'workout_screen.dart';

/// One workout surface. The queue belongs to the whole session, including
/// rest, while the preview and the controls always refer to the same slot.
extension _WorkoutSpread on _WorkoutScreenState {
  Widget _spread(BuildContext context, TrainingPanels panels, Widget stage) {
    final c = context.colors;
    final resting = _restActive && _restFullScreen;
    return Center(
      child: SizedBox(
        key: const ValueKey('workout_wide_layout'),
        width: panels.width,
        child: LayoutBuilder(
          builder: (context, box) {
            final short = box.maxHeight < 630;
            final tight = box.maxHeight < 780;
            final total = _totalPlannedSets;
            return Column(
              children: [
                if (!resting)
                  panels.layout(
                    context,
                    alignment: CrossAxisAlignment.center,
                    first: Row(
                      children: [
                        IconButton(
                          key: const ValueKey('workout_minimize_button'),
                          tooltip: '收起训练',
                          onPressed: _minimizeWorkout,
                          icon: const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 28,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            _plan.title,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 18,
                              color: c.text,
                            ),
                          ),
                        ),
                      ],
                    ),
                    second: Row(
                      children: [
                        Expanded(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: Row(
                              children: [
                                Icon(
                                  Icons.timer_outlined,
                                  color: c.muted,
                                  size: 17,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  _formatElapsed(_elapsedSeconds),
                                  style: TextStyle(
                                    color: c.text,
                                    fontSize: 17,
                                    fontWeight: FontWeight.w800,
                                    fontFeatures: AppTextStyles.tabular,
                                  ),
                                ),
                                const SizedBox(width: 16),
                                Text(
                                  '已完成 $_completedSets / $total 组',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: c.textSecondary,
                                    fontFeatures: AppTextStyles.tabular,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _requestFinish,
                          child: const Text('结束'),
                        ),
                      ],
                    ),
                  ),
                SizedBox(height: resting ? 10 : 4),
                if (_exercises.length > 1)
                  SizedBox(
                    key: const ValueKey('workout_sequence'),
                    height: short
                        ? 55
                        : tight
                        ? 84
                        : 112,
                    child: _sequence(context, panels, short),
                  ),
                SizedBox(height: tight ? 8 : 18),
                Expanded(
                  child: panels.layout(
                    context,
                    first: _instruction(c, short),
                    second: stage,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _instruction(AppPalette c, bool short) {
    final entry = exerciseCoverAsset(_exercise.slug) == null
        ? null
        : resolveExerciseDetailEntry(_exercise);
    final cue = _exercise.cue.trim();
    return LayoutBuilder(
      builder: (context, box) {
        final height = math
            .min(box.maxWidth * .93, box.maxHeight * .63)
            .clamp(short ? 184.0 : 248.0, 480.0);
        return SingleChildScrollView(
          key: ValueKey('instruction_$_exerciseIndex'),
          primary: false,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(0, box.maxHeight - 16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Tooltip(
                  key: const ValueKey('workout_instruction'),
                  message: '查看$_exerciseDisplayName动作详情',
                  child: InkWell(
                    onTap: _openCurrentExerciseDetail,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _exerciseDisplayName,
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: short ? 21 : 26,
                              height: 1.2,
                              color: c.text,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.open_in_full_rounded,
                          size: 18,
                          color: c.muted,
                        ),
                      ],
                    ),
                  ),
                ),
                SizedBox(height: short ? 8 : 16),
                SizedBox(
                  height: height,
                  child: entry != null && !_restActive
                      ? AnimatedExercisePreview(
                          key: ValueKey(entry.slug),
                          entry: entry,
                        )
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: ExerciseCover(_exercise),
                        ),
                ),
                if (cue.isNotEmpty) ...[
                  SizedBox(height: short ? 10 : 18),
                  Text(
                    cue,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.5,
                      color: c.textSecondary,
                    ),
                  ),
                ],
                if (box.maxHeight >= 636 && !short) ...[
                  const SizedBox(height: 26),
                  _setReference(c),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  // The preview stays useful between sets, without treating a suggested
  // weight as a previous performance. A slot can occur twice in one plan.
  Widget _setReference(AppPalette c) {
    final last = _lastLoggedSetForSlot(_exerciseIndex);
    final target = _exercise.isTimed
        ? formatSetDuration(_exercise.timedSeconds(_exercise.initialReps))
        : _exercise.repsLabel;
    final load = last != null && last.loadKg > 0
        ? '${_fmtWeight(last.loadKg)} kg × '
        : '';
    final dose = last?.durationSeconds;
    Widget line(String label, String value, {bool recorded = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Text(label, style: TextStyle(color: c.textSecondary, fontSize: 13)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: TextStyle(
                fontFeatures: AppTextStyles.tabular,
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: recorded ? c.sage : c.text,
              ),
            ),
          ),
        ],
      ),
    );
    return Column(
      key: const ValueKey('workout_set_reference'),
      children: [
        Divider(height: 1, color: c.line),
        line('计划目标', '${_exercise.sets} 组 × $target'),
        if (_currentRest > 0) line('组间休息', formatSetDuration(_currentRest)),
        if (last != null)
          line(
            '上一组记录',
            '$load${dose != null && dose > 0 ? formatSetDuration(dose) : "${last.reps} 次"}',
            recorded: true,
          ),
      ],
    );
  }

  Widget _sequence(BuildContext context, TrainingPanels panels, bool short) {
    final n = _exercises.length;
    Widget run(int first, int length) => LayoutBuilder(
      builder: (context, bounds) {
        final minWidth = short ? 106.0 : 118.0;
        final visible = (bounds.maxWidth / minWidth).floor().clamp(1, length);
        final width = bounds.maxWidth / visible;
        final selected = (_exerciseIndex - first).clamp(0, length - 1);
        return _ExerciseStrip(
          first: first,
          length: length,
          width: width,
          selected: selected,
          item: (index) => _queueCard(context, index, short, width),
        );
      },
    );
    if (panels.hinged) {
      final left = (n * panels.left / panels.width).round().clamp(1, n - 1);
      return panels.layout(
        context,
        first: run(0, left),
        second: run(left, n - left),
      );
    }
    return run(0, n);
  }

  Widget _queueCard(BuildContext context, int index, bool short, double width) {
    final c = context.colors;
    final item = _exercises[index];
    final selected = index == _exerciseIndex;
    final done = _completedSetsForSlot(index);
    final complete = done >= item.sets;
    final locked = _adjusting || _finishing || _minimizing || _restFullScreen;
    final skipped = !complete && _skippedIndices.contains(index);
    final progress = skipped ? '已跳过' : '$done / ${item.sets} 组';
    final name = exerciseDisplayName(item.slug, fallbackName: item.name);
    final narrow = short || width < 170;
    final VoidCallback? callback = locked
        ? null
        : selected
        ? _openCurrentExerciseDetail
        : () => _switchExercise(index);
    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: '第 ${index + 1} 个动作，$name，$progress，${_slotMetric(index)}',
      onTap: callback,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Material(
          color: selected ? c.accentSoft : c.panel,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: selected ? c.accent : c.line,
              width: selected ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('workout_queue_$index'),
            onTap: callback,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (narrow) ...[
                  ExerciseCover(item),
                  ColoredBox(
                    color: Colors.black.withValues(alpha: selected ? .43 : .66),
                  ),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  child: Row(
                    children: [
                      if (!narrow) ...[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(9),
                          child: SizedBox(
                            width: math.min(86, width * .31),
                            height: 88,
                            child: ExerciseCover(item),
                          ),
                        ),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                maxLines: short ? 1 : 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                  height: 1.2,
                                  color: narrow ? Colors.white : c.text,
                                ),
                              ),
                            ),
                            SizedBox(height: short ? 2 : 6),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                progress,
                                style: TextStyle(
                                  fontSize: short ? 11 : 13,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: AppTextStyles.tabular,
                                  color: narrow
                                      ? Colors.white
                                      : c.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (complete)
                        Icon(
                          Icons.check_circle_rounded,
                          size: 16,
                          color: c.sage,
                        ),
                    ],
                  ),
                ),
                if (selected && narrow)
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: ColoredBox(
                      color: c.accent,
                      child: const SizedBox(height: 4, width: double.infinity),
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

/// In long plans keep the active movement visible without recentering the
/// user's scroll on every timer tick or weight change.
class _ExerciseStrip extends StatefulWidget {
  const _ExerciseStrip({
    required this.first,
    required this.length,
    required this.width,
    required this.selected,
    required this.item,
  });
  final int first;
  final int length;
  final double width;
  final int selected;
  final Widget Function(int) item;

  @override
  State<_ExerciseStrip> createState() => _ExerciseStripState();
}

class _ExerciseStripState extends State<_ExerciseStrip> {
  final _controller = ScrollController(keepScrollOffset: false);

  @override
  void initState() {
    super.initState();
    _revealSelection(animate: false);
  }

  @override
  void didUpdateWidget(_ExerciseStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected ||
        widget.width != oldWidget.width ||
        widget.length != oldWidget.length) {
      _revealSelection(animate: widget.selected != oldWidget.selected);
    }
  }

  void _revealSelection({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients) return;
      final p = _controller.position;
      final left = widget.selected * widget.width;
      final right = left + widget.width;
      if (left >= p.pixels && right <= p.pixels + p.viewportDimension) return;
      final offset = (left + (widget.width - p.viewportDimension) / 2).clamp(
        p.minScrollExtent,
        p.maxScrollExtent,
      );
      if (!animate || MediaQuery.disableAnimationsOf(context)) {
        _controller.jumpTo(offset);
      } else {
        _controller.animateTo(
          offset,
          duration: AppMotion.short,
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListView.builder(
    controller: _controller,
    itemExtent: widget.width,
    scrollDirection: Axis.horizontal,
    itemCount: widget.length,
    itemBuilder: (_, index) => widget.item(widget.first + index),
  );
}
