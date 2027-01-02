import 'package:flutter/material.dart';

import 'workout_plan.dart';

part 'exercise_catalog_data.g.dart';

enum ExerciseEquipment {
  machine('器械', Icons.precision_manufacturing_rounded),
  dumbbell('哑铃', Icons.fitness_center_rounded),
  barbell('杠铃', Icons.horizontal_rule_rounded),
  bodyweight('自重', Icons.accessibility_new_rounded),
  cable('绳索', Icons.cable_rounded),
  cardio('有氧器械', Icons.directions_run_rounded),
  bands('弹力带', Icons.linear_scale_rounded),
  ezBar('曲杆', Icons.horizontal_rule_rounded),
  exerciseBall('健身球', Icons.sports_basketball_rounded),
  foamRoller('泡沫轴', Icons.view_column_rounded),
  kettlebell('壶铃', Icons.fitness_center_rounded),
  medicineBall('药球', Icons.sports_handball_rounded),
  other('其他', Icons.category_rounded);

  const ExerciseEquipment(this.label, this.icon);

  final String label;
  final IconData icon;
}

enum ExerciseCategory {
  strength('力量训练', Icons.fitness_center_rounded),
  cardio('有氧', Icons.directions_run_rounded),
  stretching('拉伸', Icons.self_improvement_rounded),
  plyometrics('爆发力', Icons.bolt_rounded),
  olympicWeightlifting('举重', Icons.sports_gymnastics_rounded),
  powerlifting('力量举', Icons.monitor_weight_rounded),
  strongman('壮汉训练', Icons.local_fire_department_rounded);

  const ExerciseCategory(this.label, this.icon);

  final String label;
  final IconData icon;
}

class ExerciseCatalogEntry {
  const ExerciseCatalogEntry({
    required this.slug,
    required this.sourceId,
    required this.name,
    required this.muscle,
    required this.equipment,
    required this.level,
    required this.images,
    required this.instructions,
    required this.cue,
    required this.defaultLoadKg,
    this.category = ExerciseCategory.strength,
    this.targetMuscle = '',
    this.secondaryMuscles = const [],
    this.repsMin = 8,
    this.repsMax = 12,
    this.restSeconds = 90,
  });

  final String slug;
  final String sourceId;
  final String name;
  final String muscle;
  final ExerciseEquipment equipment;
  final ExerciseCategory category;
  final String level;
  final String targetMuscle;
  final List<String> secondaryMuscles;
  final List<String> images;
  final List<String> instructions;
  final String cue;
  final double defaultLoadKg;
  final int repsMin;
  final int repsMax;
  final int restSeconds;

  String get workoutName => _curatedExerciseDisplayNames[slug] ?? name;

  // The imported text describes upper-leg abduction, but the catalog
  // demonstration shows lower-leg adduction.
  List<String> get displayInstructions =>
      slug == 'ex_side_lying_hip_adduction_male'
      ? const [
          '侧卧，下侧腿伸直，上侧腿屈膝，脚掌踩在下侧腿前方。',
          '骨盆保持稳定，呼气轻抬下侧腿，吸气慢慢放下。',
          '避免身体后仰，两侧练习时间相同。',
        ]
      : instructions;

  // Demonstrations keep their original frames. Cover assets are keyed by
  // the immutable catalog ID rather than a translated name or search rank.
  String get thumbnailAsset => images.first;
  String get coverAsset => 'assets/exercise_covers/$sourceId.webp';

  String? get animationAsset =>
      images.length >= 2 &&
          (images.last.endsWith('_anim.webp') || images.last.endsWith('.gif'))
      ? images.last
      : null;

  static const _defaultHoldDurationSecondsBySlug = <String, int>{
    'ex_bodyweight_incline_side_plank': 30,
    'ex_weighted_front_plank': 30,
  };

  // Cardio machines classified by bodyweight resistance upstream but shown
  // and filtered under cardio equipment in the exercise library.
  static const _cardioMachineSlugs = <String>{
    'ex_run_equipment',
    'ex_cycle_cross_trainer',
    'ex_stationary_bike_walk',
    'ex_walk_elliptical_cross_trainer',
    'ex_walking_on_incline_treadmill',
  };

  // Equipment used for exercise library display, search, and filtering only.
  ExerciseEquipment get libraryEquipment =>
      _cardioMachineSlugs.contains(catalogSlugForExercise(slug))
      ? ExerciseEquipment.cardio
      : equipment;

  bool get hasLoopAnimation => animationAsset != null;

  // Editable starting hold duration (seconds) when newly chosen from catalog.
  int? get defaultHoldDurationSeconds =>
      _defaultHoldDurationSecondsBySlug[slug];

  WorkoutExercise replace(WorkoutExercise current) {
    final cardio = category == ExerciseCategory.cardio || muscle == '有氧';
    return WorkoutExercise(
      itemId: current.itemId,
      slug: slug,
      name: workoutName,
      blockType: cardio ? 'cardio' : 'strength',
      sets: cardio
          ? 1
          : (current.isCardio ? defaultStrengthSets : current.sets),
      repsMin: cardio ? 15 : defaultStrengthReps,
      repsMax: cardio ? 15 : defaultStrengthReps,
      targetDurationSeconds: cardio ? 900 : defaultHoldDurationSeconds,
      restSeconds: cardio ? 0 : restSeconds,
      loadKg: cardio ? 0 : defaultLoadKg,
      cue: cue,
    );
  }
}

