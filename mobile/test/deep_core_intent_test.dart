import 'package:flutter_test/flutter_test.dart';
import 'package:suilian_ai/services/checkin_parser.dart';

void main() {
  test('Pilates is a deep-core request with the existing core wire code', () {
    for (final raw in ['我想练普拉提深层肌肉', '普拉提', '今天做垫上普拉提', '普拉提不要器械', 'Pilates']) {
      final checkIn = CheckInParser.parse(raw, overrideMinutes: 25);
      expect(checkIn.wantsPilates, isTrue, reason: raw);
      expect(checkIn.wantsDeepCore, isTrue, reason: raw);
      expect(checkIn.wantedFocus, ['core']);
      expect(checkIn.toSummaryText(), '约 25 分钟 · 普拉提 · 深层核心');
      expect(checkIn.toCheckInJson(null)['wanted_focus'], ['core']);
      expect(checkIn.toCheckInJson(null)['raw_text'], raw);
    }
  });

  test('deep-core focus does not assume a request for Pilates', () {
    for (final raw in [
      '深层核心',
      '练腹横肌',
      '训练核心深层肌群',
      'deep core',
      '不做普拉提，练深层核心',
    ]) {
      final checkIn = CheckInParser.parse(raw);
      expect(checkIn.wantsPilates, isFalse, reason: raw);
      expect(checkIn.wantsDeepCore, isTrue, reason: raw);
      expect(checkIn.wantedFocus, ['core']);
      expect(checkIn.toSummaryText(), '约 60 分钟 · 深层核心');
    }
  });

  test(
    'ordinary strength and ambiguous muscle names stay on the usual path',
    () {
      for (final raw in ['核心', '练腹肌', '肩袖深层肌肉', '深层肌肉', '深层肌群', '练胸和背']) {
        final checkIn = CheckInParser.parse(raw);
        expect(checkIn.wantsDeepCore, isFalse, reason: raw);
        expect(checkIn.wantsPilates, isFalse, reason: raw);
      }
      expect(CheckInParser.parse('练腹肌').toSummaryText(), '约 60 分钟 · 核心');
    },
  );

  test('negative and historical mentions cannot redirect today’s session', () {
    for (final raw in [
      '不想练普拉提，练胸',
      '别安排普拉提深层核心，练胸',
      '普拉提今天不练，练胸',
      '不要练深层核心，练胸',
      '昨天做了普拉提，今天练胸',
      '之前练过腹横肌，今天练胸',
      '刚练完深层核心，练胸',
      '普拉提已经做过了，练胸',
      'no Pilates，练胸',
    ]) {
      final checkIn = CheckInParser.parse(raw);
      expect(checkIn.wantsDeepCore, isFalse, reason: raw);
      expect(checkIn.wantsPilates, isFalse, reason: raw);
      expect(checkIn.wantedFocus, ['chest'], reason: raw);
    }
    expect(CheckInParser.parse('昨天练了腿今天想练普拉提').wantsPilates, isTrue);
    final regular = CheckInParser.parse('不想做普拉提，今天练核心');
    expect(regular.wantsDeepCore, isFalse);
    expect(regular.wantedFocus, ['core']);
    expect(CheckInParser.parse('不要练深层核心').avoidedFocus, contains('core'));
  });

  test('duration, avoided areas, energy and risk flags remain independent', () {
    final checkIn = CheckInParser.parse('练半小时普拉提，不练腿，不做有氧，很累');
    expect(checkIn.wantsDeepCore, isTrue);
    expect(checkIn.availableMinutes, 30);
    expect(checkIn.avoidedFocus, unorderedEquals(['legs', 'cardio']));
    expect(checkIn.wantedFocus, ['core']);
    expect(checkIn.energyLevel, 2);
    final conflict = CheckInParser.parse('想练普拉提，今天不要练核心');
    expect(conflict.wantsPilates, isTrue);
    expect(conflict.wantsDeepCore, isFalse);
    expect(conflict.wantedFocus, isNot(contains('core')));
    expect(conflict.avoidedFocus, contains('core'));
    expect(CheckInParser.parse('胸痛，想做普拉提').highRiskReason, 'chest_pain');
  });
}
