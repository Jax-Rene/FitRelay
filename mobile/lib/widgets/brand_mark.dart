import 'package:flutter/material.dart';

/// Use the same artwork on the launcher, account page and sign-in flow.
class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 44, this.animateEntrance = false});

  final double size;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final mark = ClipRRect(
      borderRadius: BorderRadius.circular(size * .28),
      child: Image.asset(
        'assets/branding/fitrelay.png',
        width: size,
        height: size,
        excludeFromSemantics: true,
        filterQuality: FilterQuality.high,
      ),
    );
    if (!animateEntrance || MediaQuery.disableAnimationsOf(context)) {
      return mark;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
      child: mark,
      builder: (context, progress, child) => Transform.scale(
        scale: .88 + progress * .12,
        child: Opacity(opacity: progress, child: child),
      ),
    );
  }
}
