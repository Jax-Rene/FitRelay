import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// Visual motion phase for voice input animations.
enum VoiceWaveMode {
  /// Mic initializing / connecting: calm low-amplitude warm-up ripple.
  connecting,

  /// Active recording: continuous flowing wave reacting smoothly to speech.
  listening,

  /// Finalizing / transcribing: steady synchronized rhythmic processing wave.
  processing,
}

/// Multi-layered continuous flowing sine-wave visualizer (`〰️`) driven at
/// display refresh rate via a [Ticker] without triggering widget rebuilds.
class VoiceWaveView extends StatefulWidget {
  const VoiceWaveView({
    super.key,
    required this.mode,
    required this.primaryColor,
    required this.secondaryColor,
    required this.baselineColor,
    this.levelListenable,
    this.level = 0.0,
    this.height = 48.0,
    this.isDark = false,
  });

  final VoiceWaveMode mode;
  final Color primaryColor;
  final Color secondaryColor;
  final Color baselineColor;

  /// Optional high-frequency normalized mic amplitude (`0.0..1.0`) source.
  final ValueListenable<double>? levelListenable;

  /// Fallback static amplitude (`0.0..1.0`) when [levelListenable] is omitted.
  final double level;

  final double height;
  final bool isDark;

  @override
  State<VoiceWaveView> createState() => _VoiceWaveViewState();
}

class _VoiceWaveViewState extends State<VoiceWaveView>
    with SingleTickerProviderStateMixin {
  final _WaveEngine _engine = _WaveEngine();
  Ticker? _ticker;
  Duration? _lastTick;
  bool _reduceMotion = false;

  @override
  void initState() {
    super.initState();
    _engine.mode = widget.mode;
    _attachLevelListener(widget.levelListenable);
    _engine.ingestLevel(_currentRawLevel());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.disableAnimationsOf(context);
    _reduceMotion = reduce;
    if (reduce) {
      _stopTicker();
      _engine.snapForReducedMotion(_currentRawLevel());
    } else {
      _startTicker();
    }
  }

  @override
  void didUpdateWidget(covariant VoiceWaveView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.levelListenable != widget.levelListenable) {
      oldWidget.levelListenable?.removeListener(_onLevelChanged);
      _attachLevelListener(widget.levelListenable);
    }
    _engine.mode = widget.mode;
    _engine.ingestLevel(_currentRawLevel());
    if (_reduceMotion) {
      _engine.snapForReducedMotion(_currentRawLevel());
    }
  }

  void _attachLevelListener(ValueListenable<double>? listenable) {
    listenable?.addListener(_onLevelChanged);
  }

  double _currentRawLevel() {
    final value = widget.levelListenable?.value ?? widget.level;
    return value.clamp(0.0, 1.0);
  }

  void _onLevelChanged() {
    final raw = _currentRawLevel();
    _engine.ingestLevel(raw);
    if (_reduceMotion) {
      _engine.snapForReducedMotion(raw);
    }
  }

  void _startTicker() {
    _ticker ??= createTicker(_onTick);
    if (!_ticker!.isActive) {
      _lastTick = null;
      _ticker!.start();
    }
  }

  void _stopTicker() {
    _ticker?.stop();
    _lastTick = null;
  }

  void _onTick(Duration elapsed) {
    final previous = _lastTick;
    _lastTick = elapsed;
    final dt = previous == null
        ? 1 / 60
        : ((elapsed - previous).inMicroseconds / 1000000.0).clamp(0.001, 0.05);
    _engine.step(dt);
  }

  @override
  void dispose() {
    widget.levelListenable?.removeListener(_onLevelChanged);
    _ticker?.dispose();
    _engine.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        height: widget.height,
        width: double.infinity,
        child: CustomPaint(
          painter: _VoiceWavePainter(
            engine: _engine,
            primaryColor: widget.primaryColor,
            secondaryColor: widget.secondaryColor,
            baselineColor: widget.baselineColor,
            isDark: widget.isDark,
          ),
        ),
      ),
    );
  }
}

