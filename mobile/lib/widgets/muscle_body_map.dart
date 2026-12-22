import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../models/exercise_catalog.dart';
import '../theme/app_theme.dart';

/// Canonical anatomical SVG region keys mapped to front/back overlay assets.
abstract final class MuscleRegions {
  static const chest = 'chest';
  static const back = 'back';
  static const core = 'core';
  static const quads = 'quads';
  static const hamstrings = 'hamstrings';
  static const glutes = 'glutes';
  static const calves = 'calves';
  static const shoulders = 'shoulders';
  static const biceps = 'biceps';
  static const triceps = 'triceps';
  static const forearms = 'forearms';
  static const neck = 'neck';

  static const Map<String, List<String>> frontAssets = {
    chest: ['assets/muscles/front_chest.svg'],
    core: ['assets/muscles/front_core.svg'],
    quads: ['assets/muscles/front_legs.svg'],
    shoulders: ['assets/muscles/front_shoulders.svg'],
    biceps: ['assets/muscles/front_biceps.svg'],
    forearms: ['assets/muscles/front_forearms.svg'],
    neck: ['assets/muscles/front_neck.svg'],
  };

  static const Map<String, List<String>> backAssets = {
    back: ['assets/muscles/back_back.svg'],
    hamstrings: ['assets/muscles/back_legs.svg'],
    glutes: ['assets/muscles/back_glutes.svg'],
    calves: ['assets/muscles/back_calves.svg'],
    shoulders: ['assets/muscles/back_shoulders.svg'],
    triceps: ['assets/muscles/back_triceps.svg'],
    forearms: ['assets/muscles/back_forearms.svg'],
    neck: ['assets/muscles/back_neck.svg'],
  };

  static const Map<String, String> labels = {
    chest: '胸部',
    back: '背部',
    core: '核心',
    quads: '股四头肌',
    hamstrings: '腘绳肌',
    glutes: '臀部',
    calves: '小腿',
    shoulders: '肩部',
    biceps: '二头',
    triceps: '三头',
    forearms: '前臂',
    neck: '颈部',
  };

  static Set<String> regionsForSummaryMuscle(String muscle) => switch (muscle) {
    '胸部' => {chest},
    '背部' => {back},
    '核心' => {core},
    '腿部' => {quads, hamstrings, glutes, calves},
    '肩部' => {shoulders},
    '二头' => {biceps},
    '三头' => {triceps},
    '前臂' => {forearms},
    '颈部' => {neck},
    _ => const {},
  };

  static List<String> allOverlayAssets() => {
    for (final list in frontAssets.values) ...list,
    for (final list in backAssets.values) ...list,
  }.toList();
}

@immutable
class ExerciseMuscleFocus {
  const ExerciseMuscleFocus({
    required this.primaryRegions,
    required this.secondaryRegions,
    required this.primaryLabels,
    required this.secondaryLabels,
  });

  final Set<String> primaryRegions;
  final Set<String> secondaryRegions;
  final List<String> primaryLabels;
  final List<String> secondaryLabels;

  static String? _regionForDatasetMuscle(String raw) {
    final m = raw.trim().toLowerCase();
    if (m.isEmpty) return null;
    if (m.contains('pectoral') || m.contains('chest')) {
      return MuscleRegions.chest;
    }
    if (m.contains('levator scapulae') ||
        m.contains('neck') ||
        m.contains('sternocleidomastoid')) {
      return MuscleRegions.neck;
    }
    if (m.contains('lat') ||
        m.contains('back') ||
        m.contains('spine') ||
        m.contains('rhomboid') ||
        m.contains('trap') ||
        m.contains('erector')) {
      return MuscleRegions.back;
    }
    if (m.contains('quad') ||
        m.contains('hip flexor') ||
        m.contains('adductor') ||
        m.contains('abductor') ||
        m.contains('groin')) {
      return MuscleRegions.quads;
    }
    if (m.contains('hamstring')) return MuscleRegions.hamstrings;
    if (m.contains('glute')) return MuscleRegions.glutes;
    if (m.contains('calf') ||
        m.contains('calves') ||
        m.contains('soleus') ||
        m.contains('ankle') ||
        m.contains('shin') ||
        m.contains('tibialis')) {
      return MuscleRegions.calves;
    }
    if (m.contains('delt') ||
        m.contains('shoulder') ||
        m.contains('rotator cuff')) {
      return MuscleRegions.shoulders;
    }
    if (m.contains('bicep') || m.contains('brachialis')) {
      return MuscleRegions.biceps;
    }
    if (m.contains('tricep')) return MuscleRegions.triceps;
    if (m.contains('forearm') ||
        m.contains('wrist') ||
        m.contains('hand') ||
        m.contains('grip')) {
      return MuscleRegions.forearms;
    }
    if (m.contains('abs') ||
        m.contains('abdom') ||
        m.contains('core') ||
        m.contains('oblique') ||
        m.contains('serratus')) {
      return MuscleRegions.core;
    }
    return null;
  }

