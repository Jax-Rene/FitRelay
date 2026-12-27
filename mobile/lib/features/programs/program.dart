import 'dart:convert';

import '../../services/account_preferences.dart';

typedef Json = Map<String, dynamic>;

/// One block may vary its volume by stage. Manual work ends on confirmation.
class Block {
  const Block(this.name, this.rounds, this.target, this.rest, {
    this.unit = '秒', this.confirm = false, this.finishRest = false,
  });

  final String name;
  final List<int> rounds;
  final int target;
  final int rest;
  final String unit;
  final bool confirm;
  final bool finishRest;

  bool get timed => unit == '秒';

  Json toJson() => {
    'name': name, 'rounds': rounds, 'target': target, 'rest': rest,
    'unit': unit, 'confirm': confirm, 'finishRest': finishRest,
  };

  factory Block.read(Json j) => Block(
    j['name'], List<int>.from(j['rounds']), j['target'], j['rest'],
    unit: j['unit'], confirm: j['confirm'], finishRest: j['finishRest'],
  );
}

class Program {
  const Program(this.id, this.title, this.blocks, {
    this.metrics = const [], this.hint = '', this.stages = const [],
  });
  final String id;
  final String title;
  final List<Block> blocks;
  final List<String> metrics;
  final String hint;
  final List<String> stages;

  int get length => blocks.first.rounds.length;
  String label(int i) => stages.isEmpty ? '阶段 ${i + 1}' : stages[i];

  Json toJson() => {
    'id': id, 'title': title, 'blocks': blocks, 'metrics': metrics,
    'hint': hint, 'stages': stages,
  };

  factory Program.read(Json j) => Program(
    j['id'], j['title'],
    [for (final b in j['blocks']) Block.read(b)],
    metrics: List<String>.from(j['metrics']), hint: j['hint'],
    stages: List<String>.from(j['stages']),
  );
}

const _weeks = ['基线适应', '加速进阶', '爆发强化', '减量复测'];
const templates = [
  Program('incline', '坡度间歇跑', [
    Block('快跑', [4, 5, 6, 4], 8, 120, confirm: true, finishRest: true),
  ], stages: _weeks, metrics: ['速度 km/h', '坡度 %'],
    hint: '热身后夹好安全扣。到速后确认快跑，降速后确认慢走。设备需手动控制。最后慢走放松 5 分钟。复测沿用首次设置。'),
  Program('track', '直道加速与跳远', [
    Block('立定跳远', [3, 3, 3, 3], 1, 90, unit: '次'),
    Block('起跑', [3, 4, 4, 3], 10, 120, unit: '米'),
    Block('加速跑', [2, 2, 3, 2], 20, 180, unit: '米'),
  ], stages: _weeks, metrics: ['跳远 cm', '10 米秒数', '20 米秒数'],
    hint: '预留减速空间，完成后记录各项最好成绩。复测使用相同场地和计时方法。'),
  Program('core', '核心稳定', [
    Block('平板支撑', [2, 3, 3], 20, 40),
    Block('死虫式', [2, 2, 3], 8, 45, unit: '次'),
  ]),
  Program('pull', '辅助引体向上', [
    Block('辅助引体', [3, 3, 4, 3], 5, 90, unit: '次'),
  ], metrics: ['辅助重量 kg']),
];

enum StepKind { ready, work, slow, recover }

class Segment {
  const Segment(this.block, this.round, this.kind, this.seconds);
  final Block block;
  final int round;
  final StepKind kind;
  final int seconds;

  String get title => switch (kind) {
    StepKind.ready => '准备 · ${block.name}',
    StepKind.work => block.name,
    StepKind.slow => '请先减速',
    StepKind.recover => '恢复',
  };
}

List<Segment> schedule(Program p, int stage) {
  final result = <Segment>[];
  for (final b in p.blocks) {
    for (var i = 1; i <= b.rounds[stage]; i++) {
      void add(StepKind kind, [int seconds = 0]) =>
          result.add(Segment(b, i, kind, seconds));
      if (b.confirm) add(StepKind.ready);
      add(StepKind.work, b.timed ? b.target : 0);
      if (b.confirm) add(StepKind.slow);
      if (b.rest > 0 &&
          (i < b.rounds[stage] || b.finishRest || b != p.blocks.last)) {
        add(StepKind.recover, b.rest);
      }
    }
  }
  return result;
}

/// A delayed callback can finish only its current segment, never a future set.
class Session {
  Session(this.plan, this.stage) : steps = schedule(plan, stage) {
    _reset();
  }
  final Program plan;
  final int stage;
  final List<Segment> steps;
  int index = 0;
  int completed = 0;
  int skipped = 0;
  bool paused = false;
  Duration left = Duration.zero;
  bool get finished => index == steps.length;
  Segment get current => steps[index];
  int get total => steps.where((s) => s.kind == StepKind.work).length;
  bool get successful => finished && skipped == 0 && completed == total;

  void _reset() {
    left = finished ? Duration.zero : Duration(seconds: current.seconds);
  }

  bool tick(Duration delta) {
    if (paused || finished || current.seconds == 0 || delta.isNegative) {
      return false;
    }
    left -= delta;
    if (left > Duration.zero) return false;
    advance();
    return true;
  }

  void advance({bool skip = false}) {
    if (finished || paused) return;
    if (skip) {
      skipped++;
    } else if (current.kind == StepKind.work) {
      completed++;
    }
    index++;
    _reset();
  }

  int nextStage(int effort, int savedStage) {
    if (stage != savedStage || !successful || effort >= 2 ||
        stage + 1 >= plan.length) {
      return savedStage;
    }
    return stage + 1;
  }
}

class ProgramBook {
  ProgramBook(this.scope);
  final AccountPreferences scope;
  static const key = 'training_programs_v1';
  final custom = <Program>[];
  final progress = <String, int>{};
  final records = <Json>[];

  static Future<ProgramBook> load() async {
    final book = ProgramBook(await AccountPreferences.resolve());
    final raw = book.scope.getString(key);
    if (raw != null) {
      final data = jsonDecode(raw) as Json;
      for (final p in data['custom']) {
        book.custom.add(Program.read(p));
      }
      book.progress.addAll(Map<String, int>.from(data['progress']));
      book.records.addAll(List<Json>.from(data['records']));
    }
    return book;
  }

  Future<bool> save() async {
    try {
      return await scope.setString(key, jsonEncode({
        'custom': custom, 'progress': progress, 'records': records,
      }));
    } catch (_) {
      return false;
    }
  }
}