/// Frame-stepped oscillator and asymmetric attack/release envelope state.
class _WaveEngine extends ChangeNotifier {
  VoiceWaveMode mode = VoiceWaveMode.connecting;

  double phase = 0.85;
  double elapsedSeconds = 0.0;
  double smoothedAmplitude = 0.22;
  double harmonicEnergy = 0.0;

  double _latestInputLevel = 0.0;
  double _sinceInputSeconds = 0.0;

  void ingestLevel(double rawLevel) {
    final clamped = rawLevel.clamp(0.0, 1.0);
    if (clamped > _latestInputLevel || _sinceInputSeconds > 0.08) {
      _latestInputLevel = clamped;
    }
    _sinceInputSeconds = 0.0;
  }

  void snapForReducedMotion(double rawLevel) {
    final boosted = rawLevel <= 0
        ? 0.0
        : math.pow(rawLevel.clamp(0.0, 1.0), 0.72).toDouble();
    phase = 0.85;
    smoothedAmplitude = switch (mode) {
      VoiceWaveMode.connecting => 0.24,
      VoiceWaveMode.listening => (0.34 + boosted * 0.56).clamp(0.34, 0.92),
      VoiceWaveMode.processing => 0.30,
    };
    harmonicEnergy = mode == VoiceWaveMode.listening ? boosted * 0.5 : 0.0;
    notifyListeners();
  }

  void step(double dt) {
    elapsedSeconds += dt;
    _sinceInputSeconds += dt;

    // Gracefully decay stale mic input if no fresh audio chunk arrived recently.
    if (_sinceInputSeconds > 0.14) {
      _latestInputLevel *= math.exp(-6.5 * dt);
      if (_latestInputLevel < 0.005) {
        _latestInputLevel = 0.0;
      }
    }

    final double targetAmplitude;
    final double targetHarmonic;
    final double phaseVelocity;

    switch (mode) {
      case VoiceWaveMode.connecting:
        targetAmplitude = 0.19 + 0.05 * math.sin(elapsedSeconds * 2.4);
        targetHarmonic = 0.08;
        phaseVelocity = 2.8;
      case VoiceWaveMode.listening:
        // Continuous organic breathing floor so the wave is always visibly alive.
        final idleBreath =
            0.24 +
            0.06 * math.sin(elapsedSeconds * 2.2) +
            0.03 * math.sin(elapsedSeconds * 3.7 + 1.1);
        final perceptualVoice = _latestInputLevel <= 0.0
            ? 0.0
            : math.pow(_latestInputLevel, 0.72).toDouble();
        targetAmplitude = (idleBreath + perceptualVoice * 0.74).clamp(
          0.22,
          0.98,
        );
        targetHarmonic = perceptualVoice;
        phaseVelocity = 3.4 + smoothedAmplitude * 4.2;
      case VoiceWaveMode.processing:
        // Calm, symmetrical traveling cadence while finalizing transcription.
        targetAmplitude = 0.30 + 0.05 * math.sin(elapsedSeconds * 3.1);
        targetHarmonic = 0.0;
        phaseVelocity = 4.8;
    }

    // Asymmetric attack/release: snappy response on speech onset, fluid decay.
    final ampRate = targetAmplitude > smoothedAmplitude ? 14.0 : 4.4;
    final ampAlpha = 1.0 - math.exp(-ampRate * dt);
    smoothedAmplitude += (targetAmplitude - smoothedAmplitude) * ampAlpha;

    final harmonicRate = targetHarmonic > harmonicEnergy ? 11.0 : 3.8;
    final harmonicAlpha = 1.0 - math.exp(-harmonicRate * dt);
    harmonicEnergy += (targetHarmonic - harmonicEnergy) * harmonicAlpha;

    phase += phaseVelocity * dt;
    if (phase > math.pi * 200) {
      phase -= math.pi * 200;
    }

    notifyListeners();
  }
}