  static ExerciseMuscleFocus forEntry(ExerciseCatalogEntry entry) {
    final hay = '${entry.slug} ${entry.sourceId} ${entry.name}'.toLowerCase();
    bool hasAny(List<String> keys) => keys.any(hay.contains);

    final primary = <String>{};
    final secondary = <String>{};

    final datasetTarget = _regionForDatasetMuscle(entry.targetMuscle);
    if (datasetTarget != null) {
      primary.add(datasetTarget);
    }
    for (final raw in entry.secondaryMuscles) {
      final region = _regionForDatasetMuscle(raw);
      if (region != null) {
        secondary.add(region);
      }
    }

    if (primary.isEmpty || entry.muscle == '腿部' || entry.muscle == '有氧') {
      switch (entry.muscle) {
      case '胸部':
        primary.add(MuscleRegions.chest);
        if (hasAny(['fly', 'pec_deck', '夹胸', '飞鸟', 'pullover', 'stretch', '拉伸'])) {
          secondary.add(MuscleRegions.shoulders);
          if (hasAny(['pullover'])) secondary.add(MuscleRegions.back);
        } else {
          secondary.addAll([MuscleRegions.shoulders, MuscleRegions.triceps]);
        }
        if (hasAny(['push_up', 'push-up', '俯卧撑'])) {
          secondary.add(MuscleRegions.core);
        }
      case '背部':
        primary.add(MuscleRegions.back);
        if (hasAny(['deadlift', '硬拉'])) {
          primary.addAll([MuscleRegions.hamstrings, MuscleRegions.glutes]);
          secondary.addAll([
            MuscleRegions.forearms,
            MuscleRegions.core,
            MuscleRegions.neck,
          ]);
        } else if (hasAny(['shrug', '耸肩'])) {
          primary
            ..clear()
            ..add(MuscleRegions.neck);
          secondary.addAll([MuscleRegions.back, MuscleRegions.forearms]);
        } else if (hasAny(['hyperextension', 'good_morning', '山羊挺身'])) {
          secondary.addAll([MuscleRegions.glutes, MuscleRegions.hamstrings]);
        } else {
          secondary.addAll([MuscleRegions.biceps, MuscleRegions.forearms]);
          if (hasAny(['row', '划船', 'face_pull', '面拉'])) {
            secondary.add(MuscleRegions.shoulders);
          }
        }
      case '腿部':
        if (hasAny(['calf', '小腿', '提踵'])) {
          primary.add(MuscleRegions.calves);
        } else if (hasAny([
          'glute',
          'hip_thrust',
          'bridge',
          '臀桥',
          '臀推',
          'kickback',
        ])) {
          primary.add(MuscleRegions.glutes);
          secondary.addAll([MuscleRegions.hamstrings, MuscleRegions.core]);
        } else if (hasAny([
          'leg_curl',
          'hamstring',
          '腿弯举',
          'romanian',
          'rdl',
          'stiff_leg',
          'good_morning',
          'nordic',
          '死虫',
        ])) {
          primary.add(MuscleRegions.hamstrings);
          secondary.add(MuscleRegions.glutes);
        } else if (hasAny(['leg_extension', '腿屈伸'])) {
          primary.add(MuscleRegions.quads);
        } else if (hasAny([
          'deadlift',
          '硬拉',
          'kettlebell_swing',
          '壶铃摇摆',
          'clean',
          'snatch',
        ])) {
          primary.addAll([MuscleRegions.hamstrings, MuscleRegions.glutes]);
          secondary.addAll([
            MuscleRegions.quads,
            MuscleRegions.back,
            MuscleRegions.core,
          ]);
        } else if (hasAny([
          'squat',
          '深蹲',
          'leg_press',
          '腿举',
          'lunge',
          '弓步',
          'step_up',
          'split',
          'hack',
        ])) {
          primary.addAll([MuscleRegions.quads, MuscleRegions.glutes]);
          secondary.addAll([
            MuscleRegions.hamstrings,
            MuscleRegions.calves,
            MuscleRegions.core,
          ]);
        } else if (primary.isEmpty) {
          primary.addAll([MuscleRegions.quads, MuscleRegions.hamstrings]);
          secondary.add(MuscleRegions.glutes);
        }
      case '肩部':
        primary.add(MuscleRegions.shoulders);
        if (hasAny(['press', 'push', '推举', 'jerk', 'handstand'])) {
          secondary.addAll([MuscleRegions.triceps, MuscleRegions.neck]);
        } else if (hasAny(['upright', '提拉', 'shrug'])) {
          secondary.addAll([MuscleRegions.neck, MuscleRegions.biceps]);
        } else if (hasAny(['rear', 'reverse', 'face_pull', '反向'])) {
          secondary.addAll([MuscleRegions.back, MuscleRegions.neck]);
        } else {
          secondary.add(MuscleRegions.neck);
        }
      case '二头':
        primary.add(MuscleRegions.biceps);
        secondary.add(MuscleRegions.forearms);
      case '三头':
        primary.add(MuscleRegions.triceps);
        if (hasAny(['dip', '臂屈伸', 'close_grip', 'close-grip', '窄距'])) {
          secondary.addAll([MuscleRegions.chest, MuscleRegions.shoulders]);
        } else if (hasAny(['press', 'pushdown', '推', '下压'])) {
          secondary.add(MuscleRegions.shoulders);
        }
      case '核心':
        primary.add(MuscleRegions.core);
        if (hasAny(['leg_raise', '抬腿', 'mountain_climber', '登山', 'plank', '平板'])) {
          secondary.add(MuscleRegions.quads);
        }
        if (hasAny(['plank', '平板', 'rollout', '健腹轮'])) {
          secondary.add(MuscleRegions.shoulders);
        }
      case '前臂':
        primary.add(MuscleRegions.forearms);
        secondary.add(MuscleRegions.biceps);
      case '颈部':
        primary.add(MuscleRegions.neck);
        secondary.add(MuscleRegions.shoulders);
      case '有氧':
        primary.addAll([
          MuscleRegions.quads,
          MuscleRegions.hamstrings,
          MuscleRegions.calves,
        ]);
        secondary.addAll([MuscleRegions.glutes, MuscleRegions.core]);
        if (hasAny(['row', '划船', 'battle_rope', '战绳', 'ski'])) {
          secondary.addAll([MuscleRegions.back, MuscleRegions.shoulders]);
        }
      default:
        primary.add(MuscleRegions.core);
      }
    }

    // Ensure no overlap between primary and secondary sets.
    secondary.removeAll(primary);

    return ExerciseMuscleFocus(
      primaryRegions: primary,
      secondaryRegions: secondary,
      primaryLabels: primary
          .map((r) => MuscleRegions.labels[r] ?? r)
          .toList(growable: false),
      secondaryLabels: secondary
          .map((r) => MuscleRegions.labels[r] ?? r)
          .toList(growable: false),
    );
  }
}

