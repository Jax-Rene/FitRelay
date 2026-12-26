import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:suilian_ai/models/set_timer.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';

ActiveWorkoutSession _buildSession({
  SetTimer? setTimer,
  List<CompletedSetLog> completedSetLogs = const [],
}) {
  const plan = WorkoutPlan(
    id: 'plan_cardio_1',
    title: '有氧计时训练',
    goalSummary: '完成跑步机快走',
    coachMessage: '稳住配速',
    estimatedMinutes: 20,
    source: 'local',
    exercises: [
      WorkoutExercise(
        itemId: 'item_cardio_1',
        slug: 'incline_treadmill_walk',
        name: '跑步机快走',
        blockType: 'cardio',
        sets: 1,
        repsMin: 15,
        repsMax: 15,
        targetDurationSeconds: 900,
        restSeconds: 0,
        loadKg: 0,
        cue: '保持稳定呼吸',
      ),
    ],
  );
  return ActiveWorkoutSession(
    sessionId: 'session_1',
    plan: plan,
    startedAtMs: 1700000000000,
    currentExerciseIndex: 0,
    perExerciseSetIndex: const {0: 1},
    completedSetsBySlot: const {},
    lastLogIndexBySlot: const {},
    perExerciseLoadKg: const {0: 0},
    perExerciseReps: const {0: 15},
    perExerciseRestSeconds: const {0: 0},
    completedSetLogs: completedSetLogs,
    skippedExerciseIndices: const [],
    setTimer: setTimer,
    updatedAtMs: 1700000001000,
  );
}

