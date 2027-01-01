import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../models/exercise_catalog.dart';
import '../../models/workout_plan.dart';
import '../../theme/app_theme.dart';
import '../../widgets/atlas_tile.dart';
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
    required this.carrying,
    required this.hovered,
    required this.canReplace,
    required this.onHover,
    required this.onDrop,
    required this.changed,
  });
  final WorkoutPlan plan;
  final bool list;
  final double cardHeight;
  final bool compact;
  final ValueChanged<int> onOpen;
  final bool carrying;
  final int? hovered;
  final bool canReplace;
  final ValueChanged<int?> onHover;
  final ValueChanged<int> onDrop;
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
    final active = index == widget.hovered;
    final selected = active && widget.canReplace;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final duration = reduced ? Duration.zero : AppMotion.short;
    final radius = BorderRadius.circular(widget.list ? 13 : 18);
    return DragTarget<String>(
      onWillAcceptWithDetails: (data) {
        if (data.data != 'kimo') return false;
        widget.onHover(index);
        return true;
      },
      onLeave: (_) => widget.onHover(null),
      onAcceptWithDetails: (_) => widget.onDrop(index),
      builder: (context, _, _) => AnimatedScale(
        duration: duration,
        scale: widget.carrying && !active && !reduced ? .95 : 1,
        child: AnimatedOpacity(
          opacity: widget.carrying && !active ? .62 : 1,
          duration: duration,
          child: AnimatedContainer(
            duration: duration,
            foregroundDecoration: BoxDecoration(
              borderRadius: radius,
              border: Border.all(
                width: 3,
                color: selected || widget.changed == index
                    ? trainingOrange
                    : active
                    ? Colors.grey
                    : Colors.transparent,
              ),
            ),
            child: Semantics(
              label: '第 ${index + 1} 个动作，${item.displayName}，${item.dose}',
              button: true,
              excludeSemantics: true,
              onTap: () => widget.onOpen(index),
              child: GestureDetector(
                key: ValueKey('home_exercise_$index'),
                onTap: () => widget.onOpen(index),
                behavior: HitTestBehavior.opaque,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    AnimatedSwitcher(
                      duration: reduced
                          ? Duration.zero
                          : const Duration(milliseconds: 390),
                      transitionBuilder: (child, animation) => AnimatedBuilder(
                        animation: animation,
                        child: child,
                        builder: (context, child) {
                          final t = Curves.easeOutCubic.transform(
                            animation.value,
                          );
                          final angle =
                              (1 - t) *
                              (animation.status == AnimationStatus.reverse
                                  ? -1.4
                                  : 1.4);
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
                            : _ExercisePoster(item: item, index: index),
                      ),
                    ),
                    if (active)
                      Positioned(
                        right: 10,
                        top: widget.list ? null : 10,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(18),
                            color: selected
                                ? trainingOrange
                                : Colors.grey.shade300,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 5,
                            ),
                            child: Text(
                              selected ? '松手替换' : '暂无替代',
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: Colors.black,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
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
  const _ExercisePoster({required this.item, required this.index});
  final WorkoutExercise item;
  final int index;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(18),
    child: Stack(
      fit: StackFit.expand,
      children: [
        _ExercisePhoto(item),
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
              child: _ExercisePhoto(item),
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

class _ExercisePhoto extends StatelessWidget {
  const _ExercisePhoto(this.item);
  final WorkoutExercise item;

  @override
  Widget build(BuildContext context) {
    final cell = switch (item.slug) {
      'lat_pulldown' ||
      'ex_cable_lat_pulldown_full_range_of_motion' => ('pull', 0),
      'ex_lever_seated_row' => ('pull', 1),
      'ex_assisted_pull_up' => ('pull', 2),
      'ex_cable_hammer_curl_with_rope' => ('pull', 3),
      'ex_dumbbell_bent_over_row' => ('pull', 4),
      'ex_dumbbell_hammer_curl' ||
      'ex_dumbbell_alternate_biceps_curl' => ('pull', 5),
      'ex_cable_pushdown_straight_arm_v_2' ||
      'ex_cable_straight_arm_pulldown' => ('pull_variations', 0),
      'ex_cable_seated_row' ||
      'ex_cable_low_seated_row' => ('pull_variations', 1),
      'ex_dumbbell_one_arm_bent_over_row' => ('pull_variations', 2),
      'ex_dumbbell_incline_row' => ('pull_variations', 3),
      'ex_lever_high_row' => ('pull_variations', 4),
      'ex_dumbbell_incline_curl' => ('pull_variations', 5),
      'leg_press' || 'ex_sled_45_leg_press' => ('training', 0),
      'machine_chest_press' || 'ex_lever_chest_press' => ('training', 1),
      'machine_leg_curl' || 'ex_lever_seated_leg_curl' => ('training', 2),
      'ex_dumbbell_seated_shoulder_press' ||
      'ex_dumbbell_bench_seated_press' => ('training', 3),
      'incline_treadmill_walk' ||
      'ex_walking_on_incline_treadmill' => ('training', 4),
      'push_up' => ('training', 5),
      'ex_low_glute_bridge_on_floor' => ('training', 6),
      'ex_dumbbell_lateral_raise' => ('training', 7),
      'ex_dead_bug' => ('training', 8),
      _ => null,
    };
    if (cell != null) {
      return AtlasTile(
        asset: 'assets/today/${cell.$1}.webp',
        columns: 3,
        rows: cell.$1 == 'training' ? 3 : 2,
        index: cell.$2,
        inset: 1.1,
      );
    }
    // Never illustrate an unfamiliar exercise with a different lift.
    if (catalogEntryForSlug(item.slug) == null &&
        !exerciseAssets.containsKey(item.slug)) {
      return const ColoredBox(
        color: Color(0xFF252526),
        child: Center(child: Icon(Icons.fitness_center, color: Colors.white54)),
      );
    }
    return ColorFiltered(
      colorFilter: const ColorFilter.matrix([
        .26,
        .64,
        .1,
        0,
        0,
        .26,
        .64,
        .1,
        0,
        0,
        .26,
        .64,
        .1,
        0,
        0,
        0,
        0,
        0,
        1,
        0,
      ]),
      child: ColoredBox(
        color: const Color(0xFFCECECE),
        child: Image.asset(
          resolveExerciseDetailEntry(item).thumbnailAsset,
          fit: BoxFit.contain,
          excludeFromSemantics: true,
        ),
      ),
    );
  }
}
