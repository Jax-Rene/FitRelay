import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// A single, stationary target. A pointer that turns into a scroll or slide
/// can never arm a workout.
class StartTrainingButton extends StatefulWidget {
  const StartTrainingButton({
    super.key,
    required this.onStart,
    this.label = '开始训练',
    this.subtitle,
  });

  final VoidCallback? onStart;
  final String label;
  final String? subtitle;

  bool get enabled => onStart != null;

  @override
  State<StartTrainingButton> createState() => _StartTrainingButtonState();
}

class _StartTrainingButtonState extends State<StartTrainingButton> {
  static const _ink = Color(0xff20160f);
  static const _surface = Color(0xffff702f);
  static const _radius = BorderRadius.all(Radius.circular(18));
  Timer? _guard;
  bool _pressed = false;

  @override
  void dispose() {
    _guard?.cancel();
    super.dispose();
  }

  void _start() {
    if (!widget.enabled || _guard != null) return;
    _guard = Timer(const Duration(milliseconds: 500), () => _guard = null);
    AppHaptics.setComplete();
    widget.onStart!();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = widget.enabled;
    final reduced = MediaQuery.disableAnimationsOf(context);
    final down = enabled && _pressed;
    final ink = enabled ? _ink : c.muted;
    final subtitle = widget.subtitle?.trim();
    final hasSubtitle = subtitle != null && subtitle.isNotEmpty;
    final semanticLabel = hasSubtitle
        ? '${widget.label}，$subtitle'
        : widget.label;
    return Semantics(
      button: true,
      enabled: enabled,
      label: semanticLabel,
      excludeSemantics: true,
      onTap: enabled ? _start : null,
      child: AnimatedScale(
        duration: reduced
            ? Duration.zero
            : Duration(milliseconds: down ? 70 : 180),
        curve: Curves.easeOutCubic,
        scale: down && !reduced ? .979 : 1,
        child: Container(
          height: 56,
          width: double.infinity,
          decoration: BoxDecoration(
            borderRadius: _radius,
            color: enabled ? _surface : c.backgroundRaised,
            gradient: !enabled
                ? null
                : LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: down
                        ? const [Color(0xfff56124), Color(0xffff7634)]
                        : const [
                            Color(0xffff8b49),
                            _surface,
                            Color(0xffff6522),
                          ],
                    stops: down ? null : const [0, .43, 1],
                  ),
            boxShadow: enabled && !down
                ? [
                    const BoxShadow(
                      color: Color(0xffc64816),
                      offset: Offset(0, 1.6),
                    ),
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: c.isDark ? .23 : .09,
                      ),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Material(
            type: MaterialType.transparency,
            shape: const RoundedRectangleBorder(borderRadius: _radius),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              borderRadius: _radius,
              onHighlightChanged: (value) {
                if (mounted) setState(() => _pressed = value);
              },
              onTap: enabled ? _start : null,
              splashFactory: NoSplash.splashFactory,
              highlightColor: Colors.transparent,
              child: CustomPaint(
                painter: enabled ? const _StartSurface() : null,
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: hasSubtitle ? 20 : 36,
                      vertical: hasSubtitle ? 5 : 6,
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.play_arrow_rounded,
                            size: hasSubtitle ? 25 : 27,
                            color: ink,
                          ),
                          const SizedBox(width: 5),
                          if (hasSubtitle)
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.label,
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: .5,
                                    color: ink,
                                    height: 1.1,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  subtitle,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: ink.withValues(alpha: .78),
                                    height: 1.15,
                                  ),
                                ),
                              ],
                            )
                          else
                            Text(
                              widget.label,
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                                letterSpacing: .8,
                                color: ink,
                                height: 1.1,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Etched halftone fades out before reaching the label. The light edge and
/// darker base follow the surface in both themes.
class _StartSurface extends CustomPainter {
  const _StartSurface();
  @override
  void paint(Canvas canvas, Size size) {
    final rim = (Offset.zero & size).deflate(.75);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rim, const Radius.circular(17.25)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x90ffffff), Color(0x16ffffff), Color(0x14a93800)],
        ).createShader(rim),
    );
    final width = (size.width * .24).clamp(24.0, 102.0);
    final dot = Paint()..color = const Color(0x42a63807);
    for (var y = 4.0; y < size.height; y += 4) {
      for (var x = 4.0; x < width; x += 4) {
        final fade = (1 - (x + (size.height - y) * .38) / width).clamp(
          0.0,
          1.0,
        );
        if (fade < .12) continue;
        canvas.drawCircle(Offset(size.width - x, y), 1.35 * fade, dot);
        canvas.drawCircle(Offset(x, size.height - y), 1.35 * fade, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_StartSurface oldDelegate) => false;
}
