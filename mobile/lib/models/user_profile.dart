class UserProfile {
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
