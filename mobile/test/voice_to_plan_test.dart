import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/voice_input_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/voice_hold_button.dart';

class _Mic implements VoiceInputService {
  final chunks = StreamController<VoiceAudioChunk>.broadcast();
  String wav = 'UklGRg==';
  bool stopped = false;
  bool canceled = false;
  @override
  Stream<VoiceAudioChunk> get audioStream => chunks.stream;
  @override
  Future<void> startRecording() async {
    await startGate?.future;
  }

  Completer<void>? startGate;
  @override
  Future<void> cancelRecording() async {
    canceled = true;
  }

  @override
  Future<RecordedAudio> stopRecording() async {
    stopped = true;
    return RecordedAudio(audioBase64: wav, mimeType: 'audio/wav');
  }
}

class _NoLive extends ApiClient {
  _NoLive(FitRelayStore store, http.Client client)
    : super(baseUrl: 'https://voice-plans.test', store: store, client: client);
  @override
  Future<String> authToken() async =>
      throw const SocketException('No streaming');
}

class _Socket extends Stream<dynamic> implements WebSocket {
  final stream = StreamController<dynamic>();
  final sent = <String>[];
  bool completed = true;
  @override
  int get readyState => WebSocket.open;
  void emit(String type, [String? text]) =>
      stream.add(jsonEncode({'type': type, 'text': text}));
  @override
  void add(dynamic data) {
    final event = jsonDecode(data as String);
    if (event['type'] == 'audio') sent.add(event['data'] as String);
    if (event['type'] == 'end') emit(completed ? 'done' : 'error');
  }

