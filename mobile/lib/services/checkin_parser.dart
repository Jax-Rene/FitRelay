class ParsedCheckIn {
  const ParsedCheckIn({
    required this.rawText,
    required this.availableMinutes,
    required this.energyLevel,
    required this.pain,
    required this.wantedFocus,
    required this.avoidedFocus,
    this.highRiskReason,
    this.highRiskMessage,
  });

  final String rawText;
  final int availableMinutes;
  final int energyLevel;
  final List<Map<String, dynamic>> pain;
  final List<String> wantedFocus;
  final List<String> avoidedFocus;
  final String? highRiskReason;
  final String? highRiskMessage;

  bool get isHighRisk => highRiskReason != null;

  ParsedCheckIn copyWith({
    String? rawText,
    int? availableMinutes,
    int? energyLevel,
    List<Map<String, dynamic>>? pain,
    List<String>? wantedFocus,
    List<String>? avoidedFocus,
  }) => ParsedCheckIn(
    rawText: rawText ?? this.rawText,
    availableMinutes: availableMinutes ?? this.availableMinutes,
    energyLevel: energyLevel ?? this.energyLevel,
    pain: pain ?? this.pain,
    wantedFocus: wantedFocus ?? this.wantedFocus,
    avoidedFocus: avoidedFocus ?? this.avoidedFocus,
    highRiskReason: highRiskReason,
    highRiskMessage: highRiskMessage,
  );

  List<String> get painAreas => pain
      .map((entry) => (entry['area'] as String?) ?? '')
      .where((area) => area.isNotEmpty)
      .toList();

  Map<String, dynamic> toCheckInJson(int? daysSinceLastWorkout) => {
    'raw_text': rawText,
    'available_minutes': availableMinutes,
    'energy_level': energyLevel,
    'days_since_last_workout': ?daysSinceLastWorkout,
    'pain': pain,
    'wanted_focus': wantedFocus,
    'avoided_focus': avoidedFocus,
  };

  String toSummaryText() {
    final parts = <String>['约 $availableMinutes 分钟'];
    if (wantedFocus.isNotEmpty) {
      parts.add(wantedFocus.map(_focusLabel).join(' + '));
    }
    if (avoidedFocus.isNotEmpty) {
      parts.add('避开${avoidedFocus.map(_focusLabel).join('、')}');
    }
    return parts.join(' · ');
  }

  static String _focusLabel(String code) => switch (code) {
    'full_body' => '全身',
    'chest' => '胸',
    'back' => '背',
    'legs' => '腿',
    'shoulders' => '肩',
    'arms' => '手臂',
    'core' => '核心',
    'cardio' => '有氧',
    _ => code,
  };
}

class CheckInParser {
  static const _highRiskRules = <(String, String)>[
    ('胸痛', 'chest_pain'),
    ('胸闷', 'chest_pain'),
    ('眩晕', 'dizziness'),
    ('晕厥', 'syncope'),
    ('眼前发黑', 'dizziness'),
    ('呼吸困难', 'dyspnea'),
    ('喘不上气', 'dyspnea'),
    ('锐痛', 'acute_sharp_pain'),
    ('刺痛', 'acute_sharp_pain'),
    ('放射痛', 'radiating_pain'),
    ('麻木', 'numbness'),
    ('剧痛', 'severe_pain'),
    ('严重拉伤', 'severe_injury'),
    ('骨折', 'severe_injury'),
    ('脱臼', 'severe_injury'),
  ];

  static ParsedCheckIn parse(
    String rawText, {
    int? overrideMinutes,
    int? overrideEnergy,
    List<String>? overrideWanted,
    List<String>? overrideAvoided,
    List<String>? overridePainAreas,
  }) {
    final text = rawText.trim();
    final minutes = (overrideMinutes ?? _parseMinutes(text)).clamp(10, 180);
    final energy = (overrideEnergy ?? _parseEnergy(text)).clamp(1, 5);
    final pain = _parsePain(text, overridePainAreas);
    final avoided = (overrideAvoided != null && overrideAvoided.isNotEmpty)
        ? overrideAvoided
        : _parseAvoidedFocus(text);
    final wanted = (overrideWanted != null && overrideWanted.isNotEmpty)
        ? overrideWanted
        : _parseWantedFocus(text, avoided);

    String? highRiskReason;
    String? highRiskMessage;
    for (final (keyword, code) in _highRiskRules) {
      if (text.contains(keyword)) {
        highRiskReason = code;
        highRiskMessage =
            '检测到“$keyword”等需要谨慎对待的信号，今天建议先停止训练，必要时及时咨询医生或专业人士。';
        break;
      }
    }
    if (highRiskReason == null && pain.isNotEmpty && energy <= 1) {
      highRiskReason = 'pain_and_low_readiness';
      highRiskMessage = '今天身体不适且精力偏低，建议先休息恢复，持续不适请咨询医生或康复师。';
    }

    return ParsedCheckIn(
      rawText: text,
      availableMinutes: minutes,
      energyLevel: energy,
      pain: pain,
      wantedFocus: wanted,
      avoidedFocus: avoided,
      highRiskReason: highRiskReason,
      highRiskMessage: highRiskMessage,
    );
  }

