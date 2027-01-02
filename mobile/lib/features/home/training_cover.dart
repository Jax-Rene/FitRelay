import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../models/workout_plan.dart';
import '../../theme/app_theme.dart';
import '../../widgets/adaptive_layout.dart';
import 'today_plan.dart';
import 'workout_controls.dart';

({String title, String headline}) _heading(WorkoutPlan? plan) {
  if (plan == null) return (title: '今天的训练', headline: 'TODAY');
  if (plan.trainingStyle case final style?) {
    return (
      title: style.title,
      headline: style == TrainingStyle.matPilates ? 'PILATES' : 'CORE',
    );
  }
  final muscles = plan.exercises.map((item) => item.primaryMuscle).toSet();
  final cardio = muscles.remove('有氧');
  if (muscles.isEmpty) return (title: '有氧训练', headline: 'CARDIO');
  if (muscles.contains('背部') && muscles.every(const {'背部', '二头'}.contains)) {
    return (
      title: muscles.contains('二头') ? '背部与二头' : '背部专项',
      headline: 'PULL DAY',
    );
  }
  if (muscles.every(const {'胸部', '肩部', '三头'}.contains)) {
    return (title: muscles.join('与'), headline: 'PUSH DAY');
  }
  if (muscles.length == 1 && muscles.first == '核心') {
    return (title: '核心训练', headline: 'CORE');
  }
  if (muscles.contains('腿部') && muscles.every(const {'腿部', '核心'}.contains)) {
    return (title: '下肢力量', headline: 'LEG DAY');
  }
  if (!muscles.contains('腿部') && !muscles.contains('全身')) {
    return (title: cardio ? '上肢与有氧' : '上肢力量', headline: 'UPPER');
  }
  return (title: cardio ? '全身力量与有氧' : '全身力量', headline: 'FULL BODY');
}