void main() {
  group('SetTimer lifecycle and precision', () {
    test('initial state is unstarted and immutable', () {
      final timer = SetTimer(
        itemId: 'item_cardio_1',
        setIndex: 1,
        targetSeconds: 900,
      );

      expect(timer.isRunning, isFalse);
      expect(timer.endsAtMs, isNull);
      expect(timer.elapsedMs, 0);
      expect(timer.startedAtMs, isNull);
      expect(timer.elapsedMsAt(1700000000000), 0);
      expect(timer.remainingSecondsAt(1700000000000), 900);
      expect(timer.isDoneAt(1700000000000), isFalse);
    });

    test('start, pause, and resume preserve sub-second milliseconds', () {
      final initial = SetTimer(
        itemId: 'item_run',
        setIndex: 1,
        targetSeconds: 60,
      );

      final running1 = initial.start(1000);
      expect(running1.isRunning, isTrue);
      expect(running1.startedAtMs, 1000);
      expect(running1.endsAtMs, 61000);
      expect(running1.elapsedMsAt(1400), 400);
      expect(running1.remainingSecondsAt(1400), 60);

      final paused1 = running1.pause(1400);
      expect(paused1.isRunning, isFalse);
      expect(paused1.startedAtMs, isNull);
      expect(paused1.endsAtMs, isNull);
      expect(paused1.elapsedMs, 400);
      expect(paused1.elapsedMsAt(9999), 400);
      expect(paused1.remainingSecondsAt(9999), 60);

      final running2 = paused1.start(5000);
      expect(running2.isRunning, isTrue);
      expect(running2.elapsedMs, 400);
      expect(running2.startedAtMs, 5000);
      expect(running2.endsAtMs, 64600);

      final paused2 = running2.pause(5400);
      expect(paused2.elapsedMs, 800);
      expect(paused2.remainingSecondsAt(9000), 60);

      final paused3 = paused2.start(9000).pause(9400);
      expect(paused3.elapsedMs, 1200);
      expect(paused3.remainingSecondsAt(10000), 59);
    });

    test('remainingSecondsAt rounds up and matches isDoneAt boundary', () {
      final running = SetTimer(
        itemId: 'item_bike',
        setIndex: 1,
        targetSeconds: 10,
      ).start(1000);

      expect(running.remainingSecondsAt(1000), 10);
      expect(running.remainingSecondsAt(1001), 10);
      expect(running.remainingSecondsAt(1999), 10);
      expect(running.remainingSecondsAt(2000), 9);
      expect(running.remainingSecondsAt(10999), 1);
      expect(running.isDoneAt(10999), isFalse);

      expect(running.elapsedMsAt(11000), 10000);
      expect(running.remainingSecondsAt(11000), 0);
      expect(running.isDoneAt(11000), isTrue);

      expect(running.elapsedMsAt(50000), 10000);
      expect(running.remainingSecondsAt(50000), 0);
      expect(running.isDoneAt(50000), isTrue);
    });

    test('duplicate start and pause calls are idempotent', () {
      final initial = SetTimer(
        itemId: 'item_row',
        setIndex: 1,
        targetSeconds: 120,
      );

      expect(initial.pause(1000), same(initial));

      final running = initial.start(1000);
      expect(running.start(2500), same(running));
      expect(running.startedAtMs, 1000);
      expect(running.endsAtMs, 121000);

      final paused = running.pause(3333);
      expect(paused.pause(9999), same(paused));
      expect(paused.elapsedMs, 2333);
    });

    test('completed timer cannot be accidentally restarted until reset', () {
      final running = SetTimer(
        itemId: 'item_plank',
        setIndex: 2,
        targetSeconds: 30,
      ).start(1000);

      final donePaused = running.pause(35000);
      expect(donePaused.isRunning, isFalse);
      expect(donePaused.elapsedMs, 30000);
      expect(donePaused.isDoneAt(35000), isTrue);
      expect(donePaused.start(40000), same(donePaused));
      expect(donePaused.start(40000).isRunning, isFalse);

      // Calling start on a running timer after it already passed endsAtMs
      // settles it as done instead of restarting.
      final settledByStart = running.start(40000);
      expect(settledByStart.isRunning, isFalse);
      expect(settledByStart.elapsedMs, 30000);
      expect(settledByStart.startedAtMs, isNull);
      expect(settledByStart.start(45000), same(settledByStart));

      final resetTimer = donePaused.reset();
      expect(resetTimer.itemId, 'item_plank');
      expect(resetTimer.setIndex, 2);
      expect(resetTimer.targetSeconds, 30);
      expect(resetTimer.elapsedMs, 0);
      expect(resetTimer.startedAtMs, isNull);
      expect(resetTimer.isRunning, isFalse);
      expect(resetTimer.isDoneAt(50000), isFalse);
      expect(resetTimer.reset(), same(resetTimer));

      final restarted = resetTimer.start(50000);
      expect(restarted.isRunning, isTrue);
      expect(restarted.endsAtMs, 80000);
    });

    test('negative clock delta clamps to zero without losing elapsedMs', () {
      final running = SetTimer(
        itemId: 'item_run',
        setIndex: 1,
        targetSeconds: 60,
        elapsedMs: 4500,
        startedAtMs: 20000,
      );

      expect(running.elapsedMsAt(15000), 4500);
      expect(running.remainingSecondsAt(15000), 56);
      expect(running.isDoneAt(15000), isFalse);

      final paused = running.pause(15000);
      expect(paused.elapsedMs, 4500);
      expect(paused.startedAtMs, isNull);
    });

    test('constructor enforces 1s..10800s target and elapsedMs bounds', () {
      final tooShort = SetTimer(
        itemId: 'short',
        setIndex: 1,
        targetSeconds: 0,
        elapsedMs: -50,
      );
      expect(tooShort.targetSeconds, SetTimer.minTargetSeconds);
      expect(tooShort.elapsedMs, 0);

      final tooLong = SetTimer(
        itemId: 'long',
        setIndex: 1,
        targetSeconds: 99999,
        elapsedMs: 999999999,
        startedAtMs: 1000,
      );
      expect(tooLong.targetSeconds, SetTimer.maxTargetSeconds);
      expect(tooLong.elapsedMs, SetTimer.maxTargetSeconds * 1000);
      expect(tooLong.startedAtMs, isNull);
      expect(tooLong.isRunning, isFalse);
    });

    test(
      'background elapsed time is computed accurately after JSON restore',
      () {
        const t0 = 1700000000000;
        final started = SetTimer(
          itemId: 'item_cardio_1',
          setIndex: 1,
          targetSeconds: 900,
        ).start(t0);

        // Pause after 90.5s, resume 30s later, then go to background for 5 min.
        final resumed = started.pause(t0 + 90500).start(t0 + 120500);
        final encoded = jsonEncode(resumed.toJson());
        final restored = SetTimer.tryParse(jsonDecode(encoded));

        expect(restored, isNotNull);
        expect(restored, resumed);
        expect(restored!.isRunning, isTrue);

        const afterBackground = t0 + 120500 + 300000;
        expect(restored.elapsedMsAt(afterBackground), 390500);
        expect(restored.remainingSecondsAt(afterBackground), 510);
        expect(restored.isDoneAt(afterBackground), isFalse);

        // Still in background past total duration.
        const wayLater = t0 + 2000000;
        expect(restored.elapsedMsAt(wayLater), 900000);
        expect(restored.remainingSecondsAt(wayLater), 0);
        expect(restored.isDoneAt(wayLater), isTrue);
      },
    );
  });

  group('SetTimer serialization and tryParse resilience', () {
    test('round-trips paused and running timers cleanly', () {
      final paused = SetTimer(
        itemId: 'item_1',
        setIndex: 1,
        targetSeconds: 1,
        elapsedMs: 250,
      );
      final pausedJson = paused.toJson();
      expect(pausedJson.containsKey('started_at_ms'), isFalse);
      expect(SetTimer.tryParse(pausedJson), paused);

      final running = SetTimer(
        itemId: 'item_2',
        setIndex: 3,
        targetSeconds: 10800,
        elapsedMs: 12345,
        startedAtMs: 1700000000000,
      );
      final runningJson = running.toJson();
      expect(runningJson['started_at_ms'], 1700000000000);
      expect(SetTimer.tryParse(runningJson), running);
    });

    test('accepts a minimal timer', () {
      final minimal = SetTimer.tryParse({
        'item_id': ' cardio_1 ',
        'set_index': 1,
        'target_seconds': 600,
      });
      expect(
        minimal,
        SetTimer(
          itemId: 'cardio_1',
          setIndex: 1,
          targetSeconds: 600,
          elapsedMs: 0,
        ),
      );
    });

    test(
      'returns null for invalid types, empty IDs, negatives, and overflow',
      () {
        final invalidPayloads = <Object?>[
          null,
          'not_a_map',
          123,
          true,
          <dynamic>[],
          <String, dynamic>{},
          {'item_id': '', 'set_index': 1, 'target_seconds': 60},
          {'item_id': '   ', 'set_index': 1, 'target_seconds': 60},
          {'item_id': 42, 'set_index': 1, 'target_seconds': 60},
          {'item_id': 'a', 'set_index': 0, 'target_seconds': 60},
          {'item_id': 'a', 'set_index': -1, 'target_seconds': 60},
          {'item_id': 'a', 'set_index': '1', 'target_seconds': 60},
          {'item_id': 'a', 'set_index': 1.5, 'target_seconds': 60},
          {'item_id': 'a', 'set_index': 999999, 'target_seconds': 60},
          {'item_id': 'a', 'set_index': 1, 'target_seconds': 0},
          {'item_id': 'a', 'set_index': 1, 'target_seconds': -10},
          {'item_id': 'a', 'set_index': 1, 'target_seconds': 10801},
          {'item_id': 'a', 'set_index': 1, 'target_seconds': '60'},
          {'item_id': 'a', 'set_index': 1, 'target_seconds': 60.5},
          {'item_id': 'a', 'set_index': 1, 'target_seconds': double.nan},
          {'item_id': 'a', 'set_index': 1, 'target_seconds': double.infinity},
          {
            'item_id': 'a',
            'set_index': 1,
            'target_seconds': 60,
            'elapsed_ms': -1,
          },
          {
            'item_id': 'a',
            'set_index': 1,
            'target_seconds': 60,
            'elapsed_ms': 60001,
          },
          {
            'item_id': 'a',
            'set_index': 1,
            'target_seconds': 60,
            'elapsed_ms': '100',
          },
          {
            'item_id': 'a',
            'set_index': 1,
            'target_seconds': 60,
            'started_at_ms': -1,
          },
          {
            'item_id': 'a',
            'set_index': 1,
            'target_seconds': 60,
            'started_at_ms': 9223372036854775807,
          },
          {
            'item_id': 'a',
            'set_index': 1,
            'target_seconds': 60,
            'started_at_ms': '1000',
          },
          {
            'item_id': 'a',
            'set_index': 1,
            'target_seconds': 60,
            'started_at_ms': double.infinity,
          },
        ];

        for (final payload in invalidPayloads) {
          expect(
            SetTimer.tryParse(payload),
            isNull,
            reason: 'Expected null for payload: $payload',
          );
        }
      },
    );
  });

  group('ActiveWorkoutSession and CompletedSetLog integration', () {
    test(
      'session preserves setTimer via copyWith, clearSetTimer, and JSON',
      () {
        final timer = SetTimer(
          itemId: 'item_cardio_1',
          setIndex: 1,
          targetSeconds: 900,
          elapsedMs: 12345,
          startedAtMs: 1700000010000,
        );

        final emptySession = _buildSession();
        expect(emptySession.setTimer, isNull);
        expect(emptySession.toJson().containsKey('set_timer'), isFalse);

        final withTimer = emptySession.copyWith(
          setTimer: timer,
          updatedAtMs: 1700000020000,
        );
        expect(withTimer.setTimer, timer);
        expect(withTimer.copyWith(currentExerciseIndex: 0).setTimer, timer);

        final jsonMap =
            jsonDecode(jsonEncode(withTimer.toJson())) as Map<String, dynamic>;
        expect(jsonMap['set_timer'], timer.toJson());
        final restored = ActiveWorkoutSession.fromJson(jsonMap);
        expect(restored.setTimer, timer);

        final cleared = withTimer.copyWith(
          clearSetTimer: true,
          updatedAtMs: 1700000030000,
        );
        expect(cleared.setTimer, isNull);
        expect(cleared.toJson().containsKey('set_timer'), isFalse);
      },
    );

    test('corrupted set_timer does not prevent restoring legacy session', () {
      final baseJson = _buildSession().toJson();
      expect(baseJson.containsKey('set_timer'), isFalse);

      // Legacy session without set_timer restores cleanly.
      final legacyRestored = ActiveWorkoutSession.fromJson(baseJson);
      expect(legacyRestored.sessionId, 'session_1');
      expect(legacyRestored.setTimer, isNull);

      // Corrupted set_timer values degrade gracefully to null.
      for (final badTimer in <Object?>[
        'corrupted',
        42,
        <dynamic>[1, 2],
        {'item_id': '', 'set_index': -1, 'target_seconds': 999999},
      ]) {
        final corruptedJson = {...baseJson, 'set_timer': badTimer};
        final restored = ActiveWorkoutSession.fromJson(corruptedJson);
        expect(restored.sessionId, 'session_1');
        expect(restored.plan.id, 'plan_cardio_1');
        expect(restored.setTimer, isNull);
      }
    });

    test(
      'CompletedSetLog writes duration_seconds only when present and keeps reps',
      () {
        const strengthLog = CompletedSetLog(
          exerciseSlug: 'leg_press',
          exerciseName: '腿举',
          setIndex: 1,
          loadKg: 60,
          reps: 12,
          completedAtMs: 1700000050000,
          effort: SetEffort.good,
        );
        final strengthJson = strengthLog.toJson();
        expect(strengthJson.containsKey('duration_seconds'), isFalse);
        expect(strengthJson['reps'], 12);

        final restoredStrength = CompletedSetLog.fromJson(strengthJson);
        expect(restoredStrength.durationSeconds, isNull);
        expect(restoredStrength.reps, 12);
        expect(restoredStrength.loadKg, 60);

        const cardioLog = CompletedSetLog(
          exerciseSlug: 'incline_treadmill_walk',
          exerciseName: '跑步机快走',
          setIndex: 1,
          loadKg: 0,
          reps: 15,
          durationSeconds: 905,
          completedAtMs: 1700000955000,
        );
        final cardioJson = cardioLog.toJson();
        expect(cardioJson['duration_seconds'], 905);
        expect(cardioJson['reps'], 15);

        final restoredCardio = CompletedSetLog.fromJson(cardioJson);
        expect(restoredCardio.durationSeconds, 905);
        expect(restoredCardio.reps, 15);

        // Non-positive or malformed duration_seconds is omitted / ignored safely.
        const zeroDurationLog = CompletedSetLog(
          exerciseSlug: 'incline_treadmill_walk',
          exerciseName: '跑步机快走',
          setIndex: 1,
          loadKg: 0,
          reps: 15,
          durationSeconds: 0,
          completedAtMs: 1700000955000,
        );
        expect(
          zeroDurationLog.toJson().containsKey('duration_seconds'),
          isFalse,
        );

        for (final badDuration in <Object?>[
          0,
          -10,
          '900',
          12.5,
          double.nan,
          {},
        ]) {
          final parsed = CompletedSetLog.fromJson({
            ...cardioJson,
            'duration_seconds': badDuration,
          });
          expect(parsed.durationSeconds, isNull);
          expect(parsed.reps, 15);
        }
      },
    );

    test('WorkoutRecord preserves durationSeconds inside setLogs', () {
      final record = WorkoutRecord(
        id: 'rec_1',
        completedAt: DateTime.fromMillisecondsSinceEpoch(1700001000000),
        durationSeconds: 920,
        completedSets: 1,
        completedSetsByExercise: const {'incline_treadmill_walk': 1},
        cardioMinutes: 15,
        setLogs: const [
          CompletedSetLog(
            exerciseSlug: 'incline_treadmill_walk',
            exerciseName: '跑步机快走',
            setIndex: 1,
            loadKg: 0,
            reps: 15,
            durationSeconds: 900,
            completedAtMs: 1700000990000,
          ),
        ],
      );

      final decoded = WorkoutRecord.fromJson(
        jsonDecode(jsonEncode(record.toJson())) as Map<String, dynamic>,
      );
      expect(decoded.setLogs.single.durationSeconds, 900);
      expect(decoded.setLogs.single.reps, 15);
    });
  });
}