  @override
  Future<void> close([int? code, String? reason]) => stream.close();
  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => stream.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

http.Response _reply(Object body, [int code = 200]) => http.Response(
  jsonEncode(body),
  code,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
  });
  const voiceKey = ValueKey('home_voice_orb');
  const text = '今天只有三十分钟，想练背，不要安排有氧';
  const auth = {
    'installation_id': 'test-id',
    'access_token': 'voice-testing-token-1234567890',
  };
  for (final online in [true, false]) {
    testWidgets(
      'one release makes one plan request and keeps voice constraints (AI available: $online)',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(412, 915);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetPhysicalSize);
        final mic = _Mic();
        addTearDown(mic.chunks.close);
        final store = FitRelayStore();
        final waiting = Completer<http.Response>();
        final requests = <Map<String, dynamic>>[];
        int transcriptions = 0;
        final api = _NoLive(
          store,
          MockClient((req) async {
            switch (req.url.path) {
              case '/v1/installations':
                return _reply(auth, 201);
              case '/v1/coach/transcribe':
                transcriptions++;
                expect(
                  jsonDecode(utf8.decode(req.bodyBytes))['audio_base64'],
                  'UklGRg==',
                );
                return _reply({'transcript': text});
              case '/v1/coach/plans':
                requests.add(
                  jsonDecode(utf8.decode(req.bodyBytes))['checkin']
                      as Map<String, dynamic>,
                );
                return waiting.future;
              default:
                return _reply({}, 503);
            }
          }),
        );
        await api.loginWithApiKey('TEST');
        await t.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: HomeScreen(
              apiClient: api,
              store: store,
              autoCheckUpdate: false,
              voiceInputService: mic,
            ),
          ),
        );
        await t.pumpAndSettle();
        final button = find.byKey(voiceKey);
        final finger = await t.startGesture(t.getCenter(button));
        await t.pump(const Duration(milliseconds: 350));
        await t.pump();
        expect(find.textContaining('松手生成计划'), findsWidgets);
        await finger.up();
        await t.pump();
        await t.pump(const Duration(milliseconds: 480));
        expect(mic.stopped, isTrue);
        expect(mic.canceled, isFalse);
        expect(transcriptions, 1);
        expect(requests, hasLength(1));
        final one = requests.single;
        expect(one['raw_text'], text);
        expect(one['available_minutes'], 30);
        expect(one['wanted_focus'], ['back']);
        expect(one['avoided_focus'], contains('cardio'));
        expect(find.byKey(const ValueKey('plan_request_text')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('home_apply_adjustment')),
          findsNothing,
        );
        waiting.complete(
          !online
              ? _reply({}, 503)
              : _reply({
                  'result_type': 'workout_plan',
                  'request_id': 'req_1',
                  'source': 'ai',
                  'plan': {
                    'plan_id': 'cloud_voice',
                    'title': '背部强化',
                    'goal_summary': '专注背部',
                    'estimated_minutes': 30,
                    'coach_message': '练背，不安排有氧。',
                    'exercises': [
                      {
                        'exercise_slug': 'lat_pulldown',
                        'sets': 3,
                        'reps_min': 10,
                        'reps_max': 12,
                        'rest_seconds': 90,
                        'cue': '动作平稳',
                      },
                    ],
                  },
                }),
        );
        await t.pumpAndSettle();
        final plan = t.widget<PlanScreen>(find.byType(PlanScreen)).plan;
        expect(plan.sessionAvoidedFocus, contains('cardio'));
        if (online) {
          expect(plan.source, 'ai');
          expect(plan.title, '背部强化');
          expect(find.textContaining('AI 规划'), findsOneWidget);
        } else {
          expect(plan.source, 'local_fallback');
          expect(plan.title, '背部专项');
          expect(plan.exercises.length, greaterThan(1));
          expect(plan.exercises.map((e) => e.primaryMuscle).toSet(), {'背部'});
          expect(plan.estimatedMinutes, lessThanOrEqualTo(30));
          expect(find.textContaining('本地规则'), findsWidgets);
          expect(find.textContaining('AI 规划'), findsNothing);
        }
        expect((await store.loadTodayCachedPlan())?.id, plan.id);
        expect((await store.loadLastIntent())?.rawText, text);
        expect(requests, hasLength(1));
      },
    );
  }
  testWidgets(
    'interrupting a hold cancels it even if pointer-up arrives later',
    (t) async {
      final mic = _Mic();
      addTearDown(mic.chunks.close);
      final api = _NoLive(
        FitRelayStore(),
        MockClient((_) async => fail('interrupted audio submitted')),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HoldToTalkVoiceButton(
              apiClient: api,
              voiceService: mic,
              onTranscript: (_) => fail('interrupted hold must not submit'),
              child: const SizedBox.square(dimension: 70, child: Text('录音')),
            ),
          ),
        ),
      );
      final hold = await t.startGesture(t.getCenter(find.text('录音')));
      await t.pump(const Duration(milliseconds: 350));
      await t.pump();
      expect(mic.canceled, isFalse);
      expect(find.textContaining('松手完成输入'), findsWidgets);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      await hold.up();
      await t.pumpAndSettle();
      expect(mic.canceled, isTrue);
      expect(mic.stopped, isFalse);
      expect(find.textContaining('松手完成输入'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'closing the page during a permission prompt cancels the recorder after startup',
    (t) async {
      final gate = Completer<void>();
      final mic = _Mic()..startGate = gate;
      addTearDown(mic.chunks.close);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: HoldToTalkVoiceButton(
                apiClient: ApiClient(baseUrl: 'https://voice-plans.test'),
                voiceService: mic,
                onTranscript: (_) => fail('disposed hold must never submit'),
                child: const SizedBox(height: 60, width: 70, child: Text('录音')),
              ),
            ),
          ),
        ),
      );
      final gesture = await t.startGesture(t.getCenter(find.text('录音')));
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpWidget(const SizedBox.shrink());
      gate.complete();
      await t.pumpAndSettle();
      await gesture.up();
      expect(mic.canceled, isTrue);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('releasing before the system permission resolves never submits', (
    t,
  ) async {
    final gate = Completer<void>();
    final mic = _Mic()..startGate = gate;
    addTearDown(mic.chunks.close);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: HoldToTalkVoiceButton(
              apiClient: ApiClient(baseUrl: 'https://voice-plans.test'),
              voiceService: mic,
              onTranscript: (_) => fail('permission request must never submit'),
              child: const SizedBox(height: 60, width: 70, child: Text('录音')),
            ),
          ),
        ),
      ),
    );
    final gesture = await t.startGesture(t.getCenter(find.text('录音')));
    await t.pump(const Duration(milliseconds: 350));
    await gesture.up();
    await t.pump();
    expect(mic.canceled, isTrue);
    expect(find.textContaining('麦克风还未就绪'), findsOneWidget);
    gate.complete();
    await t.pumpAndSettle();
    expect(mic.stopped, isFalse);
    expect(t.takeException(), isNull);
  });

  for (final result in ['complete', 'tail', 'gap', 'interim', 'error']) {
    testWidgets(
      'hold recognizer buffers audio and checks complete transcripts ($result)',
      (t) async {
        final socket = _Socket();
        const header = [
          82,
          73,
          70,
          70,
          40,
          0,
          0,
          0,
          87,
          65,
          86,
          69,
          102,
          109,
          116,
          32,
          16,
          0,
          0,
          0,
          1,
          0,
          1,
          0,
          128,
          62,
          0,
          0,
          0,
          125,
          0,
          0,
          2,
          0,
          16,
          0,
          100,
          97,
          116,
          97,
        ];
        final mic = _Mic()
          ..wav = base64Encode([...header, 4, 0, 0, 0, 0, 0, 1, 0]);
        addTearDown(mic.chunks.close);
        final transcripts = <String>[];
        int uploads = 0;
        final api = ApiClient(
          baseUrl: 'https://voice-plans.test',
          client: MockClient((req) async {
            if (req.url.path == '/v1/installations') return _reply(auth, 201);
            if (req.url.path == '/v1/coach/transcribe') {
              uploads++;
              return _reply({'transcript': text});
            }
            return _reply({}, 503);
          }),
        );
        await api.loginWithApiKey('TEST');
        await t.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: Scaffold(
              body: Center(
                child: HoldToTalkVoiceButton(
                  apiClient: api,
                  voiceService: mic,
                  onTranscript: transcripts.add,
                  webSocketConnector: (_, _) async => socket,
                  child: const SizedBox(
                    width: 70,
                    height: 70,
                    child: Text('按住录音'),
                  ),
                ),
              ),
            ),
          ),
        );
        final hold = await t.startGesture(t.getCenter(find.text('按住录音')));
        await t.pump(const Duration(milliseconds: 350));
        mic.chunks.add(
          VoiceAudioChunk(
            level: .5,
            pcmBase64: result == 'gap' ? 'AgA=' : 'AAA=',
          ),
        );
        await t.pump();
        socket.emit('ready');
        await t.pump();
        if (result != 'tail') {
          mic.chunks.add(const VoiceAudioChunk(level: .5, pcmBase64: 'AQA='));
        }
        socket.emit('final', '今天只有三十分钟，');
        socket.emit('final', '今天只有三十分钟，想练背，');
        if (result == 'interim') {
          socket.emit('interim', '不要安排');
        } else if (result == 'error') {
          socket.completed = false;
        } else {
          socket.emit('final', '不要安排有氧');
        }
        await t.pump();
        expect(socket.sent, [
          if (result == 'gap') 'AgA=' else 'AAA=',
          if (result != 'tail') 'AQA=',
        ]);
        await hold.up();
        await t.pumpAndSettle();
        if (result == 'tail') expect(socket.sent, ['AAA=', 'AQA=']);
        expect(uploads, result == 'complete' || result == 'tail' ? 0 : 1);
        expect(transcripts, [text]);
      },
    );
  }
}
