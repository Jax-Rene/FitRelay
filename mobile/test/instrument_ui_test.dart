import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/history/history_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/voice_input_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/instrument_widgets.dart';
import 'package:suilian_ai/widgets/voice_hold_button.dart';

class _MockVoiceService implements VoiceInputService {
  final _ctrl = StreamController<VoiceAudioChunk>.broadcast();
  bool started = false;
  bool cancelled = false;
  bool stopped = false;

  @override
  Stream<VoiceAudioChunk> get audioStream => _ctrl.stream;

  @override
  Future<void> startRecording() async {
    started = true;
    _ctrl.add(const VoiceAudioChunk(level: 0.65, pcmBase64: ''));
  }

  @override
  Future<RecordedAudio> stopRecording() async {
    stopped = true;
    return const RecordedAudio(audioBase64: 'ZmFrZQ==', mimeType: 'audio/wav');
  }

  @override
  Future<void> cancelRecording() async {
    cancelled = true;
  }

  void dispose() => _ctrl.close();
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ExerciseVisualMode.darkMode.value = true;
  });

  testWidgets(
    'Rest countdown exposes a single changing time and honors reduced motion',
    (tester) async {
      for (final reduced in [false, true]) {
        Widget clock(String time, bool isFinal) => MaterialApp(
          theme: AppTheme.dark,
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: Scaffold(
              body: Center(child: RestCountdownText(time, isFinal: isFinal)),
            ),
          ),
        );
        await tester.pumpWidget(clock('1:30', false));
        expect(find.bySemanticsLabel('1:30'), findsOneWidget);
        await tester.pumpWidget(clock('0:03', true));
        expect(find.bySemanticsLabel('0:03'), findsOneWidget);
        expect(find.text('1:30'), findsNothing);
        final time = tester.widget<Text>(find.text('0:03'));
        expect(time.style!.fontFeatures, AppTextStyles.tabular);
        expect(time.style!.fontSize, greaterThan(44));
        final transform = find.descendant(
          of: find.byType(RestCountdownText),
          matching: find.byType(Transform),
        );
        double scale() =>
            tester.widget<Transform>(transform).transform.entry(0, 0);
        expect(scale(), reduced ? 1 : greaterThan(1));
        await tester.pumpAndSettle();
        expect(scale(), 1);
      }
    },
  );

  testWidgets('InstrumentRotaryDial emits detent step deltas on circular drag', (
    tester,
  ) async {
    final deltas = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: Center(
            child: InstrumentRotaryDial(
              size: 160,
              stepLabel: '2.5',
              onStepDelta: deltas.add,
            ),
          ),
        ),
      ),
    );

    final center = tester.getCenter(find.byType(InstrumentRotaryDial));
    // Drag clockwise around the top-right arc (~90 degrees) -> multiple +1 detents.
    final gesture = await tester.startGesture(center + const Offset(0, -60));
    await gesture.moveTo(center + const Offset(42, -42));
    await gesture.moveTo(center + const Offset(60, 0));
    await gesture.up();
    await tester.pump();

    expect(deltas, isNotEmpty);
    expect(deltas.every((d) => d == 1), isTrue);
  });

  testWidgets('ExerciseMediaFrame toggles between DARK and LCD modes', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: const Scaffold(
          body: SizedBox(
            width: 240,
            height: 200,
            child: ExerciseMediaFrame(
              showModeToggle: true,
              showCornerTicks: true,
              child: ColoredBox(color: Colors.white),
            ),
          ),
        ),
      ),
    );

    expect(ExerciseVisualMode.darkMode.value, isTrue);
    expect(find.text('DARK'), findsOneWidget);
    expect(find.text('LCD'), findsOneWidget);

    await tester.tap(find.text('LCD'));
    await tester.pumpAndSettle();
    expect(ExerciseVisualMode.darkMode.value, isFalse);

    await tester.tap(find.text('DARK'));
    await tester.pumpAndSettle();
    expect(ExerciseVisualMode.darkMode.value, isTrue);
  });

  testWidgets(
    'HoldToTalkVoiceButton ignores taps and cancels a held recording with an upward slide',
    (tester) async {
      final voice = _MockVoiceService();
      addTearDown(voice.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: Scaffold(
            body: Center(
              child: HoldToTalkVoiceButton(
                apiClient: ApiClient(store: FitRelayStore()),
                voiceService: voice,
                onTranscript: (_) {},
                child: const SizedBox(
                  width: 120,
                  height: 60,
                  child: Center(child: Text('按住说话')),
                ),
              ),
            ),
          ),
        ),
      );

      // A tap must not open a recorder or request microphone access.
      await tester.tap(find.text('按住说话'));
      await tester.pump();
      expect(voice.started, isFalse);
      expect(find.byType(BottomSheet), findsNothing);

      // Hold + slide up > 72dp arms cancel and calls cancelRecording on release.
      final center = tester.getCenter(find.text('按住说话'));
      final gesture = await tester.startGesture(center);
      await tester.pump(const Duration(milliseconds: 320));
      expect(voice.started, isTrue);

      await gesture.moveBy(const Offset(0, -100));
      await tester.pump();
      expect(find.textContaining('松开手指'), findsOneWidget);

      await gesture.up();
      await tester.pumpAndSettle();
      expect(voice.cancelled, isTrue);
    },
  );

  testWidgets(
    'SummaryScreen renders biometric muscle chamber for trained session',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: SummaryScreen(
            completedSets: 7,
            durationSeconds: 1800,
            completedSetsByExercise: const {
              'machine_chest_press': 4,
              'pec_deck_fly': 3,
            },
            saveRecord: false,
            store: FitRelayStore(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('summary_muscle_chamber')),
        findsOneWidget,
      );
      expect(find.textContaining('MUSCLE MAP'), findsOneWidget);
    },
  );

  testWidgets(
    'HistoryScreen replaces instruments with photo and recovery overview',
    (tester) async {
      final now = DateTime.now();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: HistoryScreen(
            store: FitRelayStore(),
            records: [
              WorkoutRecord(
                id: 'rec_1',
                completedAt: now.subtract(const Duration(days: 1)),
                durationSeconds: 2400,
                completedSets: 12,
                completedSetsByExercise: const {'machine_chest_press': 4},
                planTitle: '上肢推力',
              ),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      expect(find.text('连续训练'), findsOneWidget);
      expect(find.text('近 12 周'), findsOneWidget);
      expect(find.text('肌群恢复'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNWidgets(6));
      expect(find.byType(RestCountdownText), findsNothing);
      expect(find.byType(InstrumentModule), findsNothing);
      expect(find.byType(InstrumentLedBar), findsNothing);
    },
  );
}
