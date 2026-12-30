final _clauseSplitPattern = RegExp(r'[，。,.；;！？!?\n]');

const _avoidedDegreeModifierPattern =
    r'(?:得|的)?(?:太|过|很|那么|这么|挺|蛮|特别|非常|过于|更|重|久|长|累|猛|狠|难|强|快|高|深|酸|大重量|高强度|超过|多(?![练做]))'
    r'|(?:\d+|[一二两三四五六七八九十半]+)\s*(?:分钟|分|小时|个小时|组|次|公里|km)';

final _avoidCardioPreferencePattern = RegExp(
  r'(?:(?:不喜欢|不太喜欢|不怎么(?:喜欢|爱|想)|讨厌|不爱|反感|排斥|拒绝|不想再?|不太想再?|不要再?|不能再?|不可以再?|不用|不需要|不再|不适合|不宜|禁止|(?<![特区个分告])别再?|请别再?|无|去掉|跳过|避开|不)(?:(?:让我|叫我|给我|帮我)?(?:再)?(?:去|继续)?(?:安排|排|加|做|练|训练|要))?\s*(?:任何)?有氧(?:运动|训练)?'
  r'|有氧(?:运动|训练)?\s*(?:今天|平时|一般|暂时|先|都|也|就|实在|真的|完全|绝对|千万){0,3}\s*(?:'
  r'(?:不喜欢|不太喜欢|讨厌|不爱|不想再?|不太想再?|不要再?|不能再?|不用|不需要|不再|(?<![特区个分告])别再?|不)(?:让我|叫我|给我|帮我)?(?:再)?(?:去|继续)?(?:安排|排|加|做|练|训练)'
  '(?!\\s*(?:$_avoidedDegreeModifierPattern))'
  r'|(?:不喜欢|不太喜欢|讨厌|不爱|不想再?|不太想再?|不要再?|不能再?|不用|不需要|不再|(?<![特区个分告])别再?)'
  '(?!\\s*(?:(?:让我|叫我|给我|帮我)?(?:再)?(?:去|继续)?(?:安排|排|加|做|练|训练)|(?:$_avoidedDegreeModifierPattern)))'
  r'|(?:做|练)不了|跳过|避开)'
  r'|avoid[_\s-]*cardio|no[_\s-]*cardio|dislike[_\s-]*cardio)',
  caseSensitive: false,
);

bool isAvoidCardioPreference(String rawText) {
  final text = rawText.trim();
  if (text.isEmpty) return false;
  for (final rawClause in text.split(_clauseSplitPattern)) {
    final clause = rawClause.trim();
    if (clause.isEmpty) continue;
    if (_avoidCardioPreferencePattern.hasMatch(clause)) {
      return true;
    }
  }
  return false;
}

enum _CoreIntent { pilates, deepCore }

// Treat the style and a following target as one mention, so a negation in
// “不练普拉提深层核心” applies to both. “深层肌肉” alone has no body area.
const _deepCoreTarget = r'深层的?(?:核心|腹肌)|(?:核心|腹部)深层|腹横肌|\bdeep[ -]core\b';
final _coreMention = RegExp(
  r'(普拉提|\bpilates\b)(?:式|的)?(?:\s*(?:'
  '$_deepCoreTarget|深层肌肉|深层肌群))?|$_deepCoreTarget',
  caseSensitive: false,
);
final _coreHistory = RegExp(
  r'昨天|昨日|前天|上次|上周|之前|以前|刚刚|刚才|已经|(?:练|做|上)(?:过|了|完)|\byesterday\b',
);
final _currentRequest = RegExp(r'今天|今晚|现在|这次|改练|改成|\btoday\b');
final _coreRejectedBefore = RegExp(
  r'(?:不(?:太想|想|要|能|用|喜欢|需要|适合|是)?|(?<![特区个分告])别|避开|跳过|去掉|取消|讨厌)'
  r'(?:再|继续|给我|安排|做|练|训练|任何|垫上)*\s*$|\b(?:no|not|avoid|skip)\s+$',
);
final _coreRejectedAfter = RegExp(
  r'^\s*(?:训练|课)?(?:今天|这次|先|暂时|已经)?'
  r'(?:(?:练|做|上)(?:过|完|了)|不适合|跳过|(?:不想?|不要|别)(?:练|做)?(?=\s*$|了|吧|改))',
);