  static int _parseMinutes(String text) {
    if (text.contains('一个半小时') || text.contains('1.5小时') || text.contains('1.5 小时')) {
      return 90;
    }
    if (text.contains('半小时') || text.contains('半个小时')) {
      return 30;
    }
    final hourMatch = RegExp(r'(\d(?:\.\d)?)\s*(?:个)?小时').firstMatch(text);
    if (hourMatch != null) {
      final hours = double.tryParse(hourMatch.group(1) ?? '');
      if (hours != null && hours > 0) {
        return (hours * 60).round().clamp(10, 180);
      }
    }
    final minuteMatch = RegExp(r'(\d{1,3})\s*(?:分钟|分)').firstMatch(text);
    if (minuteMatch != null) {
      final minutes = int.tryParse(minuteMatch.group(1) ?? '');
      if (minutes != null && minutes >= 10) {
        return minutes.clamp(10, 180);
      }
    }
    if (text.contains('二十分钟')) return 20;
    if (text.contains('三十分钟')) return 30;
    if (text.contains('四十分钟')) return 40;
    if (text.contains('五十分钟')) return 50;
    if (text.contains('六十分钟')) return 60;
    if (text.contains('七十分钟')) return 70;
    return 60;
  }

  static int _parseEnergy(String text) {
    if (text.contains('很累') ||
        text.contains('特别累') ||
        text.contains('疲惫') ||
        text.contains('状态差') ||
        text.contains('没睡好')) {
      return 2;
    }
    if (text.contains('有点累') ||
        text.contains('状态一般') ||
        text.contains('还行')) {
      return 3;
    }
    if (text.contains('状态很好') ||
        text.contains('精力充沛') ||
        text.contains('状态不错')) {
      return 4;
    }
    return 3;
  }

  static List<Map<String, dynamic>> _parsePain(
    String text,
    List<String>? overrides,
  ) {
    final areas = <String>{};
    if (overrides != null) {
      for (final item in overrides) {
        if (item.trim().isNotEmpty && item != '暂无') areas.add(item.trim());
      }
    }
    const candidates = <String>[
      '腰',
      '下背',
      '膝盖',
      '膝',
      '肩膀',
      '肩',
      '颈',
      '手腕',
      '脚踝',
    ];
    final painContext =
        text.contains('疼') ||
        text.contains('痛') ||
        text.contains('不舒服') ||
        text.contains('酸痛') ||
        text.contains('劳损') ||
        text.contains('不适');
    if (painContext) {
      for (final area in candidates) {
        if (text.contains(area)) {
          areas.add(area);
        }
      }
    }
    return areas
        .map(
          (area) => <String, dynamic>{
            'area': area,
            'severity': 2,
            'description': text.length > 100 ? text.substring(0, 100) : text,
          },
        )
        .toList();
  }

  static List<String> _parseAvoidedFocus(String text) {
    final avoided = <String>{};
    const mapping = <String, String>{
      '腿': 'legs',
      '胸': 'chest',
      '背': 'back',
      '肩': 'shoulders',
      '手臂': 'arms',
      '有氧': 'cardio',
      '跑步': 'cardio',
      '核心': 'core',
      '腹': 'core',
    };
    for (final pattern in [
      RegExp(r'(?:不想练|不练|别练|避开|跳过|不做)([^，。,.；;]{1,8})'),
    ]) {
      for (final match in pattern.allMatches(text)) {
        final phrase = match.group(1) ?? '';
        for (final entry in mapping.entries) {
          if (phrase.contains(entry.key)) {
            avoided.add(entry.value);
          }
        }
      }
    }
    return avoided.toList();
  }

  static List<String> _parseWantedFocus(String text, List<String> avoided) {
    final wanted = <String>{};
    if (text.contains('全身')) wanted.add('full_body');
    if (text.contains('胸') && !avoided.contains('chest')) wanted.add('chest');
    if (text.contains('背') && !avoided.contains('back')) wanted.add('back');
    if (text.contains('腿') && !avoided.contains('legs')) wanted.add('legs');
    if (text.contains('肩') && !avoided.contains('shoulders')) {
      wanted.add('shoulders');
    }
    if (text.contains('手臂') && !avoided.contains('arms')) wanted.add('arms');
    if ((text.contains('核心') || text.contains('腹')) &&
        !avoided.contains('core')) {
      wanted.add('core');
    }
    if (text.contains('有氧') && !avoided.contains('cardio')) {
      wanted.add('cardio');
    }
    if (wanted.isEmpty) wanted.add('full_body');
    return wanted.toList();
  }
}
