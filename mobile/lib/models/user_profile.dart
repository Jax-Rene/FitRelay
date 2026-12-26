class UserProfile {
  // Stored limitation keys; keep exact Chinese values for storage/API parity.
  static const List<String> limitationOptions = ['暂无', '膝盖', '腰背', '肩颈'];

  // Shared tag-based filter descriptions to avoid copy drift across screens.
  static const Map<String, String> limitationDescriptions = {
    '暂无': '按常规动作库安排',
    '膝盖': '过滤深蹲、跳跃、腿举等动作',
    '腰背': '过滤硬拉、俯身划船等动作',
    '肩颈': '过滤过头推举、肩推等动作',
  };

  // Clarifies tag-filtering boundaries without claiming angle control or full load removal.
  static const String limitationScopeNotice = '仅按已有标签筛选动作，相关肌群仍可能参与发力。';

  static String limitationDescriptionFor(String limitation) {
    final trimmed = limitation.trim();
    return limitationDescriptions[trimmed] ??
        (trimmed.isEmpty
            ? limitationDescriptions['暂无']!
            : '已记录「$trimmed」，请确认动作是否合适');
  }

  UserProfile({
    this.sex = '男',
    DateTime? birthday,
    this.heightCm = 175,
    this.weightKg = 70,
    this.experience = '练过一阵',
    this.limitation = '暂无',
    this.defaultEnvironment = '商业健身房',
    this.coachingTone = '温和具体',
    this.spokenIntroduction,
  }) : birthday = birthday ?? DateTime(1995, 7, 12);

  String sex;
  DateTime birthday;
  int heightCm;
  int weightKg;
  String experience;
  String limitation;
  String defaultEnvironment;
  String coachingTone;
  String? spokenIntroduction;

  int ageAt(DateTime date) {
    var age = date.year - birthday.year;
    if (date.month < birthday.month ||
        (date.month == birthday.month && date.day < birthday.day)) {
      age--;
    }
    return age;
  }

  UserProfile copyWith({
    String? sex,
    DateTime? birthday,
    int? heightCm,
    int? weightKg,
    String? experience,
    String? limitation,
    String? defaultEnvironment,
    String? coachingTone,
    String? spokenIntroduction,
    bool clearSpokenIntroduction = false,
  }) => UserProfile(
    sex: sex ?? this.sex,
    birthday: birthday ?? this.birthday,
    heightCm: heightCm ?? this.heightCm,
    weightKg: weightKg ?? this.weightKg,
    experience: experience ?? this.experience,
    limitation: limitation ?? this.limitation,
    defaultEnvironment: defaultEnvironment ?? this.defaultEnvironment,
    coachingTone: coachingTone ?? this.coachingTone,
    spokenIntroduction: clearSpokenIntroduction
        ? null
        : (spokenIntroduction ?? this.spokenIntroduction),
  );

  Map<String, dynamic> toJson() => {
    'sex': sex,
    'birthday_ms': birthday.millisecondsSinceEpoch,
    'height_cm': heightCm,
    'weight_kg': weightKg,
    'experience': experience,
    'limitation': limitation,
    'default_environment': defaultEnvironment,
    'coaching_tone': coachingTone,
    'spoken_introduction': spokenIntroduction ?? '',
  };

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    final intro = (json['spoken_introduction'] as String?)?.trim();
    return UserProfile(
      sex: (json['sex'] as String?) ?? '男',
      birthday: json['birthday_ms'] is int
          ? DateTime.fromMillisecondsSinceEpoch(json['birthday_ms'] as int)
          : DateTime(1995, 7, 12),
      heightCm: (json['height_cm'] as num?)?.toInt() ?? 175,
      weightKg: (json['weight_kg'] as num?)?.toInt() ?? 70,
      experience: (json['experience'] as String?) ?? '练过一阵',
      limitation: (json['limitation'] as String?) ?? '暂无',
      defaultEnvironment: (json['default_environment'] as String?) ?? '商业健身房',
      coachingTone: (json['coaching_tone'] as String?) ?? '温和具体',
      spokenIntroduction: (intro == null || intro.isEmpty) ? null : intro,
    );
  }
}
