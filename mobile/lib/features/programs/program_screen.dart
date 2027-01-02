import 'package:flutter/material.dart';

import '../../services/local_store.dart';
import '../../theme/app_theme.dart';
import 'interval_screen.dart';
import 'program.dart';

class ProgramScreen extends StatefulWidget {
  const ProgramScreen({super.key, required this.store});
  final FitRelayStore store;

  @override
  State<ProgramScreen> createState() => _ProgramScreenState();
}

class _ProgramScreenState extends State<ProgramScreen> {
  final load = ProgramBook.load();
  Program plan = templates.first;
  int? selected;
  bool busy = false;
  Session? pending;

  void message(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> create(ProgramBook book) async {
    final p = await showDialog<Program>(
      context: context, builder: (_) => const _Creator(),
    );
    if (p == null || !mounted) return;
    setState(() => busy = true);
    book.custom.add(p);
    final ok = await book.save();
    if (!ok) book.custom.removeLast();
    if (!mounted) return;
    if (!ok) message('保存失败，请检查当前账号后重试');
    setState(() {
      busy = false;
      if (ok) {
        plan = p;
        selected = null;
      }
    });
  }

  Future<void> start(ProgramBook book, int stage) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final active = await widget.store.loadActiveSession();
      if (!mounted) return;
      if (active != null) {
        message('请先结束当前训练，再启动专项');
        return;
      }
      if (!book.scope.isStillActive()) {
        message('账号已切换，请重新打开专项训练');
        return;
      }
      final run = Session(plan, stage);
      final ended = await Navigator.push<bool>(context, MaterialPageRoute<bool>(
        builder: (_) => IntervalScreen(run),
      ));
      if (mounted && ended == true) {
        pending = run;
        await review(book, run);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> review(ProgramBook book, Session run) async {
    final data = await showDialog<Json>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _Review(run),
    );
    if (!mounted) return;
    if (data == null) {
      setState(() => pending = null);
      return;
    }
    final zone = await widget.store.loadTrainingTimeZone();
    if (!mounted) return;
    data['date'] = zone.stamp(zone.now());
    final old = book.progress[plan.id] ?? 0;
    final next = run.nextStage(data['effort'], old);
    setState(() => busy = true);
    book.progress[plan.id] = next;
    book.records.insert(0, data);
    final ok = await book.save();
    if (!ok) {
      book.progress[plan.id] = old;
      book.records.removeAt(0);
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      if (ok) {
        selected = null;
        pending = null;
      }
    });
    message(!ok ? '保存失败，请重试' : next > old
        ? '已保存，下次进入${plan.label(next)}' : '已保存，当前进度不变');
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('专项训练')),
    body: SafeArea(child: FutureBuilder<ProgramBook>(
      future: load,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('无法读取专项记录，原数据已保留'));
        }
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final book = snapshot.requireData;
        final current = book.progress[plan.id] ?? 0;
        final stage = selected ?? current;
        final locked = busy || pending != null;
        final logs = book.records.where((r) => r['id'] == plan.id).toList();
        final baseline = logs.where((r) => r['stage'] == 0 && r['full'] == true).lastOrNull;
        return Center(child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(padding: const EdgeInsets.all(18), children: [
            Wrap(spacing: 8, children: [
              for (final p in [...book.custom, ...templates])
                ChoiceChip(
                  label: Text(p.title), selected: p == plan,
                  onSelected: locked ? null : (_) => setState(() {
                    plan = p;
                    selected = null;
                  }),
                ),
              ActionChip(avatar: const Icon(Icons.add, size: 18),
                label: const Text('自定义专项'),
                onPressed: locked ? null : () => create(book)),
            ]),
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(color: const Color(0xff232722),
                borderRadius: BorderRadius.circular(24)),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('当前进度   ${current + 1} / ${plan.length}',
                  style: const TextStyle(color: Color(0xffff9670))),
                const SizedBox(height: 10),
                Text(plan.title, style: const TextStyle(color: Colors.white,
                  fontWeight: FontWeight.bold, fontSize: 26)),
                const SizedBox(height: 16),
                LinearProgressIndicator(value: (current + 1) / plan.length,
                  color: context.colors.accent, backgroundColor: Colors.white24),
              ]),
            ),
            const SizedBox(height: 16),
            Wrap(spacing: 6, children: [
              for (var i = 0; i < plan.length; i++)
                ChoiceChip(label: Text(plan.label(i)), selected: stage == i,
                  onSelected: locked ? null : (_) => setState(() => selected = i)),
            ]),
            const SizedBox(height: 12),
            Card(child: Padding(padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final b in plan.blocks)
                  ListTile(contentPadding: EdgeInsets.zero,
                    leading: Icon(b.timed ? Icons.timer_outlined : Icons.repeat,
                      color: context.colors.accent),
                    title: Text(b.name),
                    subtitle: Text('${b.rounds[stage]} 组 × ${b.target} ${b.unit} · 恢复 ${b.rest} 秒')),
                if (plan.hint.isNotEmpty) Text(plan.hint),
                if (baseline != null) ...[
                  const SizedBox(height: 12),
                  Text('首次完整记录 · ${describe(baseline)}'),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: busy ? null : () => pending == null
                      ? start(book, stage) : review(book, pending!),
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54)),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(pending != null ? '重新保存复盘' : '已热身，开始训练'),
                ),
              ]),
            )),
            const SizedBox(height: 12),
            Text(stage != current ? '本次为选练，不改变进度。'
              : '完整完成且体感不吃力才进阶。切到后台自动暂停。'),
            const SizedBox(height: 24),
            Text('专项记录 · 仅本机', style: Theme.of(context).textTheme.titleMedium),
            if (logs.isEmpty) const ListTile(title: Text('完成首次训练后在这里查看成绩')),
            for (final r in logs)
              ListTile(contentPadding: EdgeInsets.zero,
                title: Text('${plan.label(r['stage'])} · ${r['done']}/${r['total']} 组'
                  '${r['full'] == true ? '' : ' · 未完整完成'}'),
                subtitle: Text("${r['date']} · ${describe(r)}")),
          ]),
        ));
      },
    )),
  );
}

