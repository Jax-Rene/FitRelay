import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'program.dart';

class IntervalScreen extends StatefulWidget {
  const IntervalScreen(this.session, {super.key});
  final Session session;

  @override
  State<IntervalScreen> createState() => _IntervalScreenState();
}

class _IntervalScreenState extends State<IntervalScreen>
    with WidgetsBindingObserver {
  static const device = MethodChannel('ai.suilian.suilian_ai/device');
  final watch = Stopwatch();
  late final Timer timer;
  Session get run => widget.session;
  bool voice = true;
  bool closing = false;
  bool asking = false;

  Future<void> send(String name, [Map<String, Object>? args]) async {
    try {
      await device.invokeMethod<void>(name, args);
    } on PlatformException {
      // Timing and visual cues remain usable without a speech engine.
    } on MissingPluginException {
      // Non-Android platforms.
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(send('setWakelock', {'enabled': true}));
    timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (closing || run.paused || run.current.seconds == 0) return;
      final elapsed = watch.elapsed;
      watch.reset();
      if (run.tick(elapsed)) {
        changed();
      } else {
        setState(() {});
      }
    });
    cue();
  }

  void cue() {
    watch
      ..reset()
      ..start();
    HapticFeedback.mediumImpact();
    if (voice) {
      unawaited(send('programCue', {'text': run.current.title}));
    }
  }

  void changed() {
    if (run.finished) {
      finish();
      return;
    }
    cue();
    setState(() {});
  }

  void finish() {
    if (closing) return;
    closing = true;
    timer.cancel();
    unawaited(send('programStop'));
    Navigator.of(context).pop(true);
  }

  void togglePause() {
    if (closing) return;
    run.paused = !run.paused;
    if (run.paused) {
      unawaited(send('programStop'));
      watch.stop();
    } else {
      cue();
    }
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && !run.paused) togglePause();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer.cancel();
    watch.stop();
    unawaited(send('programStop'));
    unawaited(send('setWakelock', {'enabled': false}));
    super.dispose();
  }

  Future<void> end() async {
    if (asking || closing) return;
    asking = true;
    if (!run.paused) togglePause();
    final exit = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('结束本次训练？'),
        content: const Text('请先停稳设备。提前结束会保留已完成组数，阶段不会推进。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('返回')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('结束')),
        ],
      ),
    );
    asking = false;
    if (mounted && exit == true) finish();
  }

  @override
  Widget build(BuildContext context) {
    if (closing) return const SizedBox.shrink();
    final s = run.current;
    final timed = s.seconds > 0;
    final seconds = run.left.inMicroseconds ~/ 1000000 +
        (run.left.inMicroseconds % 1000000 == 0 ? 0 : 1);
    final time = '${(seconds ~/ 60).toString().padLeft(2, '0')}:'
        '${(seconds % 60).toString().padLeft(2, '0')}';
    final color = s.kind == StepKind.recover || s.kind == StepKind.slow
        ? const Color(0xff99dbba) : const Color(0xffff8057);
    final action = switch (s.kind) {
      StepKind.ready => '已到速，开始计时',
      StepKind.slow => '已降速，开始恢复',
      _ => '完成本组',
    };
    return PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) end();
      },
      child: Theme(
        data: ThemeData.dark(),
        child: Scaffold(
          backgroundColor: const Color(0xff1d201d),
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            leading: IconButton(onPressed: end, icon: const Icon(Icons.close)),
            title: Text(run.plan.title, overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                tooltip: voice ? '关闭语音' : '打开语音',
                onPressed: () {
                  setState(() => voice = !voice);
                  unawaited(send(voice && !run.paused ? 'programCue' : 'programStop',
                      {'text': s.title}));
                },
                icon: Icon(voice ? Icons.volume_up : Icons.volume_off),
              ),
            ],
          ),
          body: SafeArea(child: Center(child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(children: [
                Text('${s.block.name}  ·  第 ${s.round} / ${s.block.rounds[run.stage]} 组'),
                const SizedBox(height: 16),
                LinearProgressIndicator(value: run.completed / run.total, color: color),
                const SizedBox(height: 28),
                SizedBox.square(
                  dimension: 265,
                  child: Stack(alignment: Alignment.center, children: [
                    Positioned.fill(child: CircularProgressIndicator(
                      strokeWidth: 9, color: color, backgroundColor: Colors.white12,
                      value: timed ? run.left.inMicroseconds / (s.seconds * 1000000) : 1,
                    )),
                    Padding(
                      padding: const EdgeInsets.all(30),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(run.paused ? '已暂停' : s.title,
                          maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: color, fontSize: 20)),
                        FittedBox(child: Text(
                          timed ? time : s.kind == StepKind.slow
                              ? '${s.block.rest} 秒' : '${s.block.target} ${s.block.unit}',
                          style: const TextStyle(fontSize: 64, fontWeight: FontWeight.bold),
                        )),
                        if (!timed) const Text('等待确认'),
                      ]),
                    ),
                  ]),
                ),
                const SizedBox(height: 28),
                Text(run.index + 1 < run.steps.length
                    ? '接下来 · ${run.steps[run.index + 1].title}' : '最后一步'),
                const SizedBox(height: 12),
                Text(s.block.confirm ? '请手动控制设备，暂停计时不会停止跑步机。' : '切到后台将暂停训练。',
                  textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
                const SizedBox(height: 24),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: color,
                    foregroundColor: Colors.black, minimumSize: const Size.fromHeight(58)),
                  onPressed: () {
                    if (run.paused || timed) {
                      togglePause();
                    } else {
                      run.advance();
                      changed();
                    }
                  },
                  child: Text(run.paused ? '继续' : timed ? '暂停' : action),
                ),
                Wrap(alignment: WrapAlignment.center, children: [
                  TextButton(onPressed: end, child: const Text('提前结束')),
                  if (!run.paused && s.kind == StepKind.recover)
                    TextButton(onPressed: () {
                      run.advance(skip: true);
                      changed();
                    }, child: const Text('跳过恢复')),
                ]),
              ]),
            ),
          ))),
        ),
      ),
    );
  }
}
