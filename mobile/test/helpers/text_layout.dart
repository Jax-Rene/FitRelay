import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void expectPhraseOnSingleLine(
  WidgetTester tester,
  Finder textFinder,
  String phrase,
) {
  final text = tester.widget<Text>(textFinder).data!;
  final start = text.indexOf(phrase);
  expect(start, greaterThanOrEqualTo(0), reason: '"$phrase" not in "$text"');
  final paragraph = tester.renderObject<RenderParagraph>(textFinder);
  expect(paragraph.didExceedMaxLines, isFalse);
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: start + phrase.length),
  );
  expect(boxes, isNotEmpty);
  final firstTop = boxes.first.top;
  for (final box in boxes) {
    expect(
      (box.top - firstTop).abs(),
      lessThan(6.0),
      reason: 'Phrase "$phrase" wrapped across lines inside "$text"',
    );
  }
}
