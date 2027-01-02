import '../models/coach_chat.dart';
import '../models/coach_memory.dart';
import '../models/exercise_catalog.dart';
import '../models/training_time_zone.dart';
import '../models/workout_record.dart';

/// Observations are recomputed from the signed-in account's evidence. They
/// are never persisted as confirmed preferences or used as plan exclusions.
class CoachInsight {
  const CoachInsight(
    this.id,
    this.label,
    this.content, {
    this.fromChat = false,
  });

  final String id;
  final String label;
  final String content;
  final bool fromChat;
}

class CoachInsights {
  const CoachInsights({this.items = const [], this.hasHidden = false});
  final List<CoachInsight> items;
  final bool hasHidden;

  List<String> get training => [
    for (final item in items)
      if (!item.fromChat) item.content,
  ];
}

List<CoachInsight> trainingInsights(
  Iterable<WorkoutRecord> records, {
  required DateTime now,
  TrainingTimeZone zone = const TrainingTimeZone.system(),
}) {
  final seen = <String>{};
  final recent =
      (records
              .where(
                (r) =>
                    !r.endedEarly &&
                    r.completedSets > 0 &&
                    r.durationSeconds > 0 &&
                    !r.completedAt.isAfter(now) &&
                    r.daysSinceCompletion(now, zone: zone) < 42 &&
                    seen.add(r.id),
              )
              .toList()
            ..sort((a, b) => b.completedAt.compareTo(a.completedAt)))
          .take(8)
          .toList();
  // Several short sessions on a single day do not establish a habit.
  if (recent.map((r) => r.daysSinceCompletion(now, zone: zone)).toSet().length <
      3) {
    return const [];
  }
  final n = recent.length;
  final seconds = recent.fold(0, (sum, r) => sum + r.durationSeconds);
  final average = (seconds / n / 60).round();
  final period = <String, int>{};
  final movements = <String, int>{};
  final names = <String, String>{};
  for (final r in recent) {
    final hour = zone.at(r.completedAt).hour;
    final time = switch (hour) {
      < 5 => '凌晨',
      < 11 => '上午',
      < 14 => '中午',
      < 18 => '下午',
      _ => '晚上',
    };
    period[time] = (period[time] ?? 0) + 1;
    // One vote per session, even for repeated sets, supersets or aliases.
    final unique = <String>{};
    for (final slug in {
      for (final e in r.completedSetsByExercise.entries)
        if (e.value > 0) e.key,
      for (final log in r.setLogs) log.exerciseSlug,
    }) {
      final name = exerciseDisplayName(slug);
      if (slug.isEmpty || slug.startsWith('custom_') || name == slug) continue;
      final key = exerciseSourceId(slug);
      if (!unique.add(key)) continue;
      names.putIfAbsent(key, () => name);
      movements[key] = (movements[key] ?? 0) + 1;
    }
  }
  final popular =
      movements.keys
          .where((key) => movements[key]! >= 3 && movements[key]! * 2 >= n)
          .toList()
        ..sort((a, b) => movements[b]!.compareTo(movements[a]!));
  final most = popular.firstOrNull;
  return [
    CoachInsight(
      'duration',
      '训练时长',
      '最近 $n 次完整训练，平均每次${average == 0 ? '不到 1 分钟' : ' $average 分钟'}。',
    ),
    for (final entry in period.entries)
      if (entry.value >= 3 && entry.value * 3 >= n * 2)
        CoachInsight(
          'period',
          '训练时段',
          entry.value == n
              ? '最近 $n 次训练都在${entry.key}结束。'
              : '最近 $n 次训练中，${entry.value} 次在${entry.key}结束。',
        ),
    if (most != null)
      CoachInsight(
        'movement',
        '常练动作',
        movements[most] == n
            ? '最近 $n 次训练都练了${names[most]}。'
            : '最近 $n 次训练中，${movements[most]} 次练了${names[most]}。',
      ),
  ];
}

String _key(String value) =>
    value.toLowerCase().replaceAll(RegExp(r'[\s，。！？、；：,.!?;:]+'), '');