/// Reusable front or back anatomical silhouette with layered muscle highlights.
class MuscleBodyFigure extends StatelessWidget {
  const MuscleBodyFigure({
    super.key,
    required this.front,
    required this.primaryRegions,
    this.secondaryRegions = const {},
    this.height = 160,
    this.showCaption = true,
  });

  final bool front;
  final Set<String> primaryRegions;
  final Set<String> secondaryRegions;
  final double height;
  final bool showCaption;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final assetMap = front
        ? MuscleRegions.frontAssets
        : MuscleRegions.backAssets;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: height,
          child: AspectRatio(
            aspectRatio: 200 / 369,
            child: Stack(
              fit: StackFit.expand,
              children: [
                SvgPicture.asset(
                  front
                      ? 'assets/muscles/body_front.svg'
                      : 'assets/muscles/body_back.svg',
                  colorFilter: ColorFilter.mode(
                    c.bodySilhouette,
                    BlendMode.srcIn,
                  ),
                ),
                // Secondary (synergist) muscles underneath
                for (final region in secondaryRegions)
                  if (!primaryRegions.contains(region) &&
                      assetMap.containsKey(region))
                    for (final asset in assetMap[region]!)
                      Opacity(
                        opacity: 0.36,
                        child: SvgPicture.asset(
                          asset,
                          colorFilter: ColorFilter.mode(
                            c.accent,
                            BlendMode.srcIn,
                          ),
                        ),
                      ),
                // Primary target muscles on top
                for (final region in primaryRegions)
                  if (assetMap.containsKey(region))
                    for (final asset in assetMap[region]!)
                      Opacity(
                        opacity: 0.94,
                        child: SvgPicture.asset(
                          asset,
                          colorFilter: ColorFilter.mode(
                            c.accent,
                            BlendMode.srcIn,
                          ),
                        ),
                      ),
              ],
            ),
          ),
        ),
        if (showCaption) ...[
          const SizedBox(height: 6),
          Text(
            front ? '正面' : '背面',
            style: TextStyle(
              color: c.muted,
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ],
    );
  }
}