_CoreIntent? _coreIntent(String text) {
  _CoreIntent? intent;
  for (final clause in text.toLowerCase().split(_clauseSplitPattern)) {
    for (final mention in _coreMention.allMatches(clause)) {
      final before = clause.substring(0, mention.start);
      final after = clause.substring(mention.end);
      if (before.lastIndexOf(_coreHistory) >
              before.lastIndexOf(_currentRequest) ||
          _coreRejectedBefore.hasMatch(before) ||
          _coreRejectedAfter.hasMatch(after)) {
        continue;
      }
      if (mention.group(1) != null) return _CoreIntent.pilates;
      intent = _CoreIntent.deepCore;
    }
  }
  return intent;
}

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
  bool get wantsPilates => _coreIntent(rawText) == _CoreIntent.pilates;
  bool get wantsDeepCore =>
      !avoidedFocus.contains('core') && _coreIntent(rawText) != null;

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
    if (wantsPilates) parts.add('普拉提');
    if (wantedFocus.isNotEmpty) {
      parts.add(
        wantedFocus
            .map(
              (focus) => focus == 'core' && wantsDeepCore
                  ? '深层核心'
                  : _focusLabel(focus),
            )
            .join(' + '),
      );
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

  static final _clauseBoundaryPattern = RegExp(r'[，。,.；;！？!?\n、]');
  static final _compoundHourMinutesPattern = RegExp(
    r'(?:(?<![\d.\-~～—])(\d{1,2})|(?<![零一二两三四五六七八九十百几\d])([一两三四五六七八九十]))\s*(?:个)?小时\s*(?:零\s*)?(?:(\d{1,2})\s*(?:分钟|分)|([二三四五]?十[一二三四五六七八九]?|[一二三四五六七八九])\s*分钟)',
  );
  static final _arabicHalfHourPattern = RegExp(
    r'(?<![\d.\-~～—])(\d{1,2})\s*(?:个半小时|(?:个)?小时半)',
  );
  static final _chineseHalfHourPattern = RegExp(
    r'(?<![零一二两三四五六七八九十百几\d])([一两三四五六七八九十])\s*(?:个半小时|(?:个)?小时半)',
  );
  static final _halfHourPattern = RegExp(r'(?<![零一二两三四五六七八九十百几个\d])半(?:个)?小时');
  static final _quarterHoursPattern = RegExp(
    r'(?<![零一二两三四五六七八九十百几.\d])([一二两三123])\s*刻钟',
  );
  static final _arabicHoursPattern = RegExp(
    r'(?<![\d.\-~～—])(\d{1,2}(?:\.\d)?)\s*(?:个)?小时',
  );
  static final _chineseHoursPattern = RegExp(
    r'(?<![零一二两三四五六七八九十百几\d])([一两三四五六七八九十])\s*(?:个)?小时',
  );
  static final _arabicMinutesPattern = RegExp(
    r'(?<![\d.\-~～—])(\d{1,3})\s*(?:分钟|分)',
  );
  static final _remainingArabicMinutesPattern = RegExp(
    r'(?<![\d.\-~～—])(\d{1,3})\s*(?:分钟|分(?=$|[\s，。,.；;！？!?\n、内以左右完搞了练做结收就要得后吧好即可])|minutes?\b|mins?\b)',
    caseSensitive: false,
  );
  static final _chineseMinutesPattern = RegExp(
    r'(?<![零一二两三四五六七八九十百几\d])([二三四五六七八九]?十[一二三四五六七八九]?|[一二两三四五六七八九])\s*分钟',
  );
  // Matches durations directly tied to non-workout background contexts such as
  // sleep, commuting, prolonged sitting/standing, or work/meetings.
  static final _backgroundDurationPrefixPattern = RegExp(
    r'(?:(?:睡觉|睡眠|午睡|小睡|补觉|睡|熬夜|开会|加班|上班|工作|办公|值班|上课|通勤|开车|坐车|乘车|搭车|堵车|坐地铁|搭地铁|乘地铁|坐公交|坐高铁|坐火车|坐飞机|赶路|忙)(?:了|过|着)?|(?:久|连续|一直|连)(?:坐|站)(?:了|过|着)?|(?:坐|站)(?:了|着|过)|(?:开会|会议)(?:开了|持续了|长达)?|路上(?:花了|花|走了|堵了)?|(?:睡眠|通勤|会议|工作|加班)(?:时间)?(?:只有|仅|仅有|不足|不到|不够))\s*(?:大概|大约|差不多|将近|不到|不够|不足|超过|超|足足|整整|至少|一共|总共|快|近|约|满|只)?\s*$',
  );
  static final _backgroundSplitPrefixPattern = RegExp(
    r'(?:开|加|上|坐|乘|搭|堵|补|睡)(?:了|过)?\s*(?:大概|大约|差不多|将近|不到|超过|超|足足|整整|快|近|约)?\s*$',
  );
  static final _backgroundSplitSuffixPattern = RegExp(
    r'^\s*(?:的)?(?:会议|会|班|课|车|地铁|公交|高铁|火车|飞机|午觉|觉)',
  );
  static final _backgroundDurationSuffixPattern = RegExp(
    r'^\s*(?:的(?:会|班|车|觉|午觉|通勤|会议|加班|工作|睡眠|午睡|车程|路程)|(?:会议|通勤|加班|睡眠|午睡|车程|路程))',
  );
  static final _workoutDurationPrefixPattern = RegExp(
    r'(?:只有|最多|至多|顶多|不超过|也就|只能练|可以练|能练|想练|要练|练个|练了?|训练|运动|健身|锻炼|有时间|空余|空闲|抽出|腾出|留出)\s*(?:大概|大约|差不多|约|最多|至多|也就|不到)?\s*$',
  );
  static final _workoutDurationSuffixPattern = RegExp(
    r'^\s*(?:的)?(?:训练|运动|健身|锻炼|练|左右(?:练|训练|运动))',
  );
  // Adjustment-specific cues and exclusions for remaining-time parsing.
  static final _onlyBoundariesOrSpacePattern = RegExp(r'^[\s，。,.；;！？!?\n、]*$');
  static final _remainingHardExcludedPrefixPattern = RegExp(
    r'(?:组间|间隔|间歇|每组|每个动作|单组|多练|加练|多做|再加|多加|增加|延长|拉长)',
  );
  static final _remainingElapsedPrefixPattern = RegExp(
    r'(?:练|做|运动|健身|锻炼|跑|走)(?:了|过)\s*(?:大概|大约|差不多|将近|不到|超过|超|足足|整整|至少|一共|总共|快|近|约)?\s*$',
  );
  static final _remainingSubActivityPattern = RegExp(
    r'(?:休息|歇|热身|拉伸|放松|冷身|有氧(?:运动|训练)?|跑步|快走|单车|椭圆机)',
  );
  static final _remainingSubActivityNegatedBeforePattern = RegExp(
    r'(?:不喜欢|不太喜欢|讨厌|不爱|不要再?|不想再?|不能再?|不可以再?|不用|不需要|不再|(?<![特区个分告])别再?|去掉|取消|删掉|跳过|避开|免掉|没有|无|不)(?:(?:让我|叫我|给我|帮我)?(?:再)?(?:去|继续)?(?:安排|排|加|做|练|训练|要))?\s*$',
  );
  static final _remainingSubActivityDoneBeforePattern = RegExp(
    r'(?:做|练|跑|走|骑)完了?\s*$',
  );
  static final _remainingSubActivityDoneAfterPattern = RegExp(
    r'^\s*(?:(?:做|练|跑|走|骑)?完了?|结束(?:了)?)',
  );
  static final _remainingExcludedSuffixPattern = RegExp(
    r'^\s*(?:的)?(?:休息|组间休息|热身|拉伸|放松|冷身|有氧|跑步|快走|单车|椭圆机)',
  );
  static final _relativeShortenPrefixPattern = RegExp(
    r'(?:缩短|压缩|压掉|精简掉?|改短|减少|减去|减掉|减|少(?:练|做|安排)|砍掉|去掉)\s*(?:个|大概|大约|差不多|约|至少)?\s*$',
  );
  static final _remainingCuePrefixPattern = RegExp(
    r'(?:只剩下?|还剩下?|剩下?|还有|仅剩|剩余|就剩|就只有|只有|仅有|最多|至多|顶多|不超过|不到|不够|也就|改(?:成|为|到)?|改短(?:到|成|为|至)|缩到|缩成|缩为|缩短(?:到|成|为|至)|压缩(?:到|成|为|至)|压到|精简(?:到|成|为|至)|减少?(?:到|成|为|至)|控到|控制在|限制在|调(?:到|成)|调整(?:到|成|为)?|只能(?:练|做)?|能练|就练|只练|再练|练个|(?:赶时间|(?<!睡眠)(?<!睡觉)(?<!休息)(?<!组间)(?<!热身)(?<!拉伸)时间(?:不够|不多|紧张|紧)|来不及)\s*(?:就|只|先|想|要|能|可以){0,2}(?:练个?|做个?)?)\s*(?:大概|大约|差不多|约|最多|至多|也就|不到)?\s*$',
  );
  static final _remainingCueSuffixPattern = RegExp(
    r'^\s*(?:左右)?(?:以内|之内|内|搞定|练完|做完|结束|收工|完成|就走|要走|得走|后(?:要|得)?(?:走|出门|出发|开会|上课|上班|回家))',
  );
  static final _remainingGlobalUrgencyPattern = RegExp(
    r'(?:赶时间|(?<!睡眠)(?<!睡觉)(?<!休息)(?<!组间)(?<!热身)(?<!拉伸)时间(?:不够|不多|紧张|紧)|来不及)',
  );
  static final _remainingStandaloneWrapperPattern = RegExp(
    r'^[\s、]*(?:(?:就|只|先|想|要|能|可以){0,2}(?:练个?|做个?)\s*)?(?:大概|大约|差不多|约|就)?\s*$',
  );
  static final _remainingStandaloneTailPattern = RegExp(
    r'^\s*(?:左右|吧|好了|就行|就可以|即可|了)?[\s、]*$',
  );
  static const _focusKeywordMap = <String, String>{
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
  static const _focusTermPattern =
      r'(?:(?:大|小)?腿部?|胸部?|胸肌|背部?|背肌|肩膀|肩部?|手臂|'
      '$_deepCoreTarget|核心|腹部?|腹肌|有氧(?:运动|训练)?|跑步)';
  static const _focusListPattern =
      '$_focusTermPattern(?:\\s*(?:和|跟|与|以及|及|或|或者|还有|、)\\s*$_focusTermPattern)*';
  static const _avoidedVerbPattern = r'(?:安排|加|排|做|训练|练)';
  static const _avoidedRecipientPattern = r'(?:让我|叫我|给我|帮我)';
  // Matches negation-before-focus forms within a clause, e.g. "不能练腿",
  // "今天不想再做有氧", "练不了腿", "不要练腿和肩", and "不要练腿改练胸".
  static final _prefixAvoidedFocusPattern = RegExp(
    '(?:'
    '(?:不需要|不用|不想再?|不要再?|不能再?|不可以再?|不适合|不宜|禁止|不再)'
    '(?:$_avoidedRecipientPattern)?(?:再)?(?:去|继续)?(?:$_avoidedVerbPattern)?'
    '|(?<![特区个分告])别再?(?:$_avoidedRecipientPattern(?:去|继续)?(?:$_avoidedVerbPattern)?|(?:去|继续)?$_avoidedVerbPattern|(?=\\s*(?:跑步|有氧)))'
    '|不(?:$_avoidedVerbPattern|(?=\\s*(?:跑步|有氧)))'
    '|(?:练|做)不了'
    '|避开|跳过'
    ')\\s*($_focusListPattern)',
  );
  // Matches topic-first avoidance forms within a clause, e.g. "腿不能练",
  // "腿部今天不能练", "肩膀先不练", "腿部暂时不练", and "腿先别练", while
  // skipping intensity/duration degree modifiers like "腿不要练太重".
  static final _suffixAvoidedFocusPattern = RegExp(
    '(?<![练做排加])($_focusListPattern)'
    '(?:\\s*(?:今天|今晚|这周|本周|最近|目前|这次|暂时|先|都|也|就|还是|实在|真的)){0,4}'
    '\\s*(?:'
    '(?:不能再?|不可以再?|不适合|不宜|禁止|不想再?|不要再?|不用|不需要|不再|(?<![特区个分告])别再?|不)'
    '(?:去|继续)?(?:$_avoidedVerbPattern|跑)'
    '|(?:练|做|跑)不了'
    '|避开|跳过'
    '|(?:不要|不需要|不用|禁止|不宜|不适合)(?=\\s*\$)'
    ')(?!\\s*(?:$_focusTermPattern|$_avoidedDegreeModifierPattern))',
  );
  static final _cantRunPattern = RegExp(r'跑不了步?');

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
    final avoided = <String>{
      if (overrideAvoided != null)
        for (final item in overrideAvoided)
          if (item.trim().isNotEmpty) item.trim(),
      ..._parseAvoidedFocus(text),
    }.toList();
    final filteredOverrideWanted = overrideWanted == null
        ? const <String>[]
        : <String>{
            for (final item in overrideWanted)
              if (item.trim().isNotEmpty && !avoided.contains(item.trim()))
                item.trim(),
          }.toList();
    final wanted = filteredOverrideWanted.isNotEmpty
        ? filteredOverrideWanted
        : _parseWantedFocus(text, avoided);

    String? highRiskReason;
    String? highRiskMessage;
    for (final (keyword, code) in _highRiskRules) {
      if (text.contains(keyword)) {
        highRiskReason = code;
        highRiskMessage = '检测到“$keyword”等需要谨慎对待的信号，今天建议先停止训练，必要时及时咨询医生或专业人士。';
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

  /// Extracts an explicit duration in minutes (clamped to 10..180), or returns
  /// null when the text has no clear unit-bearing workout duration.
  static int? parseExplicitMinutes(String rawText) {
    final text = rawText.trim();
    if (text.isEmpty) return null;

    final candidates = _extractDurationCandidates(text);
    if (candidates.isEmpty) return null;

    _DurationCandidate? firstWorkoutCandidate;
    _DurationCandidate? firstNeutralCandidate;

    for (final candidate in candidates) {
      final prefix = _clausePrefix(text, candidate.start);
      final suffix = _clauseSuffix(text, candidate.end);
      if (_isBackgroundDuration(prefix, suffix)) {
        continue;
      }
      if (_hasWorkoutDurationCue(prefix, suffix)) {
        firstWorkoutCandidate ??= candidate;
      } else {
        firstNeutralCandidate ??= candidate;
      }
    }

    final selected = firstWorkoutCandidate ?? firstNeutralCandidate;
    if (selected == null) return null;
    return selected.minutes.clamp(10, 180);
  }

  /// Extracts an explicit remaining/target duration in minutes (clamped to
  /// 5..180) for an in-session adjustment phrase while ignoring relative
  /// reductions, rest intervals, background durations, and already-elapsed
  /// workout time.
  static int? parseRemainingMinutes(String rawText) {
    final text = rawText.trim();
    if (text.isEmpty) return null;

    final candidates = _extractDurationCandidates(
      text,
      allowSingleDigitMinutes: true,
    );
    if (candidates.isEmpty) return null;

    final hasGlobalUrgency = _remainingGlobalUrgencyPattern.hasMatch(text);
    for (final candidate in candidates) {
      final prefix = _clausePrefix(text, candidate.start);
      final suffix = _clauseSuffix(text, candidate.end);
      if (_isExcludedRemainingContext(prefix, suffix)) {
        continue;
      }
      if (_relativeShortenPrefixPattern.hasMatch(prefix)) {
        continue;
      }
      final hasExplicitCue =
          _remainingCuePrefixPattern.hasMatch(prefix) ||
          _remainingCueSuffixPattern.hasMatch(suffix);
      if (hasExplicitCue) {
        return candidate.minutes.clamp(5, 180);
      }
      final isStandaloneDuration =
          _remainingStandaloneWrapperPattern.hasMatch(prefix) &&
          _remainingStandaloneTailPattern.hasMatch(suffix);
      if (isStandaloneDuration) {
        final clauseStart = candidate.start - prefix.length;
        final clauseEnd = candidate.end + suffix.length;
        final isSingleClause =
            _onlyBoundariesOrSpacePattern.hasMatch(
              text.substring(0, clauseStart),
            ) &&
            _onlyBoundariesOrSpacePattern.hasMatch(text.substring(clauseEnd));
        if (isSingleClause || hasGlobalUrgency) {
          return candidate.minutes.clamp(5, 180);
        }
      }
    }
    return null;
  }

  /// Extracts a relative session-wide reduction in minutes (clamped to 1..180),
  /// e.g. "缩短10分钟" or "再少练十分钟", while ignoring absolute targets
  /// ("缩短到10分钟") and sub-item reductions ("组间休息缩短1分钟").
  static int? parseRelativeShortenMinutes(String rawText) {
    final text = rawText.trim();
    if (text.isEmpty) return null;

    final candidates = _extractDurationCandidates(
      text,
      allowSingleDigitMinutes: true,
    );
    if (candidates.isEmpty) return null;

    for (final candidate in candidates) {
      final prefix = _clausePrefix(text, candidate.start);
      final suffix = _clauseSuffix(text, candidate.end);
      if (_isExcludedRemainingContext(prefix, suffix)) {
        continue;
      }
      if (_relativeShortenPrefixPattern.hasMatch(prefix)) {
        return candidate.minutes.clamp(1, 180);
      }
    }
    return null;
  }

  /// Returns true when the text expresses workout time shortage without needing
  /// an explicit number (e.g. "时间不够", "来不及", "时间不多", "时间紧", "赶时间").
  static bool hasTimeShortageCue(String rawText) {
    final text = rawText.trim();
    if (text.isEmpty) return false;
    return _remainingGlobalUrgencyPattern.hasMatch(text);
  }

  /// Extracts an explicit energy level (1..5), or returns null when the text
  /// does not explicitly describe fatigue/readiness.
  static int? parseExplicitEnergy(String rawText) {
    final text = rawText.trim();
    if (text.isEmpty) return null;
    if (text.contains('很累') ||
        text.contains('特别累') ||
        text.contains('疲惫') ||
        text.contains('状态差') ||
        text.contains('没睡好')) {
      return 2;
    }
    if (text.contains('有点累') || text.contains('状态一般') || text.contains('还行')) {
      return 3;
    }
    if (text.contains('状态很好') ||
        text.contains('精力充沛') ||
        text.contains('状态不错')) {
      return 4;
    }
    return null;
  }

  /// Extracts avoided focus codes explicitly mentioned in free text.
  static List<String> parseExplicitAvoidedFocus(String rawText) =>
      _parseAvoidedFocus(rawText.trim());

  static int _parseMinutes(String text) => parseExplicitMinutes(text) ?? 60;

  static int _parseEnergy(String text) => parseExplicitEnergy(text) ?? 3;

  static const _chineseDigits = <String, int>{
    '一': 1,
    '二': 2,
    '三': 3,
    '四': 4,
    '五': 5,
    '六': 6,
    '七': 7,
    '八': 8,
    '九': 9,
  };

  static List<_DurationCandidate> _extractDurationCandidates(
    String text, {
    bool allowSingleDigitMinutes = false,
  }) {
    final candidates = <_DurationCandidate>[];

    void addCandidate(int start, int end, int minutes) {
      for (final existing in candidates) {
        if (start < existing.end && end > existing.start) {
          return;
        }
      }
      candidates.add(
        _DurationCandidate(start: start, end: end, minutes: minutes),
      );
    }

    // Match compound spans before single units so adjacent hours+minutes are
    // captured together while separated durations stay distinct.
    for (final match in _compoundHourMinutesPattern.allMatches(text)) {
      final hours = match.group(1) != null
          ? int.tryParse(match.group(1)!)
          : _parseChineseHourNumber(match.group(2) ?? '');
      final mins = match.group(3) != null
          ? int.tryParse(match.group(3)!)
          : _parseChineseCompoundMinutes(match.group(4) ?? '');
      if (hours != null &&
          hours > 0 &&
          mins != null &&
          mins >= 1 &&
          mins <= 59) {
        addCandidate(match.start, match.end, hours * 60 + mins);
      }
    }

    for (final match in _arabicHalfHourPattern.allMatches(text)) {
      final hours = int.tryParse(match.group(1) ?? '');
      if (hours != null && hours > 0) {
        addCandidate(match.start, match.end, hours * 60 + 30);
      }
    }

    for (final match in _chineseHalfHourPattern.allMatches(text)) {
      final hours = _parseChineseHourNumber(match.group(1) ?? '');
      if (hours != null && hours > 0) {
        addCandidate(match.start, match.end, hours * 60 + 30);
      }
    }

    for (final match in _halfHourPattern.allMatches(text)) {
      addCandidate(match.start, match.end, 30);
    }

    for (final match in _quarterHoursPattern.allMatches(text)) {
      final token = match.group(1) ?? '';
      final quarters = _parseChineseHourNumber(token) ?? int.tryParse(token);
      if (quarters != null && quarters > 0) {
        addCandidate(match.start, match.end, quarters * 15);
      }
    }

    for (final match in _arabicHoursPattern.allMatches(text)) {
      final hours = double.tryParse(match.group(1) ?? '');
      if (hours != null && hours > 0) {
        addCandidate(match.start, match.end, (hours * 60).round());
      }
    }

    for (final match in _chineseHoursPattern.allMatches(text)) {
      final hours = _parseChineseHourNumber(match.group(1) ?? '');
      if (hours != null && hours > 0) {
        addCandidate(match.start, match.end, hours * 60);
      }
    }

    final arabicMinutesPattern = allowSingleDigitMinutes
        ? _remainingArabicMinutesPattern
        : _arabicMinutesPattern;
    final minArabicMinutes = allowSingleDigitMinutes ? 1 : 10;
    for (final match in arabicMinutesPattern.allMatches(text)) {
      final minutes = int.tryParse(match.group(1) ?? '');
      if (minutes != null && minutes >= minArabicMinutes) {
        addCandidate(match.start, match.end, minutes);
      }
    }

    for (final match in _chineseMinutesPattern.allMatches(text)) {
      final minutes = _parseChineseMinutesNumber(
        match.group(1) ?? '',
        allowSingleDigit: allowSingleDigitMinutes,
      );
      if (minutes != null) {
        addCandidate(match.start, match.end, minutes);
      }
    }

    candidates.sort((a, b) => a.start.compareTo(b.start));
    return candidates;
  }

  static String _clausePrefix(String text, int start) {
    final before = text.substring(0, start);
    final matches = _clauseBoundaryPattern.allMatches(before);
    if (matches.isEmpty) return before;
    return before.substring(matches.last.end);
  }

  static String _clauseSuffix(String text, int end) {
    final after = text.substring(end);
    final match = _clauseBoundaryPattern.firstMatch(after);
    if (match == null) return after;
    return after.substring(0, match.start);
  }

  static bool _isBackgroundDuration(String prefix, String suffix) =>
      _backgroundDurationPrefixPattern.hasMatch(prefix) ||
      _backgroundDurationSuffixPattern.hasMatch(suffix) ||
      (_backgroundSplitPrefixPattern.hasMatch(prefix) &&
          _backgroundSplitSuffixPattern.hasMatch(suffix));

  static bool _isExcludedRemainingContext(String prefix, String suffix) {
    if (_isBackgroundDuration(prefix, suffix)) return true;
    if (_remainingHardExcludedPrefixPattern.hasMatch(prefix) ||
        _remainingElapsedPrefixPattern.hasMatch(prefix) ||
        _remainingExcludedSuffixPattern.hasMatch(suffix)) {
      return true;
    }
    for (final match in _remainingSubActivityPattern.allMatches(prefix)) {
      final before = prefix.substring(0, match.start);
      final after = prefix.substring(match.end);
      final isNegated = _remainingSubActivityNegatedBeforePattern.hasMatch(
        before,
      );
      final isCompleted =
          _remainingSubActivityDoneBeforePattern.hasMatch(before) ||
          _remainingSubActivityDoneAfterPattern.hasMatch(after);
      if (!isNegated && !isCompleted) {
        return true;
      }
    }
    return false;
  }

  static bool _hasWorkoutDurationCue(String prefix, String suffix) =>
      _workoutDurationPrefixPattern.hasMatch(prefix) ||
      _workoutDurationSuffixPattern.hasMatch(suffix);

  static int? _parseChineseHourNumber(String token) => switch (token) {
    '两' => 2,
    '十' => 10,
    _ => _chineseDigits[token],
  };

  static int? _parseChineseMinutesNumber(
    String token, {
    bool allowSingleDigit = false,
  }) {
    if (allowSingleDigit) {
      if (token == '两') return 2;
      final single = _chineseDigits[token];
      if (single != null) return single;
    }
    final tenIndex = token.indexOf('十');
    if (tenIndex < 0) return null;
    final tensPart = token.substring(0, tenIndex);
    final onesPart = token.substring(tenIndex + 1);
    final tens = tensPart.isEmpty ? 1 : _chineseDigits[tensPart];
    final ones = onesPart.isEmpty ? 0 : _chineseDigits[onesPart];
    if (tens == null || ones == null) return null;
    final value = tens * 10 + ones;
    return value >= 10 && value <= 99 ? value : null;
  }

  static int? _parseChineseCompoundMinutes(String token) {
    final value = _parseChineseMinutesNumber(token, allowSingleDigit: true);
    return value != null && value <= 59 ? value : null;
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
    for (final rawClause in text.split(_clauseSplitPattern)) {
      final clause = rawClause.trim();
      if (clause.isEmpty) continue;
      for (final match in _prefixAvoidedFocusPattern.allMatches(clause)) {
        _collectAvoidedFocusCodes(match.group(1) ?? '', avoided);
      }
      for (final match in _suffixAvoidedFocusPattern.allMatches(clause)) {
        _collectAvoidedFocusCodes(match.group(1) ?? '', avoided);
      }
      if (_cantRunPattern.hasMatch(clause) || isAvoidCardioPreference(clause)) {
        avoided.add('cardio');
      }
    }
    return avoided.toList();
  }

  static void _collectAvoidedFocusCodes(String phrase, Set<String> avoided) {
    for (final entry in _focusKeywordMap.entries) {
      if (phrase.contains(entry.key)) {
        avoided.add(entry.value);
      }
    }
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
    // A rejected or historical deep-core phrase must not be reclassified
    // as a generic “核心” or “腹” request by the substring check.
    final otherFocus = text.replaceAll(_coreMention, '');
    if (!avoided.contains('core') &&
        (_coreIntent(text) != null ||
            otherFocus.contains('核心') ||
            otherFocus.contains('腹'))) {
      wanted.add('core');
    }
    if (text.contains('有氧') && !avoided.contains('cardio')) {
      wanted.add('cardio');
    }
    if (wanted.isEmpty) wanted.add('full_body');
    return wanted.toList();
  }
}

class _DurationCandidate {
  const _DurationCandidate({
    required this.start,
    required this.end,
    required this.minutes,
  });

  final int start;
  final int end;
  final int minutes;
}
