class TrainingIntent {
  const TrainingIntent({
    required this.rawText,
    required this.summary,
    required this.availableMinutes,
    required this.energyLevel,
    required this.wantedFocus,
    required this.avoidedFocus,
    required this.updatedAtMs,
  });

  final String rawText;
  final String summary;
  final int availableMinutes;
  final int energyLevel;
  final List<String> wantedFocus;
  final List<String> avoidedFocus;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => {
    'raw_text': rawText,
    'summary': summary,
    'available_minutes': availableMinutes,
    'energy_level': energyLevel,
    'wanted_focus': wantedFocus,
    'avoided_focus': avoidedFocus,
    'updated_at_ms': updatedAtMs,
  };

  factory TrainingIntent.fromJson(Map<String, dynamic> json) => TrainingIntent(
    rawText: (json['raw_text'] as String?) ?? '',
    summary: (json['summary'] as String?) ?? '',
    availableMinutes: ((json['available_minutes'] as num?)?.toInt() ?? 60)
        .clamp(10, 180),
    energyLevel: ((json['energy_level'] as num?)?.toInt() ?? 3).clamp(1, 5),
    wantedFocus:
        (json['wanted_focus'] as List<dynamic>?)
            ?.map((item) => item.toString())
            .toList() ??
        const [],
    avoidedFocus:
        (json['avoided_focus'] as List<dynamic>?)
            ?.map((item) => item.toString())
            .toList() ??
        const [],
    updatedAtMs:
        (json['updated_at_ms'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch,
  );
}