const _assetRoot = 'assets/exercise_library';

const curatedExerciseCatalog = <ExerciseCatalogEntry>[
  ExerciseCatalogEntry(
    slug: 'machine_chest_press',
    sourceId: '0577',
    name: '器械推胸',
    muscle: '胸部',
    equipment: ExerciseEquipment.machine,
    level: '入门友好',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders', 'triceps'],
    images: [
      '$_assetRoot/leverage-chest-press_thumb.webp',
      '$_assetRoot/leverage-chest-press_anim.webp',
    ],
    instructions: ['调整座椅，让把手与胸部中线齐平。', '肩胛向后下方收紧，推出时不要耸肩。', '缓慢回到起点，保持胸部持续发力。'],
    cue: '肩胛稳定，不耸肩，回程保持控制。',
    defaultLoadKg: 30,
  ),
  ExerciseCatalogEntry(
    slug: 'pec_deck_fly',
    sourceId: '0596',
    name: '蝴蝶机夹胸',
    muscle: '胸部',
    equipment: ExerciseEquipment.machine,
    level: '入门友好',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders'],
    images: [
      '$_assetRoot/butterfly_thumb.webp',
      '$_assetRoot/butterfly_anim.webp',
    ],
    instructions: ['背部贴紧靠垫，手肘与肩部大致同高。', '像抱住大树一样把手臂向胸前合拢。', '停顿后慢慢打开，不让配重撞击。'],
    cue: '用胸去合拢手臂，不要用手腕硬推。',
    defaultLoadKg: 25,
    repsMin: 10,
    repsMax: 15,
    restSeconds: 75,
  ),
  ExerciseCatalogEntry(
    slug: 'machine_incline_chest_press',
    sourceId: '1299',
    name: '上斜器械推胸',
    muscle: '胸部',
    equipment: ExerciseEquipment.machine,
    level: '入门友好',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders', 'triceps'],
    images: [
      '$_assetRoot/leverage-incline-chest-press_thumb.webp',
      '$_assetRoot/leverage-incline-chest-press_anim.webp',
    ],
    instructions: ['让把手起点位于上胸两侧。', '脚掌踩稳，肩胛贴紧靠垫。', '向前上方推起，肘部不要完全锁死。'],
    cue: '把力量送向上胸，肩膀不要向前顶。',
    defaultLoadKg: 25,
  ),
  ExerciseCatalogEntry(
    slug: 'dumbbell_bench_press',
    sourceId: '0289',
    name: '哑铃卧推',
    muscle: '胸部',
    equipment: ExerciseEquipment.dumbbell,
    level: '入门友好',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders', 'triceps'],
    images: [
      '$_assetRoot/dumbbell-bench-press_thumb.webp',
      '$_assetRoot/dumbbell-bench-press_anim.webp',
    ],
    instructions: [
      '双脚踩稳，肩胛向后下方固定。',
      '哑铃落到胸部两侧，肘部与身体约成 45°。',
      '垂直推起，在顶部保持手腕稳定。',
    ],
    cue: '肘部别打开成一条直线，手腕始终叠在肘部上方。',
    defaultLoadKg: 12,
  ),
  ExerciseCatalogEntry(
    slug: 'incline_dumbbell_press',
    sourceId: '0314',
    name: '上斜哑铃卧推',
    muscle: '胸部',
    equipment: ExerciseEquipment.dumbbell,
    level: '入门友好',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders', 'triceps'],
    images: [
      '$_assetRoot/incline-dumbbell-press_thumb.webp',
      '$_assetRoot/incline-dumbbell-press_anim.webp',
    ],
    instructions: ['将训练凳调到约 30°。', '哑铃从上胸两侧开始，肩胛保持稳定。', '向上推起并缓慢下降，避免哑铃碰撞。'],
    cue: '凳子不要太陡，优先感受上胸而不是肩前束。',
    defaultLoadKg: 10,
  ),
  ExerciseCatalogEntry(
    slug: 'dumbbell_fly',
    sourceId: '0308',
    name: '哑铃飞鸟',
    muscle: '胸部',
    equipment: ExerciseEquipment.dumbbell,
    level: '需要控制',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders'],
    images: [
      '$_assetRoot/dumbbell-flyes_thumb.webp',
      '$_assetRoot/dumbbell-flyes_anim.webp',
    ],
    instructions: ['用明显轻于卧推的重量开始。', '保持手肘微屈，沿弧线打开双臂。', '胸部有拉伸感后合拢，不追求过深幅度。'],
    cue: '全程保持同样的肘部角度，避免肩前侧不适。',
    defaultLoadKg: 6,
    repsMin: 10,
    repsMax: 15,
    restSeconds: 75,
  ),
  ExerciseCatalogEntry(
    slug: 'barbell_bench_press',
    sourceId: '0025',
    name: '杠铃卧推',
    muscle: '胸部',
    equipment: ExerciseEquipment.barbell,
    level: '基础进阶',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders', 'triceps'],
    images: [
      '$_assetRoot/barbell-bench-press---medium-grip_thumb.webp',
      '$_assetRoot/barbell-bench-press---medium-grip_anim.webp',
    ],
    instructions: ['眼睛位于杠铃正下方，双脚踩稳。', '收紧肩胛，把杠铃下放到胸部中下段。', '沿略向后的轨迹推起，始终握紧杠铃。'],
    cue: '先固定肩胛再出杠，最好让同伴保护。',
    defaultLoadKg: 40,
    repsMin: 6,
    repsMax: 10,
    restSeconds: 120,
  ),
  ExerciseCatalogEntry(
    slug: 'incline_barbell_bench_press',
    sourceId: '0047',
    name: '上斜杠铃卧推',
    muscle: '胸部',
    equipment: ExerciseEquipment.barbell,
    level: '基础进阶',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders', 'triceps'],
    images: [
      '$_assetRoot/barbell-incline-bench-press---medium-grip_thumb.webp',
      '$_assetRoot/barbell-incline-bench-press---medium-grip_anim.webp',
    ],
    instructions: ['将训练凳调到约 30°，脚掌踩稳。', '杠铃下放到锁骨下方的上胸位置。', '保持肩胛稳定，向上推起。'],
    cue: '上斜角度适中，避免动作变成肩推。',
    defaultLoadKg: 30,
    repsMin: 6,
    repsMax: 10,
    restSeconds: 120,
  ),
  ExerciseCatalogEntry(
    slug: 'decline_barbell_bench_press',
    sourceId: '0033',
    name: '下斜杠铃卧推',
    muscle: '胸部',
    equipment: ExerciseEquipment.barbell,
    level: '基础进阶',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders', 'triceps'],
    images: [
      '$_assetRoot/decline-barbell-bench-press_thumb.webp',
      '$_assetRoot/decline-barbell-bench-press_anim.webp',
    ],
    instructions: ['固定双腿并确认器械安全。', '把杠铃下放到胸部下缘。', '稳定推起，不让手腕向后折。'],
    cue: '下斜位出杠不便，建议使用保护杆或同伴保护。',
    defaultLoadKg: 40,
    repsMin: 6,
    repsMax: 10,
    restSeconds: 120,
  ),
  ExerciseCatalogEntry(
    slug: 'push_up',
    sourceId: '0662',
    name: '标准俯卧撑',
    muscle: '胸部',
    equipment: ExerciseEquipment.bodyweight,
    level: '随时可练',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders', 'triceps', 'core'],
    images: ['$_assetRoot/pushups_thumb.webp', '$_assetRoot/pushups_anim.webp'],
    instructions: ['双手略宽于肩，身体从头到脚保持直线。', '屈肘下降，肘部与身体约成 45°。', '胸部接近地面后推回起点。'],
    cue: '收紧腹部和臀部，不要塌腰或耸肩。',
    defaultLoadKg: 0,
    repsMin: 8,
    repsMax: 15,
    restSeconds: 75,
  ),
  ExerciseCatalogEntry(
    slug: 'incline_push_up',
    sourceId: '0493',
    name: '上斜俯卧撑',
    muscle: '胸部',
    equipment: ExerciseEquipment.bodyweight,
    level: '新手首选',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders', 'triceps', 'core'],
    images: [
      '$_assetRoot/incline-push-up_thumb.webp',
      '$_assetRoot/incline-push-up_anim.webp',
    ],
    instructions: ['双手撑在稳定的长凳或高台上。', '身体保持一条直线，胸部靠近支撑面。', '推回起点，逐渐降低支撑高度来进阶。'],
    cue: '支撑越高越轻松，先保证身体不塌腰。',
    defaultLoadKg: 0,
    repsMin: 10,
    repsMax: 20,
    restSeconds: 60,
  ),
  ExerciseCatalogEntry(
    slug: 'decline_push_up',
    sourceId: '0279',
    name: '脚抬高俯卧撑',
    muscle: '胸部',
    equipment: ExerciseEquipment.bodyweight,
    level: '进阶挑战',
    targetMuscle: 'pectorals',
    secondaryMuscles: ['shoulders', 'triceps', 'core'],
    images: [
      '$_assetRoot/push-ups-with-feet-elevated_thumb.webp',
      '$_assetRoot/push-ups-with-feet-elevated_anim.webp',
    ],
    instructions: ['双脚放在稳定高台，双手略宽于肩。', '保持核心收紧，胸部向地面下降。', '推回起点，避免头部先抬起。'],
    cue: '脚越高难度越大，肩前侧不适时改做标准俯卧撑。',
    defaultLoadKg: 0,
    repsMin: 6,
    repsMax: 12,
    restSeconds: 90,
  ),
];

