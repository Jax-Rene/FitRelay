import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../services/api_client.dart';
import '../services/voice_input_service.dart';
import '../theme/app_theme.dart';

Future<String?> showVoiceRecordSheet(
  BuildContext context, {
  ApiClient? apiClient,
  VoiceInputService? voiceService,
  String prompt = '说说今天的时间和身体状态',
}) {
  return showModalBottomSheet<String>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    isScrollControlled: true,
    builder: (context) => _VoiceRecordSheet(
      apiClient: apiClient ?? ApiClient(),
      voiceService: voiceService ?? const MethodChannelVoiceInputService(),
      prompt: prompt,
    ),
  );
}

enum _VoicePhase { starting, recording, finishing, error }

class _VoiceRecordSheet extends StatefulWidget {
  const _VoiceRecordSheet({
    required this.apiClient,
    required this.voiceService,
    required this.prompt,
  });

  final ApiClient apiClient;
  final VoiceInputService voiceService;
  final String prompt;

  @override
  State<_VoiceRecordSheet> createState() => _VoiceRecordSheetState();
}

class _VoiceRecordSheetState extends State<_VoiceRecordSheet>
    with SingleTickerProviderStateMixin {
  static const _barCount = 28;

  late final AnimationController _pulseController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  _VoicePhase _phase = _VoicePhase.starting;
  String? _error;
  int _elapsedSeconds = 0;
  Timer? _elapsedTimer;
  Timer? _waveTimer;
  bool _recordingActive = false;

  // Real-time amplitude waveform ring buffer
  final List<double> _levels = List<double>.filled(_barCount, 0.12);
  double _latestLevel = 0.0;
  StreamSubscription<VoiceAudioChunk>? _audioSub;

  // Real-time Gemini Live WebSocket streaming state
  WebSocket? _liveSocket;
  StreamSubscription<dynamic>? _wsSub;
  bool _liveReady = false;
  bool _liveFailed = false;
  String _finalTranscript = '';
  String _interimTranscript = '';
  Completer<void>? _finalDoneCompleter;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulseController.stop();
    } else if (!_pulseController.isAnimating) {
      _pulseController.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _elapsedTimer?.cancel();
    _waveTimer?.cancel();
    _audioSub?.cancel();
    _wsSub?.cancel();
    _pulseController.dispose();
    final socket = _liveSocket;
    _liveSocket = null;
    socket?.close();
    if (_recordingActive) {
      widget.voiceService.cancelRecording();
    }
    super.dispose();
  }

  Future<void> _connectLiveSocket() async {
    try {
      final token = await widget.apiClient.authToken().timeout(
        const Duration(seconds: 5),
      );
      if (!mounted || _phase != _VoicePhase.recording) return;
      final uri = widget.apiClient.liveTranscribeWebSocketUri(token);
      final socket = await WebSocket.connect(uri.toString()).timeout(
        const Duration(seconds: 6),
      );
      if (!mounted || _phase != _VoicePhase.recording) {
        await socket.close();
        return;
      }
      _liveSocket = socket;
      _wsSub = socket.listen(
        (event) {
          if (!mounted || event is! String) return;
          try {
            final msg = jsonDecode(event) as Map<String, dynamic>;
            final type = msg['type'] as String?;
            if (type == 'ready') {
              setState(() => _liveReady = true);
            } else if (type == 'interim') {
              final text = (msg['text'] as String?) ?? '';
              setState(() => _interimTranscript = text);
            } else if (type == 'final') {
              // SMART mode returns the full cumulative transcript: replace, never append.
              final text = (msg['text'] as String?) ?? '';
              setState(() {
                _finalTranscript = text;
                _interimTranscript = '';
              });
            } else if (type == 'done') {
              if (_finalDoneCompleter != null &&
                  !_finalDoneCompleter!.isCompleted) {
                _finalDoneCompleter!.complete();
              }
            } else if (type == 'error') {
              setState(() {
                _liveReady = false;
                _liveFailed = true;
              });
              if (_finalDoneCompleter != null &&
                  !_finalDoneCompleter!.isCompleted) {
                _finalDoneCompleter!.complete();
              }
            }
          } catch (_) {}
        },
        onError: (_) {
          if (!mounted) return;
          setState(() {
            _liveReady = false;
            _liveFailed = true;
          });
          if (_finalDoneCompleter != null &&
              !_finalDoneCompleter!.isCompleted) {
            _finalDoneCompleter!.complete();
          }
        },
        onDone: () {
          if (!mounted) return;
          setState(() => _liveReady = false);
          if (_finalDoneCompleter != null &&
              !_finalDoneCompleter!.isCompleted) {
            _finalDoneCompleter!.complete();
          }
        },
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _liveReady = false;
        _liveFailed = true;
      });
    }
  }

  Future<void> _start() async {
    _audioSub?.cancel();
    _wsSub?.cancel();
    _liveSocket?.close();
    _liveSocket = null;
    _elapsedTimer?.cancel();
    _waveTimer?.cancel();

    setState(() {
      _phase = _VoicePhase.starting;
      _error = null;
      _elapsedSeconds = 0;
      _finalTranscript = '';
      _interimTranscript = '';
      _liveReady = false;
      _liveFailed = false;
      _latestLevel = 0.0;
    });

    try {
      await widget.voiceService.startRecording();
      if (!mounted) {
        await widget.voiceService.cancelRecording();
        return;
      }
      _recordingActive = true;
      setState(() => _phase = _VoicePhase.recording);

      // Subscribe to live 16kHz PCM audio chunks & amplitude levels.
      _audioSub = widget.voiceService.audioStream.listen((chunk) {
        _latestLevel = chunk.level;
        final socket = _liveSocket;
        if (socket != null &&
            socket.readyState == WebSocket.open &&
            _liveReady &&
            chunk.pcmBase64.isNotEmpty) {
          try {
            socket.add(jsonEncode({'type': 'audio', 'data': chunk.pcmBase64}));
          } catch (_) {}
        }
      });

      // Kick off live streaming WebSocket connection in parallel (non-blocking).
      unawaited(_connectLiveSocket());

      _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _elapsedSeconds++);
        if (_elapsedSeconds >= 59) {
          _finish();
        }
      });

      _waveTimer = Timer.periodic(const Duration(milliseconds: 90), (_) {
        if (!mounted || _phase != _VoicePhase.recording) return;
        final idleWave =
            0.12 +
            0.08 *
                (0.5 + 0.5 * math.sin(DateTime.now().millisecondsSinceEpoch / 240));
        final target = math.max(_latestLevel, idleWave).clamp(0.08, 1.0);
        _latestLevel *= 0.65;
        setState(() {
          _levels.removeAt(0);
          _levels.add(target);
        });
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _VoicePhase.error;
        _error = error.toString();
      });
    }
  }

  Future<void> _finish() async {
    if (_phase != _VoicePhase.recording) return;
    _elapsedTimer?.cancel();
    _waveTimer?.cancel();
    _audioSub?.cancel();
    _recordingActive = false;

    setState(() {
      _phase = _VoicePhase.finishing;
      _error = null;
    });

    try {
      final audio = await widget.voiceService.stopRecording();

      // Give the Gemini Live stream a moment to finalize trailing words.
      final socket = _liveSocket;
      if (socket != null && socket.readyState == WebSocket.open && _liveReady) {
        _finalDoneCompleter = Completer<void>();
        try {
          socket.add(jsonEncode({'type': 'end'}));
          await _finalDoneCompleter!.future.timeout(
            const Duration(milliseconds: 2800),
            onTimeout: () {},
          );
        } catch (_) {}
      }
      _wsSub?.cancel();
      _liveSocket?.close();
      _liveSocket = null;

      final liveText = _finalTranscript.trim().isNotEmpty
          ? _finalTranscript.trim()
          : _interimTranscript.trim();
      if (liveText.isNotEmpty) {
        if (!mounted) return;
        Navigator.of(context).pop(liveText);
        return;
      }

      // Seamless fallback to unary /v1/coach/transcribe (WAV) when live WS had no text.
      final text = await widget.apiClient.transcribeAudio(
        audio.audioBase64,
        mimeType: audio.mimeType,
      );
      if (!mounted) return;
      Navigator.of(context).pop(text);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _VoicePhase.error;
        _error = error.toString();
      });
    }
  }

  Future<void> _cancel() async {
    _elapsedTimer?.cancel();
    _waveTimer?.cancel();
    _audioSub?.cancel();
    _wsSub?.cancel();
    _liveSocket?.close();
    _liveSocket = null;
    if (_recordingActive) {
      _recordingActive = false;
      await widget.voiceService.cancelRecording();
    }
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  String _formatDuration(int seconds) {
    final m = (seconds ~/ 60).toString().padLeft(2, '0');
    final s = (seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final hasLiveText =
        _finalTranscript.isNotEmpty || _interimTranscript.isNotEmpty;
    final statusBadge = _phase == _VoicePhase.finishing
        ? '正在整理文字'
        : _liveReady
        ? '实时转写中 · Gemini Live'
        : _liveFailed
        ? '录音中 · 结束后转写'
        : '正在连接实时转写…';

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 8, 22, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  _phase == _VoicePhase.finishing
                      ? '正在完成识别'
                      : _phase == _VoicePhase.error
                      ? '暂时无法识别'
                      : '听你说今天的状态',
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: AppColors.text,
                    letterSpacing: -0.3,
                  ),
                ),
                const Spacer(),
                if (_phase == _VoicePhase.recording)
                  Text(
                    _formatDuration(_elapsedSeconds),
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppColors.accent,
                      fontFeatures: AppTextStyles.tabular,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _phase == _VoicePhase.error
                  ? (_error ?? '请重试或改用文字输入。')
                  : widget.prompt,
              style: TextStyle(
                color: _phase == _VoicePhase.error
                    ? AppColors.danger
                    : AppColors.muted,
                fontSize: 13,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 18),
            // Live Transcript Display Area
            Container(
              constraints: const BoxConstraints(minHeight: 84),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.panelSoft,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: _liveReady && _phase == _VoicePhase.recording
                      ? AppColors.accentBorder
                      : AppColors.line,
                ),
              ),
              child: _phase == _VoicePhase.error
                  ? const Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.mic_off_outlined,
                            size: 18,
                            color: AppColors.danger,
                          ),
                          SizedBox(width: 8),
                          Text(
                            '未保存录音文件，可直接重试',
                            style: TextStyle(
                              color: AppColors.muted,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: _liveReady
                                    ? AppColors.accent
                                    : AppColors.muted,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              statusBadge,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: _liveReady
                                    ? AppColors.accent
                                    : AppColors.muted,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (hasLiveText)
                          Text.rich(
                            TextSpan(
                              children: [
                                if (_finalTranscript.isNotEmpty)
                                  TextSpan(
                                    text: _finalTranscript,
                                    style: const TextStyle(
                                      color: AppColors.text,
                                      fontSize: 16,
                                      height: 1.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                if (_interimTranscript.isNotEmpty)
                                  TextSpan(
                                    text: _finalTranscript.isNotEmpty
                                        ? ' $_interimTranscript'
                                        : _interimTranscript,
                                    style: const TextStyle(
                                      color: AppColors.muted,
                                      fontSize: 16,
                                      height: 1.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                              ],
                            ),
                          )
                        else
                          Text(
                            _phase == _VoicePhase.starting
                                ? '正在打开麦克风…'
                                : _phase == _VoicePhase.finishing
                                ? '正在生成文字…'
                                : '例如：“今天有 40 分钟，昨天没睡好，想练上肢”',
                            style: const TextStyle(
                              color: AppColors.muted,
                              fontSize: 14,
                              height: 1.5,
                            ),
                          ),
                      ],
                    ),
            ),
            const SizedBox(height: 18),
            // Animated Pulsing Mic Halo + Live Waveform Bars
            if (_phase != _VoicePhase.error)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: AppColors.accentSoft,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  children: [
                    AnimatedBuilder(
                      animation: _pulseController,
                      builder: (context, child) {
                        final t = _pulseController.value;
                        return Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.accent,
                            boxShadow: [
                              BoxShadow(
                                color: AppColors.accent.withValues(
                                  alpha: 0.25 + 0.18 * t,
                                ),
                                blurRadius: 8 + 8 * t,
                                spreadRadius: 1 + 4 * t,
                              ),
                            ],
                          ),
                          child: child,
                        );
                      },
                      child: _phase == _VoicePhase.finishing
                          ? const Padding(
                              padding: EdgeInsets.all(12),
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.mic_rounded,
                              color: Colors.white,
                              size: 22,
                            ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: SizedBox(
                        height: 36,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            for (var i = 0; i < _levels.length; i++)
                              AnimatedContainer(
                                duration: const Duration(milliseconds: 80),
                                width: 3.2,
                                height: (6 + _levels[i] * 28).clamp(5.0, 34.0),
                                decoration: BoxDecoration(
                                  color: AppColors.accent.withValues(
                                    alpha: (0.35 + 0.65 * _levels[i]).clamp(
                                      0.35,
                                      1.0,
                                    ),
                                  ),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 18),
            if (_phase == _VoicePhase.error)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _cancel,
                      child: const Text('改用文字输入'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: _start,
                      child: const Text('重试录音'),
                    ),
                  ),
                ],
              )
            else
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _phase == _VoicePhase.finishing
                          ? null
                          : _cancel,
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      onPressed: _phase == _VoicePhase.recording
                          ? _finish
                          : null,
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.accent,
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('完成并填入'),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
