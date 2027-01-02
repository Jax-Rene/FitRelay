import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/workout_plan.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/exercise_cover.dart';
import 'today_plan.dart';
import 'workout_controls.dart';

class TrainingGallery extends StatefulWidget {
  const TrainingGallery({
    super.key,
    required this.plan,
    required this.list,
    required this.cardHeight,
    required this.compact,
    required this.onOpen,
    required this.changed,
    this.panels,
  });
  final WorkoutPlan plan;
  final bool list;
  final TrainingPanels? panels;
  final double cardHeight;
  final bool compact;
  final ValueChanged<int> onOpen;
  final int? changed;

  @override
  State<TrainingGallery> createState() => _TrainingGalleryState();
}

class _TrainingGalleryState extends State<TrainingGallery> {
  final _pages = PageController(viewportFraction: .5, keepPage: false);
  int _page = 0;

  @override
  void didUpdateWidget(covariant TrainingGallery old) {
    super.didUpdateWidget(old);
    if (widget.list != old.list) _page = 0;
    _page = math.min(_page, math.max(0, widget.plan.exercises.length - 2));
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Widget _tile(int index) {
    final item = widget.plan.exercises[index];
    final reduced = MediaQuery.disableAnimationsOf(context);
    final radius = BorderRadius.circular(widget.list ? 13 : 18);
    return Semantics(
      label: '第 ${index + 1} 个动作，${item.displayName}，${item.dose}',
      hint: '查看示范或更换动作',
      button: true,
      excludeSemantics: true,
      onTap: () => widget.onOpen(index),
      child: GestureDetector(
        key: ValueKey('home_exercise_$index'),
        onTap: () => widget.onOpen(index),
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: reduced ? Duration.zero : AppMotion.short,
          foregroundDecoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              width: 2,
              color: widget.changed == index
                  ? trainingOrange
                  : Colors.transparent,
            ),
          ),
          child: AnimatedSwitcher(
            duration: reduced
                ? Duration.zero
                : const Duration(milliseconds: 390),
            transitionBuilder: (child, animation) => AnimatedBuilder(
              animation: animation,
              child: child,
              builder: (context, child) {
                final t = Curves.easeOutCubic.transform(animation.value);
                final angle =
                    (1 - t) *
                    (animation.status == AnimationStatus.reverse ? -1.4 : 1.4);
                return Opacity(
                  opacity: t,
                  child: Transform(
                    alignment: Alignment.center,
                    transform: Matrix4.identity()
                      ..setEntry(3, 2, .0015)
                      ..rotateY(angle),
                    child: child,
                  ),
                );
              },
            ),
            child: KeyedSubtree(
              key: ValueKey(item.slug),
              child: widget.list
                  ? _ExerciseRow(item: item)
                  : _ExercisePoster(
                      item: item,
                      index: index,
                      wide: widget.panels != null,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final count = widget.plan.exercises.length;
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (widget.panels case final panels?) {
      const gap = 12.0;
      final left = panels.left;
      final right = panels.right;
      final list = widget.list;
      int capacity(double width) =>
          list ? 1 : ((width + gap) / 130).floor().clamp(1, 6);
      final columns = list
          ? 2
          : panels.hinged
          ? capacity(left) + capacity(right)
          : capacity(panels.width);
      final rows = <Widget>[];
      // Balance short final rows and keep a physical hinge in a gutter.
      for (int start = 0; start < count;) {
        final remaining = count - start;
        final n = (remaining / (remaining / columns).ceil()).ceil();
        final split = panels.hinged || list;
        final before = !split
            ? n
            : n == 1
            ? 1
            : (n * left / (left + right))
                  .round()
                  .clamp(
                    math.max(1, n - capacity(right)),
                    math.min(n - 1, capacity(left)),
                  )
                  .toInt();
        Widget group(int first, int length) => Row(
          crossAxisAlignment: list
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.stretch,
          children: [
            for (int j = 0; j < length; j++) ...[
              if (j > 0) const SizedBox(width: gap),
              Expanded(child: _tile(first + j)),
            ],
          ],
        );
        final w = (panels.width - (n - 1) * gap) / n;
        if (start > 0) {
          rows.add(
            list
                ? Divider(height: 1, color: c.line)
                : const SizedBox(height: gap),
          );
        }
        rows.add(
          SizedBox(
            height: list ? null : (w * 1.18).clamp(150.0, widget.cardHeight),
            child: split
                ? Row(
                    crossAxisAlignment: list
                        ? CrossAxisAlignment.start
                        : CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(width: left, child: group(start, before)),
                      SizedBox(width: panels.gap),
                      Expanded(child: group(start + before, n - before)),
                    ],
                  )
                : group(start, n),
          ),
        );
        start += n;
      }
      return Column(
        key: ValueKey(list ? 'home_exercise_list' : 'home_exercise_grid'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      );
    }
    if (widget.list) {
      return Column(
        key: const ValueKey('home_exercise_list'),
        children: [
          for (var i = 0; i < count; i++) ...[
            if (i > 0) Divider(height: 1, indent: 80, color: c.line),
            _tile(i),
          ],
        ],
      );
    }
    return Column(
      children: [
        SizedBox(
          height: widget.cardHeight,
          child: count == 1
              ? Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: _tile(0),
                )
              : PageView.builder(
                  key: const ValueKey('home_exercise_gallery'),
                  controller: _pages,
                  padEnds: false,
                  itemCount: count,
                  onPageChanged: (page) => setState(() => _page = page),
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: _tile(i),
                  ),
                ),
        ),
        SizedBox(
          height: widget.compact ? 22 : 36,
          child: count < 3
              ? null
              : Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < count - 1; i++)
                      Flexible(
                        child: Semantics(
                          label: '查看第 ${i + 1}、${i + 2} 个动作',
                          button: true,
                          selected: i == _page,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () => reduced
                                ? _pages.jumpToPage(i)
                                : _pages.animateToPage(
                                    i,
                                    duration: AppMotion.medium,
                                    curve: Curves.easeOutCubic,
                                  ),
                            child: SizedBox(
                              width: 33,
                              height: 36,
                              child: Center(
                                child: AnimatedContainer(
                                  width: 22,
                                  height: 3,
                                  duration: reduced
                                      ? Duration.zero
                                      : AppMotion.short,
                                  decoration: BoxDecoration(
                                    color: i == _page
                                        ? trainingOrange
                                        : c.text.withValues(alpha: .14),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _ExercisePoster extends StatelessWidget {
  const _ExercisePoster({
    required this.item,
    required this.index,
    required this.wide,
  });
  final WorkoutExercise item;
  final int index;
  final bool wide;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(18),
    child: Stack(
      fit: StackFit.expand,
      children: [
        ExerciseCover(item, alignment: Alignment(0, wide ? -.88 : -.4)),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x4C000000),
                Colors.transparent,
                Color(0xF3060607),
              ],
              stops: [0, .30, 1],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(13, 10, 11, 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                (index + 1).toString().padLeft(2, '0'),
                textScaler: TextScaler.noScaling,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontStyle: FontStyle.italic,
                  fontWeight: FontWeight.w900,
                  shadows: [Shadow(blurRadius: 6, color: Colors.black54)],
                ),
              ),
              const Spacer(),
              Flexible(
                flex: 2,
                fit: FlexFit.loose,
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Text(
                    item.displayName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      height: 1.2,
                      fontSize: 17,
                      letterSpacing: -.25,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 5),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  item.dose,
                  style: const TextStyle(
                    fontSize: 14,
                    color: Color(0xFFF2F2F0),
                    fontWeight: FontWeight.w600,
                    fontFeatures: AppTextStyles.tabular,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _ExerciseRow extends StatelessWidget {
  const _ExerciseRow({required this.item});
  final WorkoutExercise item;
  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final large =
        MediaQuery.textScalerOf(context).scale(14) > 19 ||
        MediaQuery.sizeOf(context).width < 360;
    final dose = Text(
      item.dose,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: c.textSecondary,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          SizedBox(
            width: 68,
            height: 55,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: ExerciseCover(item),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.displayName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 3),
                if (large)
                  dose
                else
                  Text(
                    item.primaryMuscle,
                    style: TextStyle(fontSize: 12, color: c.textSecondary),
                  ),
              ],
            ),
          ),
          if (!large) ...[const SizedBox(width: 8), dose],
          const SizedBox(width: 6),
          Icon(Icons.chevron_right_rounded, color: c.muted, size: 17),
        ],
      ),
    );
  }
}