class TrainingCover extends StatelessWidget {
  const TrainingCover({
    super.key,
    required this.date,
    required this.height,
    required this.minutes,
    required this.energy,
    required this.plan,
    required this.scrubbing,
    required this.onCalendar,
    required this.onAdjust,
    required this.ruler,
    this.meta = const [],
    this.panels,
  });
  final DateTime date;
  final double height;
  final int minutes;
  final int energy;
  final WorkoutPlan? plan;
  final bool scrubbing;
  final VoidCallback onCalendar;
  final VoidCallback onAdjust;
  final Widget ruler;
  final List<String> meta;
  final TrainingPanels? panels;

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final fade = reduced ? Duration.zero : const Duration(milliseconds: 210);
    final heading = _heading(plan);
    final dark = context.colors.isDark;
    final top = MediaQuery.paddingOf(context).top;
    final compact = height - top < 288;
    final wide = panels != null;
    final inset = wide ? (height >= 214 ? 24.0 : 18.0) : 21.0;
    final bottomInset = wide ? (height * .042).roundToDouble() : 0.0;
    final left = panels?.left;
    final right = panels?.right;
    final gap = panels?.gap ?? 0;
    final day = '一二三四五六日'[date.weekday - 1];
    final label = '${date.month} 月 ${date.day} 日 · 周$day';
    final total = plan?.totalSets ?? 0;
    const white = TextStyle(
      color: Colors.white,
      fontWeight: FontWeight.w700,
      fontFeatures: AppTextStyles.tabular,
    );
    return SizedBox(
      height: height,
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color(0xFF111112)),
            TweenAnimationBuilder<double>(
              tween: Tween(begin: reduced ? 1 : 1.12, end: 1),
              duration: reduced
                  ? Duration.zero
                  : const Duration(milliseconds: 1450),
              curve: Curves.easeOutQuart,
              builder: (_, scale, child) => Transform.scale(
                scale: scale,
                alignment: wide
                    ? const Alignment(.23, -1)
                    : const Alignment(.23, -.3),
                child: child,
              ),
              child: Image.asset(
                wide ? 'assets/today/panorama.webp' : 'assets/today/cover.webp',
                fit: BoxFit.cover,
                alignment: wide
                    ? Alignment.topCenter
                    : const Alignment(0, -.32),
                excludeFromSemantics: true,
              ),
            ),
            if (wide)
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0x84000000),
                      Colors.transparent,
                      Color(0xC4000000),
                    ],
                    stops: [0, .43, 1],
                  ),
                ),
              )
            else
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0xB3000000),
                      Color(0x09000000),
                      Color(0x17000000),
                      Color(0x9D040404),
                      Color(0xFF070707),
                    ],
                    stops: [0, .32, .46, .71, .97],
                  ),
                ),
              ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomLeft,
                  end: Alignment.topRight,
                  colors: [Color(0xA3000000), Colors.transparent],
                  stops: [.15, .77],
                ),
              ),
            ),
            AnimatedContainer(
              duration: fade,
              color: Colors.black.withValues(
                alpha: scrubbing ? (wide ? .57 : .71) : 0,
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                inset,
                top + (wide ? 4 : 3),
                wide ? inset : 18,
                0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AnimatedOpacity(
                    duration: fade,
                    opacity: !wide && scrubbing ? .13 : 1,
                    child: Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                children: [
                                  SvgPicture.string(
                                    '<svg viewBox="0 0 35 27"><path fill="#FF6629" d="M1 25 10 2h24l-2.7 6.5H15.6L9 25ZM14 25l5.3-13.5H30l-2.4 6.1h-4L20.7 25Z"/></svg>',
                                    width: 26,
                                    height: 22,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    'FitRelay',
                                    style: white.copyWith(
                                      fontSize: wide ? 21 : 23,
                                      height: 1.15,
                                      fontWeight: FontWeight.w900,
                                      fontStyle: FontStyle.italic,
                                      letterSpacing: -1.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: TextButton(
                              onPressed: onCalendar,
                              style: TextButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                minimumSize: const Size(48, 48),
                              ),
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  label,
                                  style: white.copyWith(
                                    fontSize: 12.5,
                                    letterSpacing: .25,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: dark ? '切换浅色' : '切换深色',
                          onPressed: () {
                            AppHaptics.selection();
                            AppThemeController.setMode(
                              dark ? ThemeMode.light : ThemeMode.dark,
                            );
                          },
                          padding: EdgeInsets.zero,
                          icon: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: .42),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white24),
                            ),
                            child: Icon(
                              dark
                                  ? Icons.light_mode_outlined
                                  : Icons.dark_mode_outlined,
                              color: Colors.white,
                              size: 18,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (meta.isNotEmpty)
                    AnimatedOpacity(
                      duration: fade,
                      opacity: !wide && scrubbing ? .13 : 1,
                      child: Padding(
                        padding: EdgeInsets.only(
                          right: wide ? (right ?? 0) + gap : 0,
                        ),
                        child: SizedBox(
                          height: wide ? 18 : (compact ? 18 : 20),
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                meta.join(' · '),
                                key: const ValueKey('home_top_meta'),
                                maxLines: 1,
                                style: white.copyWith(
                                  color: Colors.white.withValues(alpha: .78),
                                  fontSize: wide ? 12 : 11.5,
                                  fontWeight: FontWeight.w500,
                                  height: 1.25,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  const Spacer(),
                  Padding(
                    padding: EdgeInsets.only(right: (right ?? 0) + gap),
                    child: AnimatedOpacity(
                      opacity: !wide && scrubbing ? 0 : 1,
                      duration: fade,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            height: wide
                                ? 20
                                : compact
                                ? 22
                                : 26,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                children: [
                                  Transform(
                                    transform: Matrix4.skewX(-.29),
                                    child: Row(
                                      children: [
                                        for (int i = 0; i < 3; i++)
                                          const Padding(
                                            padding: EdgeInsets.only(right: 3),
                                            child: ColoredBox(
                                              color: trainingOrange,
                                              child: SizedBox(
                                                width: 4,
                                                height: 13,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 7),
                                  Text(
                                    heading.title,
                                    style: white.copyWith(
                                      fontSize: wide
                                          ? 15
                                          : compact
                                          ? 16
                                          : 18,
                                      letterSpacing: 1,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          SizedBox(
                            height: wide
                                ? 3
                                : compact
                                ? 5
                                : 9,
                          ),
                          _Nameplate(
                            key: ValueKey(heading.headline),
                            title: heading.headline,
                            maxHeight: wide
                                ? height * .18
                                : height - top < 235
                                ? 39
                                : compact
                                ? 45
                                : 63,
                          ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(
                    height: wide
                        ? height * .025
                        : compact
                        ? 5
                        : 11,
                  ),
                  Padding(
                    padding: EdgeInsets.only(right: (right ?? 0) + gap),
                    child: Row(
                      children: [
                        GestureDetector(
                          onTap: onAdjust,
                          behavior: HitTestBehavior.opaque,
                          child: SizedBox(
                            height: 48,
                            width: minutes > 99 ? 88 : 72,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text.rich(
                                TextSpan(
                                  children: [
                                    TextSpan(
                                      text: '$minutes',
                                      style: white.copyWith(
                                        fontSize: wide ? 30 : 35,
                                        height: 1.05,
                                        color: scrubbing
                                            ? trainingOrange
                                            : Colors.white,
                                        fontWeight: FontWeight.w900,
                                        letterSpacing: -1.1,
                                      ),
                                    ),
                                    TextSpan(
                                      text: ' 分钟',
                                      style: white.copyWith(fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(child: ruler),
                        if (!wide) ...[
                          const SizedBox(width: 10),
                          GestureDetector(
                            onTap: onAdjust,
                            behavior: HitTestBehavior.opaque,
                            child: SizedBox(
                              width: 52,
                              height: 48,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      '$total 组',
                                      style: white.copyWith(fontSize: 16),
                                    ),
                                    Text(
                                      energy <= 2
                                          ? '低强度'
                                          : energy >= 4
                                          ? '高强度'
                                          : '中等强度',
                                      style: white.copyWith(
                                        color: Colors.white70,
                                        fontSize: 11.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  SizedBox(
                    height: wide
                        ? bottomInset
                        : compact
                        ? 31
                        : 36,
                  ),
                ],
              ),
            ),
            if (left != null && plan != null)
              Positioned(
                left: left + gap + inset,
                right: inset,
                bottom: bottomInset,
                child: IgnorePointer(
                  ignoring: scrubbing,
                  child: AnimatedOpacity(
                    duration: fade,
                    opacity: scrubbing ? 0 : 1,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: onAdjust,
                        child: SizedBox(
                          height: 48,
                          child: FittedBox(
                            alignment: Alignment.centerRight,
                            fit: BoxFit.scaleDown,
                            child: Row(
                              children: [
                                for (final pair in [
                                  ('${plan!.exercises.length}', '动作'),
                                  ('$total', '组'),
                                ]) ...[
                                  Text(
                                    pair.$1,
                                    style: white.copyWith(
                                      fontSize: 28,
                                      height: 1,
                                      fontWeight: FontWeight.w900,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    pair.$2,
                                    style: white.copyWith(fontSize: 13),
                                  ),
                                  const SizedBox(width: 18),
                                ],
                                for (int j = 0; j < 3; j++)
                                  Container(
                                    height: 8.0 + 5 * j,
                                    width: 4,
                                    margin: EdgeInsets.only(
                                      right: 3,
                                      top: 10.0 - 5 * j,
                                    ),
                                    color:
                                        j == 0 ||
                                            (j == 1 && energy > 2) ||
                                            energy >= 4
                                        ? trainingOrange
                                        : Colors.white38,
                                  ),
                                const SizedBox(width: 5),
                                Text(
                                  energy <= 2
                                      ? '低强度'
                                      : energy >= 4
                                      ? '高强度'
                                      : '中等强度',
                                  style: white.copyWith(fontSize: 13),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (plan case final current? when current.exercises.isNotEmpty)
              Positioned(
                left: (left ?? 0) + gap + inset,
                right: inset,
                top:
                    top +
                    (wide
                        ? 56
                        : compact
                        ? 2
                        : 36),
                bottom: wide ? bottomInset : 90,
                child: IgnorePointer(
                  child: AnimatedSlide(
                    offset: Offset(0, scrubbing ? 0 : .07),
                    duration: fade,
                    child: AnimatedOpacity(
                      opacity: scrubbing ? 1 : 0,
                      duration: fade,
                      child: _Distribution(plan: current),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Distribution extends StatelessWidget {
  const _Distribution({required this.plan});
  final WorkoutPlan plan;
  @override
  Widget build(BuildContext context) {
    final count = math.max(
      4,
      plan.exercises.map((e) => e.sets).reduce(math.max),
    );
    return LayoutBuilder(
      builder: (_, box) => FittedBox(
        fit: BoxFit.scaleDown,
        child: SizedBox(
          width: box.maxWidth,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, item) in plan.exercises.indexed)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: box.maxWidth * .36,
                        child: Text(
                          item.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      for (var j = 0; j < count; j++)
                        Expanded(
                          child: AnimatedContainer(
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : AppMotion.short,
                            height: 10,
                            margin: const EdgeInsets.only(right: 4),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(3),
                              color: j >= item.sets
                                  ? Colors.white12
                                  : i.isEven
                                  ? trainingOrange
                                  : const Color(0xFFFFAE81),
                            ),
                          ),
                        ),
                      SizedBox(
                        width: 21,
                        child: Text(
                          '${item.sets}',
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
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

/// Condensed, slanted cover lettering. PULL DAY uses the prototype's paths;
/// the other glyphs allow the same masthead to reflect the actual workout.
class _Nameplate extends StatelessWidget {
  const _Nameplate({super.key, required this.title, required this.maxHeight});
  final String title;
  final double maxHeight;

  static const _letters = <String, (int, String)>{
    'P': (
      50,
      'M0 0H33Q50 0 50 17V36Q50 53 33 53H20V80H0ZM20 15V38H26Q30 38 30 33V20Q30 15 26 15Z',
    ),
    'U': (52, 'M0 0h20v59q0 6 6 6t6-6V0h20v59q0 22-26 22T0 59Z'),
    'L': (42, 'M0 0h20v63h22v17H0Z'),
    'D': (
      53,
      'M0 0H30Q53 0 53 22V58Q53 80 30 80H0ZM20 16V64H25Q32 64 32 57V23Q32 16 25 16Z',
    ),
    'A': (56, 'M0 80L14 0H43L56 80H35L34 67H21L20 80ZM23 52H32L28 16Z'),
    'Y': (56, 'M0 0H21L28 32L35 0H56L38 51V80H18V51Z'),
    'F': (42, 'M0 0H42V17H20V32H40V49H20V80H0Z'),
    'B': (
      52,
      'M0 0H31Q50 0 50 17V26Q50 35 42 38Q52 41 52 52V63Q52 80 32 80H0ZM20 15V32H24Q30 32 30 27V20Q30 15 24 15ZM20 47V65H26Q32 65 32 59V53Q32 47 26 47Z',
    ),
    'O': (
      54,
      'M0 22Q0 0 27 0T54 22V59Q54 81 27 81T0 59ZM21 22V59Q21 65 27 65T33 59V22Q33 16 27 16T21 22Z',
    ),
    'R': (
      53,
      'M0 0H31Q51 0 51 18V28Q51 39 43 41Q52 43 52 54V80H31V55Q31 49 25 49H20V80H0ZM20 15V34H25Q31 34 31 28V21Q31 15 25 15Z',
    ),
    'C': (
      52,
      'M0 23Q0 0 26 0T52 23V32H32V22Q32 16 26 16T20 22V59Q20 65 26 65T32 59V48H52V59Q52 81 26 81T0 59Z',
    ),
    'G': (
      53,
      'M0 23Q0 0 26 0T52 23V29H32V22Q32 16 26 16T20 22V59Q20 65 26 65T32 59V50H26V36H53V80H40L38 74Q33 81 23 81Q0 81 0 59Z',
    ),
    'E': (44, 'M0 0H44V17H20V31H41V48H20V63H44V80H0Z'),
    'H': (52, 'M0 0H20V30H32V0H52V80H32V48H20V80H0Z'),
    'I': (20, 'M0 0H20V80H0Z'),
    'S': (
      52,
      'M51 26H31V21Q31 15 25 15T20 21Q20 26 29 31L41 38Q52 44 52 58Q52 81 26 81T0 60V54H20V60Q20 66 26 66T32 60Q32 54 23 49L12 42Q0 35 0 22Q0 0 26 0T51 21Z',
    ),
    'T': (50, 'M0 0H50V17H35V80H15V17H0Z'),
  };

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      header: true,
      label: title,
      excludeSemantics: true,
      child: FractionallySizedBox(
        widthFactor: .78,
        alignment: Alignment.centerLeft,
        child: SizedBox(
          height: maxHeight,
          child: FittedBox(
            fit: BoxFit.contain,
            alignment: Alignment.centerLeft,
            child: Transform(
              transform: Matrix4.skewX(-.16),
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.only(right: 13),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final (i, ch) in title.split('').indexed)
                      if (ch == ' ')
                        const SizedBox(width: 14)
                      else
                        TweenAnimationBuilder<double>(
                          duration: reduced
                              ? Duration.zero
                              : Duration(milliseconds: 490 + 38 * i),
                          curve: Interval(
                            .04 * i,
                            1,
                            curve: Curves.easeOutQuart,
                          ),
                          tween: Tween(begin: reduced ? 1 : 0, end: 1),
                          builder: (_, t, child) => Opacity(
                            opacity: t,
                            child: Transform.translate(
                              offset: Offset(-8 * (1 - t), 25 * (1 - t)),
                              child: child,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: SvgPicture.string(
                              '<svg viewBox="0 0 ${_letters[ch]!.$1} 82"><path fill="#fff" fill-rule="evenodd" d="${_letters[ch]!.$2}"/></svg>',
                              width: _letters[ch]!.$1.toDouble(),
                              height: 82,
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
}
