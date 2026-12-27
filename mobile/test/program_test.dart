import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/programs/interval_screen.dart';
import 'package:suilian_ai/features/programs/program.dart';
import 'package:suilian_ai/features/programs/program_screen.dart';
import 'package:suilian_ai/services/local_store.dart';

void main() {
  test('equipment gates never charge acceleration or deceleration', () {
    final run = Session(templates.first, 0);
    expect(run.total, 4);
    expect(run.tick(const Duration(minutes: 5)), isFalse);
    run.advance();
    expect(run.left.inSeconds, 8);
    run.tick(const Duration(seconds: 3));
    run.paused = true;
    run.tick(const Duration(hours: 1));
    expect(run.left.inSeconds, 5);
    run.paused = false;
    run.tick(const Duration(hours: 1));
    expect(run.completed, 1);
    expect(run.current.kind, StepKind.slow);
    run.advance();
    expect(run.left.inSeconds, 120);
    run.tick(const Duration(seconds: 120));
    expect(run.current.round, 2);
    expect(run.current.kind, StepKind.ready);
  });

  test('only complete current sessions advance, never beyond last stage', () {
    for (final p in templates) {
      for (var i = 0; i < p.length; i++) {
        final r = Session(p, i);
        expect(r.nextStage(0, i), i);
        while (!r.finished) {
          r.advance();
        }
        expect(r.successful, isTrue);
        expect(r.nextStage(1, i), i + 1 == p.length ? i : i + 1);
        expect(r.nextStage(2, i), i);
        expect(r.nextStage(0, 99), 99);
      }
    }
  });

  test('skipping rest keeps the stage and preserves completed sets', () {
    final r = Session(templates.last, 0);
    expect(r.current.seconds, 0);
    r.advance();
    r.advance(skip: true);
    while (!r.finished) {
      r.advance();
    }
    expect(r.completed, 3);
    expect(r.nextStage(0, 0), 0);
  });

  test('multi-block data round-trips and transitions to manual reps', () {
    final p = Program.read(jsonDecode(jsonEncode(templates[2])));
    final r = Session(p, 0);
    expect(r.total, 4);
    for (var i = 0; i < 4; i++) {
      r.tick(const Duration(minutes: 2));
    }
    expect(r.current.block.unit, '次');
    expect(r.tick(const Duration(minutes: 1)), isFalse);
  });

  test('custom program and performance persist together', () async {
    SharedPreferences.setMockInitialValues({});
    final book = await ProgramBook.load();
    book.custom.add(const Program('custom', 'test', [
      Block('work', [2, 4], 3, 5),
    ], metrics: ['m']));
    book.records.add({'id': 'custom', 'metrics': {'m': 3.5}});
    book.progress['custom'] = 1;
    expect(await book.save(), isTrue);
    final other = await ProgramBook.load();
    expect(other.progress['custom'], 1);
    expect(other.records.single['metrics']['m'], 3.5);
    expect(other.custom.single.blocks.single.rounds, [2, 4]);
  });

  testWidgets('program picker opens on compact screens', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(320, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: ProgramScreen(store: FitRelayStore())));
    await tester.pumpAndSettle();
    expect(find.text('自定义专项'), findsOneWidget);
    await tester.tap(find.text('核心稳定'));
    await tester.pumpAndSettle();
    expect(find.text('阶段 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('timer waits for verbal cue confirmation and pauses', (tester) async {
    final r = Session(templates.first, 0);
    await tester.pumpWidget(MaterialApp(home: IntervalScreen(r)));
    await tester.pump(const Duration(seconds: 20));
    expect(r.index, 0);
    await tester.ensureVisible(find.text('已到速，开始计时'));
    await tester.tap(find.text('已到速，开始计时'));
    await tester.pump();
    await tester.tap(find.text('暂停'));
    await tester.pump(const Duration(seconds: 9));
    expect(r.completed, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
