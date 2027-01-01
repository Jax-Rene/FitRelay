import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../services/api_client.dart';
import '../services/voice_input_service.dart';
import '../theme/app_theme.dart';
import 'voice_record_sheet.dart';

/// Instrument-style Hold-to-Speak + Slide-Up-to-Cancel wrapper.
///
/// - Press & hold (~150ms) starts live recording immediately and shows a
///   floating Teenage Engineering tape-reel voice deck with 18-column LED VU
///   meter, live Gemini Live streaming transcript, and progressive slide-up
///   cancel bar (`>= 72dp` arms cancel with hysteresis back at `<= 56dp`).
/// - Quick tap optionally invokes [onTapFallback] (e.g. opening the voice
///   bottom sheet so accessibility & tap-based flows continue seamlessly).
class HoldToTalkVoiceButton extends StatefulWidget {
  const HoldToTalkVoiceButton({
    super.key,
    required this.child,
    required this.apiClient,
    required this.voiceService,
    required this.onTranscript,
    this.onTapFallback,
    this.onError,
    this.prompt = '请直接说出今天的时间或状态',
    this.enabled = true,
    this.webSocketConnector,
  });

  final Widget child;
  final ApiClient apiClient;
  final VoiceInputService voiceService;
  final ValueChanged<String> onTranscript;
  final VoidCallback? onTapFallback;
  final ValueChanged<String>? onError;
  final String prompt;
  final bool enabled;
  final LiveWebSocketConnector? webSocketConnector;

  @override
  State<HoldToTalkVoiceButton> createState() => _HoldToTalkVoiceButtonState();
}

class _HoldToTalkVoiceButtonState extends State<HoldToTalkVoiceButton> {
  static const double _cancelArmDp = 72.0;
  static const double _cancelReleaseDp = 56.0;

  OverlayEntry? _overlayEntry;
  final ValueNotifier<_HoldVoiceState> _state = ValueNotifier(
    const _HoldVoiceState(),
  );
  final ValueNotifier<double> _audioLevel = ValueNotifier<double>(0.0);

  StreamSubscription<VoiceAudioChunk>? _audioSub;
  WebSocket? _liveSocket;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _elapsedTimer;
  Completer<void>? _finalDoneCompleter;
  int _sessionSeq = 0;
  bool _recordingActive = false;
  bool _holding = false;
  double _startGlobalY = 0;

  @override
  void dispose() {
    _teardownSession(cancelRecording: true);
    _removeOverlay();
    _state.dispose();
    _audioLevel.dispose();
    super.dispose();
  }

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  void _teardownSession({required bool cancelRecording}) {
    _sessionSeq++;
    _elapsedTimer?.cancel();
    _elapsedTimer = null;
    _audioSub?.cancel();
    _audioSub = null;
    _wsSub?.cancel();
    _wsSub = null;
    _audioLevel.value = 0.0;
    final socket = _liveSocket;
    _liveSocket = null;
    socket?.close();
    if (cancelRecording && _recordingActive) {
      _recordingActive = false;
      unawaited(widget.voiceService.cancelRecording());
    }
  }

  Future<void> _startHold(LongPressStartDetails details) async {
    if (!widget.enabled || _holding) return;
    _holding = true;
    _startGlobalY = details.globalPosition.dy;
    HapticFeedback.mediumImpact();

    final sessionSeq = ++_sessionSeq;
    _state.value = const _HoldVoiceState(active: true);
    _audioLevel.value = 0.0;

    _removeOverlay();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay != null) {
      _overlayEntry = OverlayEntry(
        builder: (overlayContext) => _TapeVoiceDeckOverlay(
          stateListenable: _state,
          levelListenable: _audioLevel,
          prompt: widget.prompt,
        ),
      );
      overlay.insert(_overlayEntry!);
    }