const exerciseCatalog = <ExerciseCatalogEntry>[
  ...curatedExerciseCatalog,
  ...generatedExerciseCatalog,
];

const exerciseMuscleOrder = <String>[
  '胸部',
  '背部',
  '腿部',
  '肩部',
  '二头',
  '三头',
  '核心',
  '前臂',
  '颈部',
  '有氧',
  '全身',
];

const homeBodyweightCardioSlug = 'ex_back_and_forth_step';

// Verified catalog slugs suitable for no-equipment home training.
// Generic bodyweight entries may still require a pull-up bar or bench.
const _homeBodyweightExerciseNames = <String, String>{
  'push_up': '标准俯卧撑',
  'ex_kneeling_push_up_male': '跪姿俯卧撑',
  'ex_low_glute_bridge_on_floor': '仰卧臀桥',
  'ex_glute_bridge_march': '臀桥踏步',
  'ex_squat_to_overhead_reach': '深蹲上举',
  'ex_forward_lunge_male': '前跨弓步',
  'ex_bodyweight_standing_calf_raise': '站姿提踵',
  'ex_side_lying_hip_adduction_male': '侧卧髋内收',
  'ex_dead_bug': '死虫式',
  'ex_pelvic_tilt': '仰卧骨盆倾斜',
  'ex_pelvic_tilt_into_bridge': '骨盆卷动桥式',
  'ex_spine_twist': '坐姿脊柱旋转',
  'ex_side_bridge_v_2': '侧桥',
  'ex_crunch_floor': '仰卧卷腹',
  'ex_alternate_heel_touchers': '仰卧交替摸踵',
  'ex_scapula_push_up': '肩胛俯卧撑',
  'ex_elbow_lift_reverse_push_up': '反向肘撑',
  'ex_lower_back_curl': '下背卷曲',
  'ex_bodyweight_side_lying_biceps_curl': '侧卧自重弯举',
  'ex_bodyweight_kneeling_triceps_extension': '跪姿自重臂屈伸',
  homeBodyweightCardioSlug: '前后踏步',
};