const _efforts = ['轻松', '刚好', '吃力'];

String describe(Json r) => [
  _efforts[r['effort']],
  for (final e in (r['metrics'] as Map).entries) '${e.key} ${e.value}',
].join(' · ');

class _Review extends StatefulWidget {
  const _Review(this.run);
  final Session run;

  @override
  State<_Review> createState() => _ReviewState();
}

class _ReviewState extends State<_Review> {
  int? effort;
  final metrics = <String, double>{};
  final form = GlobalKey<FormState>();

  @override
  Widget build(BuildContext context) {
    final r = widget.run;
    return AlertDialog(
      scrollable: true,
      title: Text('已完成 ${r.completed} / ${r.total} 组'),
      content: Form(key: form, child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (!r.successful) const Text('提前结束或跳过了恢复，保留当前进度。'),
        if (r.plan.hint.isNotEmpty) Text(r.plan.hint),
        const SizedBox(height: 12),
        Wrap(spacing: 6, children: [
          for (var i = 0; i < _efforts.length; i++)
            ChoiceChip(label: Text(_efforts[i]), selected: effort == i,
              onSelected: (_) => setState(() => effort = i)),
        ]),
        for (final label in r.plan.metrics)
          TextFormField(
            decoration: InputDecoration(labelText: label, hintText: '可选'),
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            validator: (v) {
              if (v == null || v.trim().isEmpty) return null;
              final n = double.tryParse(v.trim());
              return n == null || !n.isFinite || n < 0 ? '请输入非负数' : null;
            },
            onSaved: (v) {
              final n = double.tryParse(v ?? '');
              if (n != null) metrics[label] = n;
            },
          ),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('不保存')),
        FilledButton(onPressed: effort == null ? null : () {
          if (!form.currentState!.validate()) return;
          form.currentState!.save();
          Navigator.pop(context, <String, dynamic>{
            'id': r.plan.id, 'stage': r.stage, 'done': r.completed,
            'total': r.total, 'full': r.successful, 'effort': effort,
            'metrics': metrics,
          });
        }, child: const Text('保存记录')),
      ],
    );
  }
}

class _Creator extends StatefulWidget {
  const _Creator();

  @override
  State<_Creator> createState() => _CreatorState();
}

class _CreatorState extends State<_Creator> {
  final key = GlobalKey<FormState>();
  String name = '', action = '', metric = '', unit = '秒';
  String volumes = '3,4,5,3', target = '20', rest = '60';
  bool confirm = false;

  List<int> get rounds => volumes.split(RegExp('[,，]'))
      .map((v) => int.tryParse(v.trim()) ?? 0).toList();

  Widget field(String label, ValueChanged<String> set, {String initial = '',
      int? min, int max = 3600, bool optional = false, bool stages = false}) =>
    TextFormField(
      decoration: InputDecoration(labelText: label),
      initialValue: initial,
      maxLength: 48,
      onChanged: (v) => set(v.trim()),
      keyboardType: min == null ? TextInputType.text : TextInputType.number,
      validator: (v) {
        if (optional) return null;
        if (v == null || v.trim().isEmpty) return '请填写';
        if (stages && (rounds.length > 16 || rounds.any((n) => n < 1 || n > 50))) {
          return '最多 16 阶段，每阶段 1–50 组，用逗号分隔';
        }
        if (min != null) {
          final n = int.tryParse(v);
          if (n == null || n < min || n > max) return '请输入 $min–$max 的整数';
        }
        return null;
      },
    );

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true, title: const Text('自定义专项'),
    content: Form(key: key, child: Column(mainAxisSize: MainAxisSize.min, children: [
      field('专项名称', (v) => name = v),
      field('动作名称', (v) => action = v),
      field('各阶段组数，逗号分隔', (v) => volumes = v, initial: volumes, stages: true),
      Wrap(spacing: 8, children: [
        for (final u in ['秒', '次', '米'])
          ChoiceChip(label: Text(u), selected: unit == u,
            onSelected: (_) => setState(() {
              unit = u;
              if (u != '秒') confirm = false;
            })),
      ]),
      field('每组目标（$unit）', (v) => target = v, initial: target, min: 1),
      field('恢复秒数', (v) => rest = v, initial: rest, min: 0),
      if (unit == '秒')
        SwitchListTile(contentPadding: EdgeInsets.zero,
          title: const Text('到速与降速后确认'),
          value: confirm, onChanged: (v) => setState(() => confirm = v)),
      field('成绩指标及单位（选填）', (v) => metric = v, optional: true),
    ])),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      FilledButton(onPressed: () {
        if (!key.currentState!.validate()) return;
        Navigator.pop(context, Program('custom-${DateTime.now().microsecondsSinceEpoch}', name, [
          Block(action, rounds, int.parse(target), int.parse(rest),
            unit: unit, confirm: confirm, finishRest: confirm),
        ], metrics: [if (metric.isNotEmpty) metric]));
      }, child: const Text('创建')),
    ],
  );
}
