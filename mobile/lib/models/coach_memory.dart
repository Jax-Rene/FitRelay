enum MemoryType {
  preference('preference', '偏好'),
  constraint('constraint', '限制'),
  habit('habit', '习惯'),
  context('context', '场景'),
  communication('communication', '语气');

  const MemoryType(this.code, this.label);

  final String code;
  final String label;

  static MemoryType fromCode(String? code) {
    for (final value in MemoryType.values) {
      if (value.code == code) return value;
    }
    return MemoryType.preference;
  }
}

class CoachMemory {
  const CoachMemory({
    required this.id,
    required this.type,
    required this.content,
    required this.source,
    required this.confidence,
    required this.status,
    required this.createdAtMs,
    required this.updatedAtMs,
  });

  final String id;
  final MemoryType type;
  final String content;
  final String source;
  final double confidence;
  final String status;
  final int createdAtMs;
  final int updatedAtMs;

  CoachMemory copyWith({
    String? id,
    MemoryType? type,
    String? content,
    String? source,
    double? confidence,
    String? status,
    int? createdAtMs,
    int? updatedAtMs,
  }) => CoachMemory(
    id: id ?? this.id,
    type: type ?? this.type,
    content: content ?? this.content,
    source: source ?? this.source,
    confidence: confidence ?? this.confidence,
    status: status ?? this.status,
    createdAtMs: createdAtMs ?? this.createdAtMs,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'memory_type': type.code,
    'content': content,
    'source': source,
    'confidence': confidence,
    'status': status,
    'created_at_ms': createdAtMs,
    'updated_at_ms': updatedAtMs,
  };

  factory CoachMemory.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return CoachMemory(
      id: (json['id'] as String?) ?? 'mem_$now',
      type: MemoryType.fromCode(json['memory_type'] as String?),
      content: (json['content'] as String?) ?? '',
      source: (json['source'] as String?) ?? 'user',
      confidence: ((json['confidence'] as num?)?.toDouble() ?? 0.8).clamp(0, 1),
      status: (json['status'] as String?) ?? 'confirmed',
      createdAtMs: (json['created_at_ms'] as num?)?.toInt() ?? now,
      updatedAtMs: (json['updated_at_ms'] as num?)?.toInt() ?? now,
    );
  }
}