bool isHomeTrainingEnvironment(String environment) =>
    environment.trim() == '居家训练' || environment.trim().toLowerCase() == 'home';

bool isHomeBodyweightExerciseSlug(String slug) =>
    _homeBodyweightExerciseNames.containsKey(slug);

const _canonicalDetailAliasSlugs = <String, String>{
  'leg_press': 'ex_sled_45_leg_press',
  'lat_pulldown': 'ex_cable_lat_pulldown_full_range_of_motion',
  'machine_leg_curl': 'ex_lever_seated_leg_curl',
  'incline_treadmill_walk': 'ex_walking_on_incline_treadmill',
  'elliptical': 'ex_walk_elliptical_cross_trainer',
};

// Preserve the curated catalog's priority over generated rows. The ruler
// and replacement previews can resolve many exercises within one frame.
final _exercisesBySlug = {
  for (final entry in exerciseCatalog.reversed) entry.slug: entry,
};

ExerciseCatalogEntry? catalogEntryForSlug(String slug) =>
    _exercisesBySlug[slug];

final _alternateSlugs = {
  ..._canonicalDetailAliasSlugs,
  for (final entry in _canonicalDetailAliasSlugs.entries)
    entry.value: entry.key,
};

/// Library identity for a saved plan or record. Keep the original ID in storage.
String catalogSlugForExercise(String slug) =>
    _canonicalDetailAliasSlugs[slug] ?? slug;

String? alternateExerciseSlug(String slug) => _alternateSlugs[slug];

Iterable<String> exerciseSlugVariants(String slug) sync* {
  yield slug;
  final alias = alternateExerciseSlug(slug);
  if (alias != null) yield alias;
}

/// Project historical and catalog IDs onto one library row without changing
/// the stored keys. Each value keeps its own exercise ID for subsequent edits.
Map<String, T> latestByCatalogSlug<T extends Object>(
  Map<String, T> entries,
  int Function(T) timestamp,
) {
  final latest = <String, T>{};
  for (final entry in entries.entries) {
    final slug = catalogSlugForExercise(entry.key);
    final previous = latest[slug];
    if (previous == null || timestamp(entry.value) > timestamp(previous)) {
      latest[slug] = entry.value;
    }
  }
  return latest;
}

/// A preference set in the library also applies to a historical plan slug.
bool containsExerciseSlug(Set<String> slugs, String slug) {
  if (slugs.isEmpty) return false;
  final alias = alternateExerciseSlug(slug);
  return slugs.contains(slug) || (alias != null && slugs.contains(alias));
}

/// Stable identity shared by legacy plan slugs and their catalog aliases.
String exerciseSourceId(String slug) =>
    catalogEntryForSlug(catalogSlugForExercise(slug))?.sourceId ?? slug;

ExerciseCatalogEntry resolveExerciseDetailEntry(WorkoutExercise exercise) {
  final direct = catalogEntryForSlug(exercise.slug);
  if (direct != null) return direct;

  final aliasSlug = _canonicalDetailAliasSlugs[exercise.slug];
  final alias = aliasSlug == null ? null : catalogEntryForSlug(aliasSlug);
  final trimmedName = exercise.name.trim();
  final trimmedCue = exercise.cue.trim();

  if (alias != null) {
    return ExerciseCatalogEntry(
      slug: exercise.slug,
      sourceId: alias.sourceId,
      name: trimmedName.isNotEmpty ? trimmedName : alias.name,
      muscle: alias.muscle,
      equipment: alias.equipment,
      category: exercise.isCardio
          ? ExerciseCategory.cardio
          : (alias.category == ExerciseCategory.strongman
                ? ExerciseCategory.strength
                : alias.category),
      level: alias.level,
      targetMuscle: alias.targetMuscle,
      secondaryMuscles: alias.secondaryMuscles,
      images: alias.images,
      instructions: alias.instructions,
      cue: trimmedCue.isNotEmpty ? trimmedCue : alias.cue,
      defaultLoadKg: exercise.loadKg > 0
          ? exercise.loadKg
          : alias.defaultLoadKg,
      repsMin: exercise.repsMin,
      repsMax: exercise.repsMax,
      restSeconds: exercise.restSeconds > 0
          ? exercise.restSeconds
          : alias.restSeconds,
    );
  }

  return ExerciseCatalogEntry(
    slug: exercise.slug,
    sourceId: exercise.slug,
    name: trimmedName.isNotEmpty
        ? trimmedName
        : exerciseNameForSlug(exercise.slug),
    muscle: exercise.primaryMuscle,
    equipment: exercise.isCardio
        ? ExerciseEquipment.cardio
        : ExerciseEquipment.other,
    category: exercise.isCardio
        ? ExerciseCategory.cardio
        : ExerciseCategory.strength,
    level: '常规',
    images: [exerciseImageAsset(exercise.slug)],
    instructions: [
      if (trimmedCue.isNotEmpty) trimmedCue,
      '保持动作全程受控，发力呼气、还原吸气。',
      '若关节出现明显疼痛或不适，请立即降低重量或停止。',
    ],
    cue: trimmedCue.isNotEmpty ? trimmedCue : '保持动作可控；若出现疼痛或明显不适，请立即停止。',
    defaultLoadKg: exercise.loadKg,
    repsMin: exercise.repsMin,
    repsMax: exercise.repsMax,
    restSeconds: exercise.restSeconds,
  );
}