    try {
      await widget.voiceService.startRecording();
      if (!mounted || !_holding || sessionSeq != _sessionSeq) {
        await widget.voiceService.cancelRecording();
        return;
      }
      _recordingActive = true;

      _audioSub = widget.voiceService.audioStream.listen((chunk) {
        _audioLevel.value = chunk.level;
        final socket = _liveSocket;
        if (socket != null &&
            socket.readyState == WebSocket.open &&
            _state.value.liveReady &&
            chunk.pcmBase64.isNotEmpty) {
          try {
            socket.add(jsonEncode({'type': 'audio', 'data': chunk.pcmBase64}));
          } catch (_) {}
        }
      });

      unawaited(_connectLiveSocket(sessionSeq));

      _elapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || !_holding || sessionSeq != _sessionSeq) return;
        final nextSec = _state.value.elapsedSeconds + 1;
        _state.value = _state.value.copyWith(elapsedSeconds: nextSec);
        if (nextSec >= 59) {
          unawaited(_finishHold(cancel: false));
        }
      });
    } catch (error) {
      _holding = false;
      _teardownSession(cancelRecording: false);
      _removeOverlay();
      if (mounted) {
        final msg = error.toString();
        if (widget.onError != null) {
          widget.onError!(msg);
        } else {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(msg)));
        }
      }
    }
  }

  Future<void> _connectLiveSocket(int sessionSeq) async {
    try {
      final token = await widget.apiClient.authToken().timeout(
        const Duration(seconds: 5),
      );
      if (!mounted || !_holding || sessionSeq != _sessionSeq) return;
      final uri = widget.apiClient.liveTranscribeWebSocketUri();
      final headers = widget.apiClient.liveTranscribeWebSocketHeaders(token);
      final connect =
          widget.webSocketConnector ??
          (Uri target, Map<String, String> hdrs) =>
              WebSocket.connect(target.toString(), headers: hdrs);
      final socket = await connect(
        uri,
        headers,
      ).timeout(const Duration(seconds: 6));
      if (!mounted || !_holding || sessionSeq != _sessionSeq) {
        await socket.close();
        return;
      }
      _liveSocket = socket;
      _wsSub = socket.listen(
        (event) {
          if (!mounted || sessionSeq != _sessionSeq || event is! String) return;
          try {
            final msg = jsonDecode(event) as Map<String, dynamic>;
            final type = msg['type'] as String?;
            if (type == 'ready') {
              _state.value = _state.value.copyWith(liveReady: true);
            } else if (type == 'interim') {
              _state.value = _state.value.copyWith(
                interimText: (msg['text'] as String?) ?? '',
              );
            } else if (type == 'final') {
              _state.value = _state.value.copyWith(
                finalText: (msg['text'] as String?) ?? '',
                interimText: '',
              );
            } else if (type == 'done' || type == 'error') {
              if (_finalDoneCompleter != null &&
                  !_finalDoneCompleter!.isCompleted) {
                _finalDoneCompleter!.complete();
              }
            }
          } catch (_) {}
        },
        onError: (_) {
          if (_finalDoneCompleter != null &&
              !_finalDoneCompleter!.isCompleted) {
            _finalDoneCompleter!.complete();
          }
        },
        onDone: () {
          if (_finalDoneCompleter != null &&
              !_finalDoneCompleter!.isCompleted) {
            _finalDoneCompleter!.complete();
          }
        },
      );
    } catch (_) {}
  }

  void _updateHold(LongPressMoveUpdateDetails details) {
    if (!_holding) return;
    final pullUp = math.max(0.0, _startGlobalY - details.globalPosition.dy);
    final prevArmed = _state.value.cancelArmed;
    var nextArmed = prevArmed;
    if (!prevArmed && pullUp >= _cancelArmDp) {
      nextArmed = true;
      HapticFeedback.mediumImpact();
    } else if (prevArmed && pullUp <= _cancelReleaseDp) {
      nextArmed = false;
      HapticFeedback.selectionClick();
    }
    _state.value = _state.value.copyWith(
      pullUpDp: pullUp,
      cancelArmed: nextArmed,
    );
  }

  Future<void> _finishHold({required bool cancel}) async {
    if (!_holding) return;
    _holding = false;
    final armed = cancel || _state.value.cancelArmed;
    final sessionSeq = _sessionSeq;

    if (armed || !_recordingActive) {
      _teardownSession(cancelRecording: true);
      _removeOverlay();
      if (armed && mounted) {
        HapticFeedback.lightImpact();
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('已取消语音输入'),
              duration: Duration(milliseconds: 1200),
            ),
          );
      }
      return;
    }

    _elapsedTimer?.cancel();
    _audioSub?.cancel();
    _audioLevel.value = 0.0;
    _recordingActive = false;
    _state.value = _state.value.copyWith(finishing: true);

    try {
      final audio = await widget.voiceService.stopRecording();
      final socket = _liveSocket;
      if (socket != null &&
          socket.readyState == WebSocket.open &&
          _state.value.liveReady) {
        _finalDoneCompleter = Completer<void>();
        try {
          socket.add(jsonEncode({'type': 'end'}));
          await _finalDoneCompleter!.future.timeout(
            const Duration(milliseconds: 2600),
            onTimeout: () {},
          );
        } catch (_) {}
      }
      _wsSub?.cancel();
      _liveSocket?.close();
      _liveSocket = null;

      final liveText = _state.value.finalText.trim().isNotEmpty
          ? _state.value.finalText.trim()
          : _state.value.interimText.trim();
      final text = liveText.isNotEmpty
          ? liveText
          : (await widget.apiClient.transcribeAudio(
              audio.audioBase64,
              mimeType: audio.mimeType,
            )).trim();

      _removeOverlay();
      if (mounted && sessionSeq == _sessionSeq && text.isNotEmpty) {
        widget.onTranscript(text);
      }
    } catch (error) {
      _removeOverlay();
      if (mounted && sessionSeq == _sessionSeq) {
        final msg = error.toString();
        if (widget.onError != null) {
          widget.onError!(msg);
        } else {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(msg)));
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      gestures: <Type, GestureRecognizerFactory>{
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
              () => LongPressGestureRecognizer(
                duration: const Duration(milliseconds: 160),
              ),
              (instance) {
                instance
                  ..onLongPressStart = widget.enabled ? _startHold : null
                  ..onLongPressMoveUpdate = widget.enabled ? _updateHold : null
                  ..onLongPressEnd = widget.enabled
                      ? (_) => unawaited(_finishHold(cancel: false))
                      : null
                  ..onLongPressCancel = widget.enabled
                      ? () => unawaited(_finishHold(cancel: true))
                      : null;
              },
            ),
        TapGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
              TapGestureRecognizer.new,
              (instance) {
                instance.onTap = widget.enabled ? widget.onTapFallback : null;
              },
            ),
      },
      child: widget.child,
    );
  }
}