class _VoiceWavePainter extends CustomPainter {
  _VoiceWavePainter({
    required this.engine,
    required this.primaryColor,
    required this.secondaryColor,
    required this.baselineColor,
    required this.isDark,
  }) : super(repaint: engine);

  final _WaveEngine engine;
  final Color primaryColor;
  final Color secondaryColor;
  final Color baselineColor;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 1 || size.height <= 1) return;

    final midY = size.height * 0.5;
    final maxDisplacement = (size.height * 0.44).clamp(4.0, 26.0);
    final amp = engine.smoothedAmplitude.clamp(0.12, 1.0);
    final harmonic = engine.harmonicEnergy.clamp(0.0, 1.0);
    final phase = engine.phase;
    final warmTint = Color.lerp(primaryColor, secondaryColor, 0.34)!;

    // 1. Subtle horizon hairline fading cleanly at both edges.
    final baselinePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..shader = LinearGradient(
        colors: [
          baselineColor.withValues(alpha: 0.0),
          baselineColor.withValues(alpha: isDark ? 0.55 : 0.75),
          baselineColor.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.5, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawLine(Offset(0, midY), Offset(size.width, midY), baselinePaint);

    // 2. Soft luminous ribbon fill between primary wave and its gentle reflection.
    _drawRibbonFill(
      canvas,
      size,
      midY: midY,
      maxDisplacement: maxDisplacement * amp,
      phase: phase,
      harmonic: harmonic,
      tint: primaryColor,
    );

    // 3. Ambient rear ribbon (drifting warm undertone).
    _drawStrand(
      canvas,
      size,
      midY: midY,
      amplitude: maxDisplacement * amp * 0.56,
      cycles: 1.75,
      phase: phase * 0.74 + 2.1,
      harmonicCycles: 3.1,
      harmonicPhase: -phase * 0.9,
      harmonicWeight: 0.16 + 0.12 * harmonic,
      strokeWidth: 1.5,
      colors: [
        secondaryColor.withValues(alpha: 0.0),
        secondaryColor.withValues(alpha: isDark ? 0.36 : 0.28),
        primaryColor.withValues(alpha: isDark ? 0.30 : 0.22),
        secondaryColor.withValues(alpha: 0.0),
      ],
    );

    // 4. Mid counter-drifting ribbon (creates rich interference motion).
    _drawStrand(
      canvas,
      size,
      midY: midY,
      amplitude: maxDisplacement * amp * 0.78,
      cycles: 2.35,
      phase: phase * 1.16 + 1.05,
      harmonicCycles: 3.8,
      harmonicPhase: phase * 0.55,
      harmonicWeight: 0.14 + 0.14 * harmonic,
      strokeWidth: 2.0,
      colors: [
        primaryColor.withValues(alpha: 0.0),
        primaryColor.withValues(alpha: isDark ? 0.54 : 0.44),
        warmTint.withValues(alpha: isDark ? 0.58 : 0.48),
        primaryColor.withValues(alpha: 0.0),
      ],
    );

    // 5. Primary crisp foreground `〰️` ribbon.
    _drawStrand(
      canvas,
      size,
      midY: midY,
      amplitude: maxDisplacement * amp,
      cycles: 2.05,
      phase: phase,
      harmonicCycles: 4.1,
      harmonicPhase: -phase * 1.32,
      harmonicWeight: 0.08 + 0.18 * harmonic,
      strokeWidth: 2.6,
      colors: [
        primaryColor.withValues(alpha: 0.0),
        primaryColor.withValues(alpha: 0.96),
        warmTint,
        primaryColor.withValues(alpha: 0.96),
        primaryColor.withValues(alpha: 0.0),
      ],
      stops: const [0.0, 0.14, 0.5, 0.86, 1.0],
    );
  }

  void _drawRibbonFill(
    Canvas canvas,
    Size size, {
    required double midY,
    required double maxDisplacement,
    required double phase,
    required double harmonic,
    required Color tint,
  }) {
    final samples = math.max(48, (size.width / 3).round());
    final fillPath = Path();

    for (var i = 0; i <= samples; i++) {
      final u = i / samples;
      final x = u * size.width;
      final y =
          midY +
          _sampleWave(
            u: u,
            amplitude: maxDisplacement,
            cycles: 2.05,
            phase: phase,
            harmonicCycles: 4.1,
            harmonicPhase: -phase * 1.32,
            harmonicWeight: 0.08 + 0.18 * harmonic,
          );
      if (i == 0) {
        fillPath.moveTo(x, y);
      } else {
        fillPath.lineTo(x, y);
      }
    }

    for (var i = samples; i >= 0; i--) {
      final u = i / samples;
      final x = u * size.width;
      final y =
          midY -
          _sampleWave(
            u: u,
            amplitude: maxDisplacement * 0.52,
            cycles: 2.05,
            phase: phase + 0.35,
            harmonicCycles: 4.1,
            harmonicPhase: -phase * 1.32,
            harmonicWeight: 0.06 + 0.10 * harmonic,
          );
      fillPath.lineTo(x, y);
    }
    fillPath.close();

    final fillPaint = Paint()
      ..style = PaintingStyle.fill
      ..shader = LinearGradient(
        colors: [
          tint.withValues(alpha: 0.0),
          tint.withValues(alpha: isDark ? 0.16 : 0.11),
          tint.withValues(alpha: isDark ? 0.16 : 0.11),
          tint.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.22, 0.78, 1.0],
      ).createShader(Offset.zero & size);

    canvas.drawPath(fillPath, fillPaint);
  }

  void _drawStrand(
    Canvas canvas,
    Size size, {
    required double midY,
    required double amplitude,
    required double cycles,
    required double phase,
    required double harmonicCycles,
    required double harmonicPhase,
    required double harmonicWeight,
    required double strokeWidth,
    required List<Color> colors,
    List<double>? stops,
  }) {
    final samples = math.max(56, (size.width / 2.5).round());
    final path = Path();

    for (var i = 0; i <= samples; i++) {
      final u = i / samples;
      final x = u * size.width;
      final dy = _sampleWave(
        u: u,
        amplitude: amplitude,
        cycles: cycles,
        phase: phase,
        harmonicCycles: harmonicCycles,
        harmonicPhase: harmonicPhase,
        harmonicWeight: harmonicWeight,
      );
      final y = midY + dy;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true
      ..shader = LinearGradient(
        colors: colors,
        stops: stops ?? const [0.0, 0.25, 0.75, 1.0],
      ).createShader(Offset.zero & size);

    canvas.drawPath(path, paint);
  }

  double _sampleWave({
    required double u,
    required double amplitude,
    required double cycles,
    required double phase,
    required double harmonicCycles,
    required double harmonicPhase,
    required double harmonicWeight,
  }) {
    // Raised-sine bell envelope smoothly tapers both endpoints to 0 height & slope.
    final sinEnvelope = math.sin(math.pi * u);
    final envelope = sinEnvelope * sinEnvelope;
    final primary = math.sin(u * cycles * 2 * math.pi - phase);
    final secondary = math.sin(u * harmonicCycles * 2 * math.pi + harmonicPhase);
    final combined = (primary + secondary * harmonicWeight) /
        (1.0 + harmonicWeight);
    return amplitude * envelope * combined;
  }

  @override
  bool shouldRepaint(covariant _VoiceWavePainter oldDelegate) =>
      oldDelegate.engine != engine ||
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.secondaryColor != secondaryColor ||
      oldDelegate.baselineColor != baselineColor ||
      oldDelegate.isDark != isDark;
}

/// Circular microphone beacon with expanding concentric sonar ripples
/// synchronized to live voice activity.
class VoiceMicBeacon extends StatefulWidget {
  const VoiceMicBeacon({
    super.key,
    required this.mode,
    required this.color,
    this.levelListenable,
    this.size = 44.0,
  });

  final VoiceWaveMode mode;
  final Color color;
  final ValueListenable<double>? levelListenable;
  final double size;

  @override
  State<VoiceMicBeacon> createState() => _VoiceMicBeaconState();
}

class _VoiceMicBeaconState extends State<VoiceMicBeacon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _rippleController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  late Listenable _repaintListenable;

  @override
  void initState() {
    super.initState();
    _rebuildRepaintListenable();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _rippleController.stop();
      _rippleController.value = 0.35;
    } else if (!_rippleController.isAnimating) {
      _rippleController.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant VoiceMicBeacon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.levelListenable != widget.levelListenable) {
      _rebuildRepaintListenable();
    }
  }

  void _rebuildRepaintListenable() {
    _repaintListenable = widget.levelListenable == null
        ? _rippleController
        : Listenable.merge([_rippleController, widget.levelListenable!]);
  }

  @override
  void dispose() {
    _rippleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return SizedBox.square(
      dimension: widget.size + 12,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          if (widget.mode != VoiceWaveMode.processing)
            Positioned.fill(
              child: CustomPaint(
                painter: _MicRipplePainter(
                  repaint: _repaintListenable,
                  progress: () => _rippleController.value,
                  level: () => (widget.levelListenable?.value ?? 0.0).clamp(
                    0.0,
                    1.0,
                  ),
                  color: widget.color,
                  isListening: widget.mode == VoiceWaveMode.listening,
                  reduceMotion: reduceMotion,
                ),
              ),
            ),
          Container(
            width: widget.size,
            height: widget.size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.color,
            ),
            child: widget.mode == VoiceWaveMode.processing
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
        ],
      ),
    );
  }
}