/// Consumer-flagship card displaying front & back muscle highlighting and legend.
class ExerciseMuscleMapCard extends StatelessWidget {
  const ExerciseMuscleMapCard({super.key, required this.entry});

  final ExerciseCatalogEntry entry;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final focus = ExerciseMuscleFocus.forEntry(entry);

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        border: Border.symmetric(horizontal: BorderSide(color: c.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Center(
                  child: MuscleBodyFigure(
                    front: true,
                    primaryRegions: focus.primaryRegions,
                    secondaryRegions: focus.secondaryRegions,
                    height: 164,
                  ),
                ),
              ),
              Expanded(
                child: Center(
                  child: MuscleBodyFigure(
                    front: false,
                    primaryRegions: focus.primaryRegions,
                    secondaryRegions: focus.secondaryRegions,
                    height: 164,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Divider(height: 1, color: c.line),
          const SizedBox(height: 12),
          _MuscleLegendRow(
            dotColor: c.accent,
            title: '主要发力',
            labels: focus.primaryLabels,
            textColor: c.text,
            textWeight: FontWeight.w700,
          ),
          if (focus.secondaryLabels.isNotEmpty) ...[
            const SizedBox(height: 6),
            _MuscleLegendRow(
              dotColor: c.accent.withValues(alpha: 0.4),
              title: '协同参与',
              labels: focus.secondaryLabels,
              textColor: c.muted,
              textWeight: FontWeight.w500,
            ),
          ],
        ],
      ),
    );
  }
}

class _MuscleLegendRow extends StatelessWidget {
  const _MuscleLegendRow({
    required this.dotColor,
    required this.title,
    required this.labels,
    required this.textColor,
    required this.textWeight,
  });

  final Color dotColor;
  final String title;
  final List<String> labels;
  final Color textColor;
  final FontWeight textWeight;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(
            color: c.muted,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            labels.join(' · '),
            style: TextStyle(
              color: textColor,
              fontSize: 13,
              fontWeight: textWeight,
            ),
          ),
        ),
      ],
    );
  }
}