final _correction = RegExp(r'^(?:我)?(?:以后|今后|现在|从现在起)?(?:改为|改成|改到|改回)');
final _remember = RegExp(
  r'^(?:请|请你)?(?:帮我记住|帮我记一下|帮我记|记住|记一下|记下来|别忘了)[：:,，\s]*',
);
final _transient = RegExp(
  r'今天|今晚|今早|这会儿|这阵子|最近几天|这次|这一次|明天|昨天|临时|暂时|这周|本周|这几天|刚才|这两天|下次|现在有|刚刚|要是|假如|如果|朋友|同事|家人|室友|不要记|不用记|别记|忘掉|忘记',
);
final _durable = RegExp(
  r'平时|通常|习惯|一般|常常|经常|固定|每[周天次晚早]|一周|一星期|每星期|工作日|周末|长期|以后|今后|改为|改成|一直|从现在起',
);
final _exercise = RegExp(
  r'练|健身|运动|锻炼|举铁|跑步|跑|有氧|力量|瑜伽|普拉提|游泳|骑车|器械|哑铃|杠铃|深蹲|硬拉|卧推|引体|拉伸|跳绳|分钟|组间|腿举|划船|推胸|下拉|俯卧撑|平板支撑|单车|腹|背|核心|胸|臀|肩|腿',
);
final _preference = RegExp(r'喜欢|偏好|偏爱|讨厌|更爱|不爱|不做|不练|不跑|别排|不想练|不想做|优先安排');
final _communication = RegExp(r'语气|鼓励我|提醒我|对我说|回复|回答|说话|讲解|叫我');
final _body = RegExp(
  r'(?:膝盖|膝|腰|右肩|左肩|肩膀|肩|手腕|脚踝|脖子|颈|背|胳膊|肘).*(?:疼|紧|痛|酸|伤|不适|热身|保护|不舒服)',
);
final _frequency = RegExp(r'(?:每周|一周|一星期|每星期).*?[一二三四五六七两1-7]\s*(?:次|天|回)');
final _bareFrequency = RegExp(
  r'^(?:我)?(?:平时|一般|通常|固定|以后|今后|现在|从现在起|改为|改成|改到|改回)*(?:每周|一周|一星期|每星期)[一二三四五六七两1-7](?:次|天|回)(?:吧|了)?$',
);
final _routineTarget = RegExp(
  r'跑步|游泳|骑车|单车|力量|有氧|瑜伽|普拉提|拉伸|跳绳|深蹲|硬拉|卧推|引体|腿举|划船|推胸|下拉|俯卧撑|平板支撑|练[腿胸背肩臀腹]|核心',
);
final _duration = RegExp(r'[0-9一二三四五六七八九十半两]+\s*(?:分钟|小时)');
final _daypart = RegExp(r'上午|早上|早晨|晨练|中午|午休|下午|傍晚|晚间|晚上|下班后|早练|夜练');
final _environment = RegExp(r'家里|在家|居家|健身房|户外|公司|健身室');
final _likeObject = RegExp(
  r'(?:喜欢|偏好|偏爱|讨厌|更爱|不爱)(?:做|练)?([^，。！？、,!?]{2,15})$',
);

/// Only single-valued facts share an identity. A leg-day preference must not
/// overwrite a back-day preference, or a weekend routine a weekday one.
String? _topic(String text) {
  final t = _key(text);
  var scope = t.contains('周末')
      ? 'weekend'
      : t.contains('工作日')
      ? 'weekday'
      : 'all';
  final target = _routineTarget.firstMatch(t)?.group(0);
  if (target != null) scope += '/$target';
  if (_frequency.hasMatch(t)) return 'frequency/$scope';
  if (_duration.hasMatch(t) && !RegExp('组间|休息|热身|有氧|跑步|拉伸').hasMatch(t)) {
    return 'duration/$scope';
  }
  if (_communication.hasMatch(t)) {
    if (t.contains('叫我')) return 'name';
    if (RegExp('简短|简洁|少说|详细|短点|啰嗦').hasMatch(t)) return 'length';
    if (t.contains('语气')) return 'tone';
  }
  if (_daypart.hasMatch(t) && _exercise.hasMatch(t)) return 'time/$scope';
  if (_environment.hasMatch(t) && _exercise.hasMatch(t)) return 'place/$scope';
  final object = _likeObject.firstMatch(t)?.group(1);
  return object == null ? null : 'like/$scope/$object';
}