String? exerciseCoverAsset(String slug) =>
    catalogEntryForSlug(catalogSlugForExercise(slug))?.coverAsset;

String exerciseImageAsset(String slug) => slug.startsWith('custom_')
    ? 'assets/branding/fitrelay.png'
    : exerciseAssets[slug] ??
          catalogEntryForSlug(slug)?.images.first ??
          exerciseAssets['leg_press']!;

const _commonChineseNameByKeyword = <String, String>{
  'dumbbell bench seated press': '坐姿哑铃推举',
  'dumbbell seated shoulder press': '坐姿哑铃肩推',
  'dumbbell lateral raise': '哑铃侧平举',
  'cable seated row': '坐姿绳索划船',
  'seated cable row': '坐姿绳索划船',
  'stationary bike walk': '固定单车慢骑',
  'stationary bike': '固定单车有氧',
  'dumbbell alternate biceps curl': '交替哑铃弯举',
  'dumbbell bicep curl': '哑铃二头弯举',
  'dumbbell hammer curl': '哑铃锤式弯举',
  'cable pushdown': '绳索三头下压',
  'cable triceps pushdown': '绳索三头下压',
  'triceps pushdown': '绳索三头下压',
  'cable lat pulldown': '高位下拉',
  'lever seated leg curl': '坐姿腿弯举',
  'lever leg extension': '器械腿屈伸',
  'sled 45 leg press': '45° 倒蹬腿举',
  'dumbbell goblet squat': '哑铃高脚杯深蹲',
  'dumbbell romanian deadlift': '哑铃罗马尼亚硬拉',
  'barbell bench press': '杠铃卧推',
  'barbell curl': '杠铃弯举',
  'cable face pull': '绳索面拉',
  'incline dumbbell press': '上斜哑铃卧推',
  'plank': '平板支撑',
  'dead bug': '死虫核心稳定',
  'glute bridge': '臀桥',
  'lever chest press': '器械推胸',
  'lever seated row': '坐姿器械划船',
  'lever shoulder press': '器械坐姿肩推',
  'lever pec deck fly': '蝴蝶机夹胸',
  'walking on incline treadmill': '跑步机坡度快走',
  'elliptical': '椭圆机有氧',
};

bool hasChineseCharacters(String text) =>
    RegExp(r'[\u4e00-\u9fff]').hasMatch(text);

bool isObscureExerciseName(String name) {
  final lower = name.toLowerCase();
  return lower.contains('spell caster') ||
      lower.contains('zercher') ||
      lower.contains('jefferson') ||
      lower.contains('bradford') ||
      lower.contains('arm blaster');
}

String? _localizedChineseName(String rawName) {
  if (hasChineseCharacters(rawName)) return rawName;
  final lower = rawName.trim().toLowerCase();
  final exact = _commonChineseNameByKeyword[lower];
  if (exact != null) return exact;
  for (final entry in _commonChineseNameByKeyword.entries) {
    if (lower.startsWith(entry.key)) return entry.value;
  }
  return null;
}

// Curated exact-slug Chinese display names for common movements without
// altering generated catalog data or home-bodyweight eligibility.
const _curatedExerciseDisplayNames = <String, String>{
  'ex_sled_45_leg_press': '45° 倒蹬腿举',
  'ex_walk_elliptical_cross_trainer': '椭圆机有氧',
  'ex_assisted_pull_up': '辅助引体向上',
  'ex_cable_hammer_curl_with_rope': '绳索锤式弯举',
  'ex_cable_straight_arm_pulldown': '直臂下压',
  'ex_cable_pushdown_straight_arm_v_2': '绳索直臂下压',
  'ex_dumbbell_bent_over_row': '俯身哑铃划船',
  'ex_dumbbell_one_arm_bent_over_row': '单臂哑铃划船',
  'ex_dumbbell_incline_row': '上斜哑铃划船',
  'ex_lever_high_row': '器械高位划船',
  'ex_dumbbell_incline_curl': '上斜哑铃弯举',
  'ex_cable_low_seated_row': '低位绳索划船',
  'ex_run': '原地跑步',
  'ex_stationary_bike_walk': '固定单车慢骑',
  'ex_stationary_bike_run_v_3': '固定单车有氧',
  'ex_run_equipment': '跑步机跑步',
  'ex_short_stride_run': '小步跑',
  'ex_cycle_cross_trainer': '交叉训练单车',
  'ex_hands_bike': '手摇单车',
  'ex_weighted_front_plank': '负重平板支撑',
  'ex_bodyweight_incline_side_plank': '上斜侧平板支撑',
};

