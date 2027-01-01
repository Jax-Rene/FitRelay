import 'package:flutter/material.dart';

/// Draws one frame of a bundled contact sheet. All frames share one decoded
/// image, even during a drag when Kimo is visible in two places.
class AtlasTile extends StatelessWidget {
  const AtlasTile({
    super.key,
    required this.asset,
    required this.columns,
    required this.rows,
    required this.index,
    this.inset = 0,
  }) : assert(index >= 0 && index < columns * rows);

  final String asset;
  final int columns;
  final int rows;
  final int index;
  final double inset;

  @override
  Widget build(BuildContext context) {
    const unit = 100.0;
    final width = columns * unit;
    final height = rows * unit;
    final size = unit - inset * 2;
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox.square(
          dimension: size,
          child: Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              Positioned(
                left: -(index % columns) * unit - inset,
                top: -(index ~/ columns) * unit - inset,
                width: width,
                height: height,
                child: Image.asset(
                  asset,
                  excludeFromSemantics: true,
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.medium,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