List<({MemoryType type, String content})> _statements(String message) {
  final result = <({MemoryType type, String content})>[];
  if (RegExp(
    '别记|不要记|不用记|不要保存|别保存|不许记|不想让你记|不要存|别存|不要记录|不记入|忘掉|忘记|密码|手机号|身份证|验证码|访问密钥',
  ).hasMatch(message)) {
    return result;
  }
  for (final sentence in message.split(RegExp(r'[。！!；;\n]'))) {
    if (sentence.contains(RegExp(r'[？?]|吗\s*$|怎么办|是不是|能不能|要不要|建议我'))) continue;
    for (final raw in sentence.split(RegExp('[，,]'))) {
      final clause = raw.trim();
      final c = clause.replaceFirst(_remember, '').trim();
      if (c.runes.length < 3 || _transient.hasMatch(c)) continue;
      final remember = _remember.hasMatch(clause);
      final lasting = _durable.hasMatch(c);
      if (!remember &&
          !lasting &&
          (_transient.hasMatch(sentence) || RegExp('不想|别排').hasMatch(c))) {
        continue;
      }
      MemoryType? type;
      if (_body.hasMatch(c) && !RegExp('不疼|不痛|没有不适|没受伤|不再').hasMatch(c)) {
        type = MemoryType.constraint;
      } else if (_communication.hasMatch(c) &&
          (lasting || remember || _preference.hasMatch(c))) {
        type = MemoryType.communication;
      } else if (_preference.hasMatch(c) &&
          (_exercise.hasMatch(c) || remember)) {
        type = MemoryType.preference;
      } else if (lasting &&
          (_exercise.hasMatch(c) || _bareFrequency.hasMatch(_key(c)))) {
        type = _environment.hasMatch(c) ? MemoryType.context : MemoryType.habit;
      } else if (remember) {
        type = MemoryType.preference;
      }
      if (type != null) {
        var summary = c.replaceFirst(_correction, '').trim();
        if (summary.startsWith('我')) summary = summary.substring(1);
        if (summary.startsWith('平时每周')) summary = summary.substring(2);
        if (summary.runes.length < 3) continue;
        result.add((
          type: type,
          content: String.fromCharCodes(summary.runes.take(40)),
        ));
      }
    }
  }
  return result;
}

List<CoachMemory> learnFromChat(
  String message,
  List<CoachMemory> known,
  int now,
) {
  final result = <CoachMemory>[];
  final contents = known.map((m) => _key(m.content)).toSet();
  for (final item in _statements(message)) {
    if (result.length >= 3) break;
    final normalized = _key(item.content);
    if (normalized.isEmpty || contents.contains(normalized)) continue;
    final topic = item.type == MemoryType.constraint
        ? null
        : _topic(item.content);
    CoachMemory? old;
    if (topic != null) {
      final prior = known.where(
        (m) => m.type != MemoryType.constraint && _topic(m.content) == topic,
      );
      if (prior.any((m) => m.source != 'chat' || m.status != 'confirmed')) {
        continue;
      }
      old = prior.firstOrNull;
    }
    if (old == null &&
        contents.any(
          (k) =>
              k.length >= 4 &&
              normalized.length >= 4 &&
              (k.contains(normalized) || normalized.contains(k)),
        )) {
      continue;
    }
    if (topic != null) result.removeWhere((m) => _topic(m.content) == topic);
    result.add(
      CoachMemory(
        id: old?.id ?? 'mem_kimo_${now}_${contents.length}',
        type: item.type,
        content: item.content,
        source: 'chat',
        confidence: .9,
        status: 'confirmed',
        createdAtMs: old?.createdAtMs ?? now,
        updatedAtMs: old != null && now <= old.updatedAtMs
            ? old.updatedAtMs + 1
            : now,
      ),
    );
    contents.add(normalized);
  }
  return result;
}

/// Surface overlooked preferences from old conversations without replaying
/// them to a model or reviving a memory that was edited or deleted.
List<CoachInsight> conversationInsights(
  List<CoachChatMessage> messages,
  List<CoachMemory> known,
) {
  final covered = [...known, for (final m in messages) ...m.extractedMemories];
  final topics = covered
      .map((m) => _topic(m.content))
      .whereType<String>()
      .toSet();
  final results = <CoachInsight>[];
  for (final m in messages.reversed.where((m) => m.isUser)) {
    for (final (index, item) in _statements(
      m.content,
    ).indexed.toList().reversed) {
      final topic = _topic(item.content);
      if (topic == null ||
          item.type == MemoryType.constraint ||
          !topics.add(topic)) {
        continue;
      }
      if (covered.any(
        (old) =>
            _key(old.content).contains(_key(item.content)) ||
            _key(item.content).contains(_key(old.content)),
      )) {
        continue;
      }
      results.add(
        CoachInsight(
          'chat_${m.id}_$index',
          '过往对话',
          item.content,
          fromChat: true,
        ),
      );
      if (results.length == 2) return results;
    }
  }
  return results;
}