@immutable
class _HoldVoiceState {
  const _HoldVoiceState({
    this.active = false,
    this.finishing = false,
    this.cancelArmed = false,
    this.liveReady = false,
    this.pullUpDp = 0.0,
    this.elapsedSeconds = 0,
    this.finalText = '',
    this.interimText = '',
  });

  final bool active;
  final bool finishing;
  final bool cancelArmed;
  final bool liveReady;
  final double pullUpDp;
  final int elapsedSeconds;
  final String finalText;
  final String interimText;

  String get displayText {
    final f = finalText.trim();
    final i = interimText.trim();
    if (f.isEmpty) return i;
    if (i.isEmpty) return f;
    return '$f $i';
  }

  _HoldVoiceState copyWith({
    bool? active,
    bool? finishing,
    bool? cancelArmed,
    bool? liveReady,
    double? pullUpDp,
    int? elapsedSeconds,
    String? finalText,
    String? interimText,
  }) => _HoldVoiceState(
    active: active ?? this.active,
    finishing: finishing ?? this.finishing,
    cancelArmed: cancelArmed ?? this.cancelArmed,
    liveReady: liveReady ?? this.liveReady,
    pullUpDp: pullUpDp ?? this.pullUpDp,
    elapsedSeconds: elapsedSeconds ?? this.elapsedSeconds,
    finalText: finalText ?? this.finalText,
    interimText: interimText ?? this.interimText,
  );
}