// Narrow exact-slug search aliases for running, cycling, and plank queries.
// ex_air_bike is intentionally omitted because it is an ab crunch, not cardio.
const _curatedExerciseSearchAliases = <String, List<String>>{
  'ex_run': ['跑步', '慢跑', 'running', 'jogging'],
  'ex_run_equipment': ['跑步', '慢跑', '跑步机', 'running', 'jogging', 'treadmill'],
  'ex_short_stride_run': ['跑步', '慢跑', 'running', 'jogging'],
  'ex_stationary_bike_run_v_3': ['骑行', '自行车', '动感单车', '单车', 'cycling'],
  'ex_stationary_bike_walk': ['骑行', '自行车', '动感单车', '单车', 'cycling'],
  'ex_cycle_cross_trainer': ['骑行', '自行车', '单车', 'cycling', 'bike'],
  'ex_hands_bike': ['骑行', '单车', 'cycling'],
  'ex_weighted_front_plank': ['平板', '平板支撑', 'plank'],
  'ex_bodyweight_incline_side_plank': [
    '平板',
    '平板支撑',
    '侧平板',
    'plank',
    'side plank',
  ],
};

// Newly translated search results should not alter plan selection scores.
bool hasPlannerNameBonus(ExerciseCatalogEntry entry) =>
    isHomeBodyweightExerciseSlug(entry.slug) ||
    _localizedChineseName(entry.name) != null;

bool hasChineseDisplayName(ExerciseCatalogEntry entry) =>
    _curatedExerciseDisplayNames.containsKey(entry.slug) ||
    hasPlannerNameBonus(entry);

String exerciseDisplayNameForEntry(ExerciseCatalogEntry entry) =>
    _homeBodyweightExerciseNames[entry.slug] ??
    _curatedExerciseDisplayNames[entry.slug] ??
    _localizedChineseName(entry.name) ??
    entry.name;

List<String> exerciseSearchAliasesForSlug(String slug) =>
    _curatedExerciseSearchAliases[slug] ?? const [];

bool matchesExerciseSearchQuery(ExerciseCatalogEntry entry, String rawQuery) {
  final query = rawQuery.trim().toLowerCase();
  if (query.isEmpty) return true;
  if (exerciseDisplayNameForEntry(entry).toLowerCase().contains(query) ||
      entry.name.toLowerCase().contains(query) ||
      entry.sourceId.toLowerCase().contains(query) ||
      entry.targetMuscle.toLowerCase().contains(query) ||
      entry.muscle.toLowerCase().contains(query) ||
      entry.libraryEquipment.label.toLowerCase().contains(query) ||
      entry.category.label.toLowerCase().contains(query)) {
    return true;
  }
  return exerciseSearchAliasesForSlug(
    entry.slug,
  ).any((alias) => alias.toLowerCase().contains(query));
}

String exerciseDisplayName(String slug, {String? fallbackName}) {
  final canonical = exerciseNames[slug];
  if (canonical != null) return canonical;
  final entry = catalogEntryForSlug(slug);
  if (entry != null) return exerciseDisplayNameForEntry(entry);
  final curated =
      _homeBodyweightExerciseNames[slug] ?? _curatedExerciseDisplayNames[slug];
  if (curated != null) return curated;
  if (fallbackName != null && fallbackName.trim().isNotEmpty) {
    return _localizedChineseName(fallbackName) ?? fallbackName.trim();
  }
  return slug;
}

String exerciseNameForSlug(String slug) => exerciseDisplayName(slug);

bool isCardioExercise(String slug) {
  if (slug == 'incline_treadmill_walk' || slug == 'elliptical') return true;
  final entry = catalogEntryForSlug(slug);
  if (entry == null) return false;
  return entry.category == ExerciseCategory.cardio || entry.muscle == '有氧';
}

final _runningWordPattern = RegExp(
  r'(?:^|[^a-z0-9])run(?:s|ning)?(?:$|[^a-z0-9])',
);

// Match standalone run/runs/running tokens across slug separators so words
// like "crunch" or "trunk" are not misclassified as running exercises.
bool containsRunningWord(String rawText) {
  final text = rawText.trim().toLowerCase();
  // The catalog uses "run" to identify a variant of a stationary bike.
  if (text == 'ex_stationary_bike_run_v_3' ||
      text == 'stationary bike run v. 3') {
    return false;
  }
  return _runningWordPattern.hasMatch(text);
}