class _MicRipplePainter extends CustomPainter {
  _MicRipplePainter({
    required Listenable repaint,
    required this.progress,
    required this.level,
    required this.color,
    required this.isListening,
    required this.reduceMotion,
  }) : super(repaint: repaint);

  final double Function() progress;
  final double Function() level;
  final Color color;
  final bool isListening;
  final bool reduceMotion;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseRadius = (size.shortestSide - 12) / 2;

    if (reduceMotion) {
      final paint = Paint()
        ..color = color.withValues(alpha: 0.20)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawCircle(center, baseRadius + 4.5, paint);
      return;
    }

    final t = progress();
    final voiceBoost = isListening ? level() * 3.5 : 0.0;

    // Two staggered concentric sonar rings radiating outward smoothly.
    for (var i = 0; i < 2; i++) {
      final p = (t + i * 0.5) % 1.0;
      final eased = Curves.easeOutCubic.transform(p);
      final alpha = (1.0 - eased) * (isListening ? 0.34 : 0.20);
      if (alpha <= 0.01) continue;
      final radius = baseRadius + 1.5 + eased * (7.5 + voiceBoost);
      final paint = Paint()
        ..color = color.withValues(alpha: alpha)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6 * (1.0 - eased * 0.45);
      canvas.drawCircle(center, radius, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _MicRipplePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.isListening != isListening ||
      oldDelegate.reduceMotion != reduceMotion;
}

/// Crisp breathing status dot for active recording badges.
class LivePulseDot extends StatefulWidget {
  const LivePulseDot({
    super.key,
    required this.color,
    this.active = true,
    this.size = 7.0,
  });

  final Color color;
  final bool active;
  final double size;

  @override
  State<LivePulseDot> createState() => _LivePulseDotState();
}

class _LivePulseDotState extends State<LivePulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant LivePulseDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (!widget.active || reduce) {
      _controller.stop();
      _controller.value = 0.0;
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = widget.active ? _controller.value : 0.0;
        return SizedBox.square(
          dimension: widget.size + 4,
          child: Center(
            child: Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                color: widget.color,
                shape: BoxShape.circle,
                boxShadow: widget.active
                    ? [
                        BoxShadow(
                          color: widget.color.withValues(
                            alpha: 0.25 + 0.35 * t,
                          ),
                          blurRadius: 3 + 4 * t,
                          spreadRadius: 0.5 + 1.5 * t,
                        ),
                      ]
                    : null,
              ),
            ),
          ),
        );
      },
    );
  }
}
