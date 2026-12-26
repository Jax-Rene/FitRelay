import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/voice_input_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/voice_record_sheet.dart';
import 'package:suilian_ai/widgets/voice_wave_view.dart';

class _FakeVoiceInputService implements VoiceInputService {
  _FakeVoiceInputService({this.startError});

  final Object? startError;

  final StreamController<VoiceAudioChunk> _controller =
      StreamController<VoiceAudioChunk>.broadcast();

  bool started = false;
  bool cancelled = false;
  bool stopped = false;

  @override
  Stream<VoiceAudioChunk> get audioStream => _controller.stream;

  void emitLevel(double level) {
    if (!_controller.isClosed) {
      _controller.add(VoiceAudioChunk(level: level, pcmBase64: ''));
    }
  }

  @override
  Future<void> startRecording() async {
    if (startError != null) {
      throw startError!;
    }
    started = true;
  }

  @override
  Future<RecordedAudio> stopRecording() async {
    stopped = true;
    return const RecordedAudio(audioBase64: 'UklGRg==', mimeType: 'audio/wav');
  }

  @override
  Future<void> cancelRecording() async {
    cancelled = true;
  }

  Future<void> close() => _controller.close();
}

ApiClient _stubApiClient({String transcript = '今天有 40 分钟，想练上肢'}) {
  final client = MockClient((request) async {
    if (request.url.path.endsWith('/v1/coach/transcribe')) {
      return http.Response(
        jsonEncode({'transcript': transcript}),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }
    return http.Response('{}', 404);
  });
  return ApiClient(
    baseUrl: 'http://127.0.0.1:1',
    client: client,
  );
}

void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'access_token': 'test-token',
      'access_token_origin': 'http://127.0.0.1:1',
    }),
  );

  testWidgets('VoiceWaveView animates smoothly across modes and voice levels', (
    tester,
  ) async {
    final level = ValueNotifier<double>(0.0);
    addTearDown(level.dispose);

    var mode = VoiceWaveMode.connecting;
    var dark = false;

    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => MaterialApp(
          theme: dark ? AppTheme.dark : AppTheme.light,
          home: Scaffold(
            body: Column(
              children: [
                VoiceMicBeacon(
                  mode: mode,
                  color: AppColors.accent,
                  levelListenable: level,
                ),
                VoiceWaveView(
                  mode: mode,
                  primaryColor: AppColors.accent,
                  secondaryColor: AppColors.amber,
                  baselineColor: AppColors.lineStrong,
                  levelListenable: level,
                  isDark: dark,
                ),
                const LivePulseDot(color: AppColors.accent),
                TextButton(
                  onPressed: () => setState(() => mode = VoiceWaveMode.listening),
                  child: const Text('listen'),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    mode = VoiceWaveMode.processing;
                    dark = true;
                  }),
                  child: const Text('process'),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    // Connecting warm-up frames
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(VoiceWaveView), findsOneWidget);
    expect(find.byIcon(Icons.mic_rounded), findsOneWidget);

    // Listening mode with rising & decaying mic amplitude
    await tester.tap(find.text('listen'));
    await tester.pump(const Duration(milliseconds: 50));
    level.value = 0.85;
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    level.value = 0.0;
    await tester.pump(const Duration(milliseconds: 220));

    // Processing mode in dark theme switches beacon to progress indicator
    await tester.tap(find.text('process'));
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('Voice animations respect disableAnimations and settle cleanly', (
    tester,
  ) async {
    final level = ValueNotifier<double>(0.45);
    addTearDown(level.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: Row(
              children: [
                VoiceMicBeacon(
                  mode: VoiceWaveMode.listening,
                  color: AppColors.accent,
                  levelListenable: level,
                ),
                Expanded(
                  child: VoiceWaveView(
                    mode: VoiceWaveMode.listening,
                    primaryColor: AppColors.accent,
                    secondaryColor: AppColors.amber,
                    baselineColor: AppColors.lineStrong,
                    levelListenable: level,
                  ),
                ),
                const LivePulseDot(color: AppColors.accent),
              ],
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();
    level.value = 0.9;
    await tester.pumpAndSettle();
    expect(find.byType(VoiceWaveView), findsOneWidget);
  });

  testWidgets('showVoiceRecordSheet streams levels and returns transcription', (
    tester,
  ) async {
    final voice = _FakeVoiceInputService();
    addTearDown(voice.close);

    String? result;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showVoiceRecordSheet(
                  context,
                  apiClient: _stubApiClient(transcript: '今天练 40 分钟上肢'),
                  voiceService: voice,
                );
              },
              child: const Text('打开语音'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开语音'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(voice.started, isTrue);
    expect(find.byKey(const Key('voice_wave_view')), findsOneWidget);
    expect(find.byKey(const Key('voice_mic_beacon')), findsOneWidget);

    voice.emitLevel(0.75);
    await tester.pump(const Duration(milliseconds: 120));
    voice.emitLevel(0.2);
    await tester.pump(const Duration(milliseconds: 120));

    await tester.tap(find.text('完成并填入'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(voice.stopped, isTrue);
    expect(result, '今天练 40 分钟上肢');

    // Flush the non-blocking live WebSocket connect timeout in fake-async.
    await tester.pump(const Duration(seconds: 7));
  });

  testWidgets('showVoiceRecordSheet hides waveform on mic error and allows retry', (
    tester,
  ) async {
    final voice = _FakeVoiceInputService(
      startError: const VoiceInputException('需要麦克风权限'),
    );
    addTearDown(voice.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showVoiceRecordSheet(
                context,
                apiClient: _stubApiClient(),
                voiceService: voice,
              ),
              child: const Text('打开语音'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开语音'));
    await tester.pumpAndSettle();

    expect(find.text('暂时无法识别'), findsOneWidget);
    expect(find.text('需要麦克风权限'), findsOneWidget);
    expect(find.byKey(const Key('voice_wave_view')), findsNothing);
    expect(find.text('重试录音'), findsOneWidget);
  });

  testWidgets(
    'showVoiceRecordSheet passes live WS Bearer token in header without query token',
    (tester) async {
      final voice = _FakeVoiceInputService();
      addTearDown(voice.close);

      Uri? capturedUri;
      Map<String, String>? capturedHeaders;
      String? result;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showVoiceRecordSheet(
                    context,
                    apiClient: _stubApiClient(transcript: '头部鉴权正常'),
                    voiceService: voice,
                    webSocketConnector: (uri, headers) async {
                      capturedUri = uri;
                      capturedHeaders = Map<String, String>.from(headers);
                      throw const SocketException('test-fallback');
                    },
                  );
                },
                child: const Text('打开语音'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开语音'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(capturedUri?.toString(), 'ws://127.0.0.1:1/v1/coach/transcribe/live');
      expect(capturedUri?.hasQuery, isFalse);
      expect(capturedUri?.queryParameters, isEmpty);
      expect(capturedHeaders?['Authorization'], 'Bearer test-token');

      await tester.tap(find.text('完成并填入'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(result, '头部鉴权正常');
    },
  );

  testWidgets(
    'showVoiceRecordSheet fails locally without network calls when signed out',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'local_session_active': false,
        'saved_api_key': 'OLD-KEY',
      });
      final voice = _FakeVoiceInputService();
      addTearDown(voice.close);

      var wsCalls = 0;
      var httpCalls = 0;
      final api = ApiClient(
        baseUrl: 'http://127.0.0.1:1',
        client: MockClient((_) async {
          httpCalls++;
          return http.Response('{}', 500);
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showVoiceRecordSheet(
                  context,
                  apiClient: api,
                  voiceService: voice,
                  webSocketConnector: (uri, headers) async {
                    wsCalls++;
                    throw const SocketException('unexpected');
                  },
                ),
                child: const Text('打开语音'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开语音'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      await tester.tap(find.text('完成并填入'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(wsCalls, 0);
      expect(httpCalls, 0);
      expect(find.text('暂时无法识别'), findsOneWidget);
      expect(find.textContaining('请先输入访问密钥登录'), findsOneWidget);
    },
  );
}