class _TapeVoiceDeckOverlay extends StatefulWidget {
  const _TapeVoiceDeckOverlay({
    required this.stateListenable,
    required this.levelListenable,
    required this.prompt,
  });

  final ValueNotifier<_HoldVoiceState> stateListenable;
  final ValueNotifier<double> levelListenable;
  final String prompt;

  @override
  State<_TapeVoiceDeckOverlay> createState() => _TapeVoiceDeckOverlayState();
}

class _TapeVoiceDeckOverlayState extends State<_TapeVoiceDeckOverlay>
    with SingleTickerProviderStateMixin {
  Ticker? _ticker;
  Duration? _lastTick;
  double _reelAngle = 0.0;
  double _simPhase = 0.0;
  final ValueNotifier<int> _frame = ValueNotifier<int>(0);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!MediaQuery.disableAnimationsOf(context)) {
      _ticker ??= createTicker((elapsed) {
        final prev = _lastTick;
        _lastTick = elapsed;
        final dt = prev == null
            ? 1 / 60
            : ((elapsed - prev).inMicroseconds / 1000000.0).clamp(0.001, 0.05);
        final armed = widget.stateListenable.value.cancelArmed;
        final lvl = widget.levelListenable.value.clamp(0.0, 1.0);
        _reelAngle += dt * (armed ? 0.7 : 2.8 + lvl * 4.5);
        _simPhase += dt * 7.0;
        _frame.value++;
      });
      if (!_ticker!.isActive) _ticker!.start();
    }
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _frame.dispose();
    super.dispose();
  }

  String _fmt(int s) =>
      '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return IgnorePointer(
      child: Material(
        color: Colors.black.withValues(alpha: 0.62),
        child: ValueListenableBuilder<_HoldVoiceState>(
          valueListenable: widget.stateListenable,
          builder: (context, st, _) {
            final cancelFrac = (st.pullUpDp / 72.0).clamp(0.0, 1.0);
            final liftOffset = -math.min(st.pullUpDp * 0.16, 12.0);
            final statusLabel = st.finishing
                ? '● 整理文字…'
                : st.cancelArmed
                ? '■ DISCARD · 松手取消'
                : st.liveReady
                ? '● REC · LIVE'
                : '● REC';
            final statusColor = st.cancelArmed ? c.danger : c.accent;

            return Align(
              alignment: Alignment.bottomCenter,
              child: Transform.translate(
                offset: Offset(0, liftOffset),
                child: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: c.isDark ? const Color(0xFF000000) : c.panel,
                    border: Border(top: BorderSide(color: c.lineStrong)),
                  ),
                  child: SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Top cancel progress hairline
                        FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: cancelFrac,
                          child: Container(
                            height: 2.5,
                            color: st.cancelArmed ? c.danger : c.accent,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(22, 18, 22, 24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    statusLabel,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 1.0,
                                      color: statusColor,
                                    ),
                                  ),
                                  Text(
                                    _fmt(st.elapsedSeconds),
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: c.muted,
                                      fontFeatures: AppTextStyles.tabular,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 18),
                              // Dual spinning tape reels + 18-column LED VU meter
                              AnimatedBuilder(
                                animation: Listenable.merge([
                                  _frame,
                                  widget.levelListenable,
                                ]),
                                builder: (context, _) {
                                  final lvl = widget.levelListenable.value
                                      .clamp(0.0, 1.0);
                                  return Column(
                                    children: [
                                      Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          _TapeReel(angle: _reelAngle),
                                          const SizedBox(width: 36),
                                          _TapeReel(angle: _reelAngle),
                                        ],
                                      ),
                                      const SizedBox(height: 16),
                                      SizedBox(
                                        height: 46,
                                        width: 230,
                                        child: CustomPaint(
                                          painter: _LedVuPainter(
                                            level: st.cancelArmed
                                                ? 0.08
                                                : math.max(0.18, lvl),
                                            phase: _simPhase,
                                            accent: st.cancelArmed
                                                ? c.danger
                                                : c.accent,
                                            litColor: c.text,
                                            offColor: c.isDark
                                                ? const Color(0xFF1A1A1A)
                                                : c.line,
                                          ),
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                              const SizedBox(height: 16),
                              Container(
                                constraints: const BoxConstraints(minHeight: 44),
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  st.displayText.isNotEmpty
                                      ? '> ${st.displayText}'
                                      : '> ${widget.prompt}',
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    height: 1.45,
                                    fontWeight: FontWeight.w600,
                                    color: st.cancelArmed
                                        ? c.muted
                                        : st.displayText.isNotEmpty
                                        ? c.text
                                        : c.muted,
                                    decoration: st.cancelArmed
                                        ? TextDecoration.lineThrough
                                        : null,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                st.cancelArmed
                                    ? '松开手指，取消本次语音'
                                    : '↑ 上滑取消 · 松手完成输入',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.8,
                                  color: st.cancelArmed ? c.danger : c.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _TapeReel extends StatelessWidget {
  const _TapeReel({required this.angle});

  final double angle;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 68,
      child: CustomPaint(painter: _TapeReelPainter(angle: angle)),
    );
  }
}

class _TapeReelPainter extends CustomPainter {
  const _TapeReelPainter({required this.angle});

  final double angle;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.shortestSide / 2;
    canvas.drawCircle(c, r, Paint()..color = const Color(0xFF161616));
    canvas.drawCircle(
      c,
      r - 0.8,
      Paint()
        ..color = const Color(0xFF333333)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );

    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(angle);
    canvas.drawCircle(
      Offset.zero,
      r * 0.58,
      Paint()..color = const Color(0xFFD8D8D8),
    );
    final spoke = Paint()
      ..color = Colors.black
      ..strokeWidth = 4.5
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 3; i++) {
      final a = i * 2 * math.pi / 3;
      canvas.drawLine(
        Offset.zero,
        Offset(math.sin(a) * r * 0.44, -math.cos(a) * r * 0.44),
        spoke,
      );
    }
    canvas.drawCircle(Offset.zero, r * 0.14, Paint()..color = Colors.black);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TapeReelPainter old) => old.angle != angle;
}

class _LedVuPainter extends CustomPainter {
  const _LedVuPainter({
    required this.level,
    required this.phase,
    required this.accent,
    required this.litColor,
    required this.offColor,
  });

  final double level;
  final double phase;
  final Color accent;
  final Color litColor;
  final Color offColor;

  @override
  void paint(Canvas canvas, Size size) {
    const cols = 18;
    const rows = 6;
    final colStep = size.width / cols;
    final rowStep = size.height / rows;
    final radius = math.min(colStep, rowStep) * 0.32;

    for (var c = 0; c < cols; c++) {
      final wave = 0.55 + 0.45 * math.sin(phase + c * 0.78);
      final litRows = (level * wave * rows).round().clamp(0, rows);
      for (var r = 0; r < rows; r++) {
        final isLit = r < litRows;
        final color = !isLit
            ? offColor
            : r >= 4
            ? accent
            : litColor;
        final cx = c * colStep + colStep / 2;
        final cy = size.height - (r * rowStep + rowStep / 2);
        canvas.drawCircle(Offset(cx, cy), radius, Paint()..color = color);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _LedVuPainter old) =>
      old.level != level ||
      old.phase != phase ||
      old.accent != accent ||
      old.litColor != litColor;
}