Set<String> _riskTagsForText(String rawText, {ExerciseCategory? category}) {
  final text = rawText.toLowerCase();
  final normalized = text.replaceAll(RegExp(r'[-_\s]+'), ' ');
  final tags = <String>{};

  if (text.contains('deadlift') ||
      normalized.contains('lower back curl') ||
      text.contains('good_morning') ||
      text.contains('good-morning') ||
      text.contains('hyperextension') ||
      text.contains('bent_over') ||
      text.contains('bent-over') ||
      text.contains('barbell_row') ||
      text.contains('t-bar') ||
      text.contains('sit_up') ||
      text.contains('sit-up') ||
      text.contains('back squat') ||
      text.contains('barbell_squat') ||
      text.contains('硬拉') ||
      text.contains('俯身') ||
      text.contains('早安式') ||
      text.contains('山羊挺身')) {
    tags.add('lower_back_load');
  }

  if (text.contains('squat') ||
      normalized.contains('kneeling') ||
      text.contains('lunge') ||
      normalized.contains('leg extension') ||
      normalized.contains('leg curl') ||
      normalized.contains('hamstring curl') ||
      normalized.contains('leg press') ||
      text.contains('jump') ||
      // Movement preferences must never relax the existing safety filter.
      _runningWordPattern.hasMatch(text) ||
      text.contains('sprint') ||
      text.contains('step_up') ||
      text.contains('step-up') ||
      category == ExerciseCategory.plyometrics ||
      text.contains('深蹲') ||
      text.contains('箭步蹲') ||
      text.contains('腿屈伸') ||
      text.contains('腿弯举') ||
      text.contains('腿举') ||
      text.contains('倒蹬') ||
      (text.contains('跑步') && !text.contains('快走')) ||
      text.contains('跳跃')) {
    tags.add('knee_stress');
  }

  if (text.contains('overhead') ||
      normalized.contains('shoulder press') ||
      text.contains('military') ||
      text.contains('arnold') ||
      text.contains('upright_row') ||
      text.contains('dip') ||
      text.contains('snatch') ||
      text.contains('jerk') ||
      text.contains('behind_the_neck') ||
      text.contains('推举') ||
      text.contains('肩推') ||
      text.contains('臂屈伸') ||
      text.contains('抓举')) {
    tags.add('shoulder_overhead');
  }

  if (text.contains('wrist') ||
      text.contains('push_up') ||
      text.contains('pushup') ||
      text.contains('俯卧撑')) {
    tags.add('wrist_load');
  }

  return tags;
}

Set<String> riskTagsForEntry(ExerciseCatalogEntry entry) {
  // Include localized display name so candidate selection matches isExerciseBlocked.
  final displayName = exerciseDisplayNameForEntry(entry);
  return {
    ..._riskTagsForText(
      '${entry.slug} ${entry.sourceId} ${entry.name}',
      category: entry.category,
    ),
    if (displayName != entry.name) ..._riskTagsForText(displayName),
  };
}

Set<String> riskTagsForSlug(String slug) {
  final entry = catalogEntryForSlug(slug);
  if (entry != null) return riskTagsForEntry(entry);
  final aliasSlug = _canonicalDetailAliasSlugs[slug];
  final aliasEntry = aliasSlug == null ? null : catalogEntryForSlug(aliasSlug);
  if (aliasEntry != null) return riskTagsForEntry(aliasEntry);
  return switch (slug) {
    'leg_press' || 'machine_leg_curl' => {'knee_stress'},
    'incline_treadmill_walk' => {},
    _ => _riskTagsForText(slug),
  };
}

bool isExerciseBlocked(
  WorkoutExercise exercise, {
  Set<String> blockedTags = const {},
  Set<String> avoidedMuscles = const {},
  Set<String> dislikedSlugs = const {},
}) {
  if (containsExerciseSlug(dislikedSlugs, exercise.slug)) return true;
  if (avoidedMuscles.contains(exercise.primaryMuscle)) return true;
  if (blockedTags.isEmpty) return false;
  final tags = {
    ...riskTagsForSlug(exercise.slug),
    if (exercise.name.trim().isNotEmpty) ..._riskTagsForText(exercise.name),
  };
  return blockedTags.intersection(tags).isNotEmpty;
}

Set<String> normalizeAreaToRiskTags(Iterable<String> areas) {
  final tags = <String>{};
  for (final raw in areas) {
    final area = raw.trim().toLowerCase();
    if (area.isEmpty || area == '暂无' || area == 'none') continue;
    if (area.contains('腰') ||
        area.contains('下背') ||
        area.contains('lower_back') ||
        area.contains('spine')) {
      tags.add('lower_back_load');
    }
    if (area.contains('膝') || area.contains('knee')) {
      tags.add('knee_stress');
    }
    if (area.contains('肩') ||
        area.contains('颈') ||
        area.contains('shoulder') ||
        area.contains('neck')) {
      tags.add('shoulder_overhead');
    }
    if (area.contains('腕') || area.contains('wrist')) {
      tags.add('wrist_load');
    }
  }
  return tags;
}

