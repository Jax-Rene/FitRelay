import '../widgets/coach_companion.dart';
import 'coach_memory.dart';

class CoachChatMessage {
  const CoachChatMessage({
    required this.id,
    required this.role,
    required this.content,
    this.mood = CoachMood.wave,
    this.extractedMemories = const [],
    required this.createdAtMs,
  });

  final String id;
  final String role;
  final String content;
  final CoachMood mood;
  final List<CoachMemory> extractedMemories;
  final int createdAtMs;

  bool get isUser => role == 'user';

  Map<String, dynamic> toJson() => {
    'id': id,
    'role': role,
    'content': content,
    'mood': mood.code,
    if (extractedMemories.isNotEmpty)
      'extracted_memories': extractedMemories.map((m) => m.toJson()).toList(),
    'created_at_ms': createdAtMs,
  };

  factory CoachChatMessage.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final rawExtracted = json['extracted_memories'];
    final extracted = rawExtracted is List
        ? rawExtracted
              .whereType<Map<String, dynamic>>()
              .map(CoachMemory.fromJson)
              .where((m) => m.content.trim().isNotEmpty)
              .toList()
        : const <CoachMemory>[];
    return CoachChatMessage(
      id: (json['id'] as String?)?.trim().isNotEmpty == true
          ? (json['id'] as String).trim()
          : 'msg_$now',
      role: (json['role'] as String?) == 'user' ? 'user' : 'assistant',
      content: (json['content'] as String?) ?? '',
      mood: CoachMood.fromCode(json['mood'] as String?),
      extractedMemories: extracted,
      createdAtMs: (json['created_at_ms'] as num?)?.toInt() ?? now,
    );
  }
}

class KimoChatTurnResult {
  const KimoChatTurnResult({
    required this.userMessage,
    required this.assistantMessage,
    required this.newMemories,
    required this.memories,
    required this.source,
  });

  final CoachChatMessage userMessage;
  final CoachChatMessage assistantMessage;
  final List<CoachMemory> newMemories;
  final List<CoachMemory> memories;
  final String source;
}