List<String> selectCandidateExerciseSlugs({
  required Set<String> avoidedAreas,
  required Set<String> constraints,
  required List<String> preferences,
  required List<String> wantedFocus,
  required List<String> avoidedFocus,
  Set<String> frequentSlugs = const {},
  Set<String> dislikedSlugs = const {},
  bool homeOnly = false,
  int maxCount = 50,
}) {
  final clampedMax = maxCount.clamp(10, 200);
  final blockedTags = <String>{
    ...normalizeAreaToRiskTags(avoidedAreas),
    ...normalizeAreaToRiskTags(constraints),
  };
  final avoidedMuscles = normalizeMusclesForAreas(avoidedFocus);
  final wantedMuscles = normalizeMusclesForAreas(wantedFocus);

  final preferMachine = preferences.any(
    (p) => p.contains('machine') || p.contains('器械'),
  );
  final avoidRunning = preferences.any(
    (p) => p.contains('avoid_running') || p.contains('不喜欢跑步'),
  );

  bool isAllowed(String slug, ExerciseCatalogEntry? entry) {
    if (homeOnly && !isHomeBodyweightExerciseSlug(slug)) return false;
    if (containsExerciseSlug(dislikedSlugs, slug)) return false;
    if (avoidRunning && containsRunningWord(slug)) return false;
    final muscle = isCardioExercise(slug) ? '有氧' : muscleForExercise(slug);
    if (avoidedMuscles.contains(muscle)) return false;
    final tags = entry != null
        ? riskTagsForEntry(entry)
        : riskTagsForSlug(slug);
    if (blockedTags.intersection(tags).isNotEmpty) return false;
    return true;
  }

  final selected = <String>[];
  // A historical slug and its library entry represent the same movement.
  // Preserve the preferred spelling so recorded weights still resolve.
  final seen = <String>{};
  void addSlug(String slug) {
    if (selected.length < clampedMax && seen.add(exerciseSourceId(slug))) {
      selected.add(slug);
    }
  }

  // Prioritize the user's real frequent exercises first if safe and not disliked.
  for (final slug in frequentSlugs) {
    final entry = catalogEntryForSlug(slug);
    if (isAllowed(slug, entry)) {
      addSlug(slug);
    }
  }

  // Always consider the 5 canonical core exercises next if safe and not disliked.
  for (final slug in exerciseNames.keys) {
    final entry = catalogEntryForSlug(slug);
    if (isAllowed(slug, entry)) {
      addSlug(slug);
    }
  }

  // Group safe catalog entries by muscle.
  final byMuscle = <String, List<ExerciseCatalogEntry>>{};
  for (final entry in exerciseCatalog) {
    if (!isAllowed(entry.slug, entry)) continue;
    if (entry.category != ExerciseCategory.strength &&
        entry.category != ExerciseCategory.cardio) {
      continue;
    }
    byMuscle.putIfAbsent(entry.muscle, () => []).add(entry);
  }

  // Sort each bucket to prioritize frequent/curated entries and preferred equipment.
  final curatedSlugs = curatedExerciseCatalog.map((e) => e.slug).toSet();
  int score(ExerciseCatalogEntry entry) {
    var s = 0;
    if (frequentSlugs.contains(entry.slug)) s += 40;
    if (curatedSlugs.contains(entry.slug)) s += 30;
    if (hasPlannerNameBonus(entry)) s += 22;
    if (preferMachine && entry.equipment == ExerciseEquipment.machine) s += 15;
    if (!preferMachine &&
        (entry.equipment == ExerciseEquipment.machine ||
            entry.equipment == ExerciseEquipment.dumbbell ||
            entry.equipment == ExerciseEquipment.cable)) {
      s += 8;
    }
    if (entry.level.contains('入门') || entry.level.contains('新手')) s += 4;
    if (wantedMuscles.contains(entry.muscle)) s += 10;
    if (isObscureExerciseName(entry.name)) s -= 50;
    return s;
  }

  for (final list in byMuscle.values) {
    list.sort((a, b) => score(b).compareTo(score(a)));
  }

  const targetMuscles = <String>[
    '胸部',
    '背部',
    '腿部',
    '肩部',
    '二头',
    '三头',
    '核心',
    '有氧',
  ];

  final orderedMuscles = <String>[
    ...targetMuscles.where(wantedMuscles.contains),
    ...targetMuscles.where((m) => !wantedMuscles.contains(m)),
  ];

  // Round-robin pick to ensure balanced coverage across muscle groups.
  var round = 0;
  var addedInRound = true;
  while (selected.length < clampedMax && addedInRound) {
    addedInRound = false;
    for (final muscle in orderedMuscles) {
      final list = byMuscle[muscle];
      if (list == null || round >= list.length) continue;
      addSlug(list[round].slug);
      addedInRound = true;
      if (selected.length >= clampedMax) break;
    }
    round++;
  }

  // Only fall back to additional catalog entries that still pass all constraints.
  if (selected.isEmpty) {
    for (final entry in exerciseCatalog) {
      if (isAllowed(entry.slug, entry)) {
        addSlug(entry.slug);
        if (selected.length >= 3) break;
      }
    }
  }
  return selected;
}

Set<String> normalizeMusclesForAreas(Iterable<String> areas) {
  final muscles = <String>{};
  for (final raw in areas) {
    final value = raw.trim().toLowerCase();
    if (value.isEmpty || value == 'full_body' || value == '全身') continue;
    if (value.contains('胸') || value == 'chest') muscles.add('胸部');
    if (value.contains('背') || value == 'back') muscles.add('背部');
    if (value.contains('腿') || value == 'legs' || value == 'lower_body') {
      muscles.add('腿部');
    }
    if (value.contains('肩') || value == 'shoulders') muscles.add('肩部');
    if (value.contains('手臂') || value == 'arms') {
      muscles.addAll(const ['二头', '三头']);
    }
    if (value.contains('二头') || value == 'biceps') muscles.add('二头');
    if (value.contains('三头') || value == 'triceps') muscles.add('三头');
    if (value.contains('核心') || value.contains('腹') || value == 'core') {
      muscles.add('核心');
    }
    if (value.contains('有氧') || value == 'cardio') muscles.add('有氧');
  }
  return muscles;
}

String muscleForExercise(String slug) {
  final catalogEntry = catalogEntryForSlug(slug);
  if (catalogEntry != null) return catalogEntry.muscle;

  return switch (slug) {
    'lat_pulldown' => '背部',
    'leg_press' || 'machine_leg_curl' => '腿部',
    'incline_treadmill_walk' || 'elliptical' => '有氧',
    _ => '全身',
  };
}
