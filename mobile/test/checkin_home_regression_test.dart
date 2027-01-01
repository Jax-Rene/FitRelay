import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:suilian_ai/widgets/voice_hold_button.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/checkin_parser.dart';
import 'package:suilian_ai/services/environment_service.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
  });

  group('CheckInParser Chinese negation, durations, and overrides', () {
    test('parses common Chinese negation prefixes without leaking focus', () {
      final s1 = CheckInParser.parse('今天不要有氧，练核心，30分钟');
      expect(s1.availableMinutes, 30);
      expect(s1.avoidedFocus, unorderedEquals(['cardio']));
      expect(s1.wantedFocus, unorderedEquals(['core']));

      final s2 = CheckInParser.parse('今天半小时，不想做有氧');
      expect(s2.availableMinutes, 30);
      expect(s2.avoidedFocus, unorderedEquals(['cardio']));
      expect(s2.wantedFocus, isNot(contains('cardio')));

      final s3 = CheckInParser.parse('今天只有20分钟，不要练腿');
      expect(s3.availableMinutes, 20);
      expect(s3.avoidedFocus, unorderedEquals(['legs']));
      expect(s3.wantedFocus, isNot(contains('legs')));

      final s4 = CheckInParser.parse('只练胸，今天25分钟不要跑步');
      expect(s4.availableMinutes, 25);
      expect(s4.avoidedFocus, unorderedEquals(['cardio']));
      expect(s4.wantedFocus, unorderedEquals(['chest']));

      final s5 = CheckInParser.parse('今天不需要有氧，不想跑步，练背');
      expect(s5.avoidedFocus, unorderedEquals(['cardio']));
      expect(s5.wantedFocus, unorderedEquals(['back']));

      final s6 = CheckInParser.parse('练背，不练腿');
      expect(s6.avoidedFocus, unorderedEquals(['legs']));
      expect(s6.wantedFocus, unorderedEquals(['back']));

      final s7 = CheckInParser.parse('不练腿，练胸');
      expect(s7.avoidedFocus, unorderedEquals(['legs']));
      expect(s7.wantedFocus, unorderedEquals(['chest']));

      final s8 = CheckInParser.parse('不练腿练胸');
      expect(s8.avoidedFocus, unorderedEquals(['legs']));
      expect(s8.wantedFocus, unorderedEquals(['chest']));

      final s9 = CheckInParser.parse('不要有氧也不要练腿');
      expect(s9.avoidedFocus, unorderedEquals(['cardio', 'legs']));
      expect(s9.wantedFocus, isNot(contains('cardio')));
      expect(s9.wantedFocus, isNot(contains('legs')));
    });

    test('parses explicit Chinese durations and rejects ambiguous text', () {
      expect(CheckInParser.parseExplicitMinutes('十分钟'), 10);
      expect(CheckInParser.parseExplicitMinutes('十五分钟'), 15);
      expect(CheckInParser.parseExplicitMinutes('二十五分钟'), 25);
      expect(CheckInParser.parseExplicitMinutes('四十五分钟'), 45);
      expect(CheckInParser.parseExplicitMinutes('九十九分钟'), 99);
      expect(CheckInParser.parseExplicitMinutes('半小时'), 30);
      expect(CheckInParser.parseExplicitMinutes('半个小时'), 30);
      expect(CheckInParser.parseExplicitMinutes('一小时'), 60);
      expect(CheckInParser.parseExplicitMinutes('一个小时'), 60);
      expect(CheckInParser.parseExplicitMinutes('一个半小时'), 90);
      expect(CheckInParser.parseExplicitMinutes('两小时'), 120);
      expect(CheckInParser.parseExplicitMinutes('两个小时'), 120);

      for (final ambiguous in const [
        '今天练25',
        '今天练三十',
        '十几分钟',
        '二十几分钟',
        '三四十分钟',
        '两三十分钟',
        '几十分钟',
        '一两个小时',
        '20-30分钟',
        '十分累，想练胸',
        '今天5分钟',
      ]) {
        expect(
          CheckInParser.parseExplicitMinutes(ambiguous),
          isNull,
          reason: 'Expected null explicit minutes for "$ambiguous"',
        );
        expect(
          CheckInParser.parse(ambiguous).availableMinutes,
          60,
          reason: 'Expected default 60 minutes for "$ambiguous"',
        );
      }
    });

    test(
      'nullable energy helper, override merging, and high-risk preservation',
      () {
        expect(CheckInParser.parseExplicitEnergy('今天30分钟，不练腿'), isNull);
        expect(CheckInParser.parseExplicitEnergy('没睡好'), 2);
        expect(CheckInParser.parseExplicitEnergy('有点累'), 3);
        expect(CheckInParser.parseExplicitEnergy('状态不错'), 4);

        final merged = CheckInParser.parse(
          '今天不要有氧，练核心',
          overrideAvoided: const ['legs', 'cardio'],
          overrideWanted: const ['cardio', 'core'],
        );
        expect(merged.avoidedFocus, unorderedEquals(['legs', 'cardio']));
        expect(merged.wantedFocus, unorderedEquals(['core']));

        final filteredEmpty = CheckInParser.parse(
          '不要有氧',
          overrideWanted: const ['cardio'],
        );
        expect(filteredEmpty.avoidedFocus, unorderedEquals(['cardio']));
        expect(filteredEmpty.wantedFocus, isNot(contains('cardio')));

        final highRisk = CheckInParser.parse('今天胸痛，十五分钟，不要练腿');
        expect(highRisk.isHighRisk, isTrue);
        expect(highRisk.highRiskReason, 'chest_pain');
        expect(highRisk.availableMinutes, 15);
      },
    );

    test(
      'excludes background durations and parses compound durations and bounded avoidance',
      () {
        final cases = <(String, int, int, List<String>, List<String>)>[
          ('昨天只睡了5小时，今天只能练20分钟', 20, 3, [], ['full_body']),
          ('今天25分钟，昨晚睡了6个小时', 25, 3, [], ['full_body']),
          ('今天只有1个半小时，练背', 90, 3, [], ['back']),
          ('今天1小时20分钟，练胸', 80, 3, [], ['chest']),
          ('今天一个小时十分钟，不需要跑步', 70, 3, ['cardio'], ['full_body']),
          ('今天30分钟，不用跑步，练背', 30, 3, ['cardio'], ['back']),
          ('今天最多四十五分钟，别让我跑步', 45, 3, ['cardio'], ['full_body']),
          ('开了2小时的会，我只有25分钟，不要练肩膀', 25, 3, ['shoulders'], ['full_body']),
          ('昨天没睡好，练二十分钟', 20, 2, [], ['full_body']),
          ('训练半小时，今天没睡好', 30, 2, [], ['full_body']),
          ('没睡好只有25分钟', 25, 2, [], ['full_body']),
          ('一个小时练背，20分钟有氧', 60, 3, [], ['back', 'cardio']),
          ('今天30分钟，不要给我安排有氧，练背', 30, 3, ['cardio'], ['back']),
          ('不要太累，练背', 60, 3, [], ['back']),
          ('特别想跑步，今天30分钟', 30, 3, [], ['full_body']),
        ];

        for (final (text, minutes, energy, avoided, wanted) in cases) {
          final parsed = CheckInParser.parse(text);
          expect(parsed.availableMinutes, minutes, reason: text);
          expect(parsed.energyLevel, energy, reason: text);
          expect(parsed.avoidedFocus, unorderedEquals(avoided), reason: text);
          expect(parsed.wantedFocus, unorderedEquals(wanted), reason: text);
        }

        for (final backgroundOnly in const [
          '昨天只睡了5小时',
          '开了2小时的会',
          '通勤1小时',
          '久坐8小时',
        ]) {
          expect(
            CheckInParser.parseExplicitMinutes(backgroundOnly),
            isNull,
            reason: 'Expected null explicit minutes for "$backgroundOnly"',
          );
        }
      },
    );

    test(
      'handles expanded Chinese avoidance triggers, transitions, and non-workout negations',
      () {
        final cases = <(String, int?, List<String>, List<String>)>[
          // Regression blockers: prohibition/inability must avoid, not promote.
          ('今天只有25分钟，不能练腿', 25, ['legs'], ['full_body']),
          ('这周不能练肩，30分钟', 30, ['shoulders'], ['full_body']),
          ('不能练腹，25分钟', 25, ['core'], ['full_body']),
          ('今天35分钟，不能做有氧', 35, ['cardio'], ['full_body']),
          // Expanded Chinese triggers and topic-first forms.
          ('今天不可以练腿', null, ['legs'], ['full_body']),
          ('今天不适合做有氧', null, ['cardio'], ['full_body']),
          ('今天不宜练肩', null, ['shoulders'], ['full_body']),
          ('禁止练腿', null, ['legs'], ['full_body']),
          ('不能再练腿', null, ['legs'], ['full_body']),
          ('今天不想再做有氧', null, ['cardio'], ['full_body']),
          ('今天练不了腿', null, ['legs'], ['full_body']),
          ('腿不能练', null, ['legs'], ['full_body']),
          ('腿部今天不能练', null, ['legs'], ['full_body']),
          ('肩膀先不练', null, ['shoulders'], ['full_body']),
          ('暂时不练腿', null, ['legs'], ['full_body']),
          ('腿部暂时不练', null, ['legs'], ['full_body']),
          ('腿先别练', null, ['legs'], ['full_body']),
          ('不要练腿和肩', null, ['legs', 'shoulders'], ['full_body']),
          ('不要练腿改练胸', null, ['legs'], ['chest']),
          // Mid-sentence transitions preserving positive targets.
          ('今天不能练腿，想练胸', null, ['legs'], ['chest']),
          ('不能练腿只练胸', null, ['legs'], ['chest']),
          ('不能跑步但想练背', null, ['cardio'], ['back']),
          ('练胸不练腿', null, ['legs'], ['chest']),
          // Non-workout / sleep / positive-emphasis false-positive guards.
          ('不能熬夜，今天练腿', null, [], ['legs']),
          ('不想熬夜，今天练背', null, [], ['back']),
          ('今天特别想练腿', null, [], ['legs']),
          ('不能熬夜今天练腿', null, [], ['legs']),
          ('昨晚睡不够，今天练胸', null, [], ['chest']),
          ('不想久坐，今天练肩', null, [], ['shoulders']),
        ];

        for (final (text, expectedMinutes, avoided, wanted) in cases) {
          final parsed = CheckInParser.parse(text);
          if (expectedMinutes != null) {
            expect(parsed.availableMinutes, expectedMinutes, reason: text);
          }
          expect(parsed.avoidedFocus, unorderedEquals(avoided), reason: text);
          expect(parsed.wantedFocus, unorderedEquals(wanted), reason: text);
        }
      },
    );
  });

  group('HomeScreen check-in precedence and state isolation', () {
    Future<(FitRelayStore, ApiClient, List<Map<String, dynamic>>)>
    buildHarness() async {
      final store = FitRelayStore();
      final sent = <Map<String, dynamic>>[];
      final api = ApiClient(
        store: store,
        baseUrl: 'https://checkin-regression.test',
        client: MockClient((request) async {
          if (request.url.path == '/v1/installations') {
            return http.Response(
              jsonEncode({
                'installation_id': 'test-install',
                'access_token': 'local_test_token_for_checkin_regression',
              }),
              201,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.url.path == '/v1/coach/plans') {
            sent.add(
              jsonDecode(utf8.decode(request.bodyBytes))
                  as Map<String, dynamic>,
            );
          }
          return http.Response('{}', 503);
        }),
      );
      await api.loginWithApiKey('LOCAL-TEST');
      return (store, api, sent);
    }

    Future<void> pumpHome(
      WidgetTester tester, {
      required FitRelayStore store,
      required ApiClient api,
      DateTime? date,
      bool openAdjustment = true,
    }) async {
      await tester.binding.setSurfaceSize(const Size(430, 1100));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: HomeScreen(
            date: date ?? DateTime(2026, 7, 24),
            environmentService: _DummyEnvironment(),
            store: store,
            apiClient: api,
            autoCheckUpdate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (openAdjustment) {
        await tester.tap(find.byKey(const ValueKey('home_adjust')));
        await tester.pumpAndSettle();
      }
    }

    Future<void> tapText(WidgetTester tester, String text) async {
      final target = find.textContaining(text).first;
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    testWidgets('typed 60分钟 overrides default 40 immediately and on submit', (
      tester,
    ) async {
      final (store, api, sent) = await buildHarness();
      await pumpHome(tester, store: store, api: api);

      expect(find.textContaining('让 Kimo 重新规划 · 40 分钟'), findsOneWidget);
      await tapText(tester, '文字补充');
      await tester.enterText(
        find.byKey(const ValueKey('home_checkin_text_input')),
        '60分钟',
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('让 Kimo 重新规划 · 60 分钟'), findsOneWidget);
      await tapText(tester, '让 Kimo 重新规划');

      final checkin = sent.single['checkin'] as Map<String, dynamic>;
      expect(checkin['available_minutes'], 60);
      expect(checkin['energy_level'], 3);
      expect(checkin['raw_text'], '60分钟');
      final intent = await store.loadLastIntent();
      expect(intent?.availableMinutes, 60);
    });

    testWidgets(
      'manual duration pill after typing wins without rewriting text or resetting energy',
      (tester) async {
        final (store, api, sent) = await buildHarness();
        await pumpHome(tester, store: store, api: api);

        await tapText(tester, '不练腿');
        await tapText(tester, '文字补充');
        const originalText = '今天只有25分钟，没睡好，不做有氧';
        await tester.enterText(
          find.byKey(const ValueKey('home_checkin_text_input')),
          originalText,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('让 Kimo 重新规划 · 25 分钟'), findsOneWidget);

        await tapText(tester, '60');
        expect(find.textContaining('让 Kimo 重新规划 · 60 分钟'), findsOneWidget);
        final field = tester.widget<TextField>(
          find.byKey(const ValueKey('home_checkin_text_input')),
        );
        expect(field.controller?.text, originalText);

        await tapText(tester, '让 Kimo 重新规划');

        final checkin = sent.single['checkin'] as Map<String, dynamic>;
        expect(checkin['available_minutes'], 60);
        expect(checkin['energy_level'], 2);
        expect(checkin['avoided_focus'], unorderedEquals(['legs', 'cardio']));
        expect(checkin['raw_text'], originalText);
        final intent = await store.loadLastIntent();
        expect(intent?.availableMinutes, 60);
        expect(intent?.energyLevel, 2);
        expect(intent?.avoidedFocus, unorderedEquals(['legs', 'cardio']));
      },
    );

    testWidgets(
      'keeps exact 30 minutes without snapping, preserves unspecified energy, and clears text constraints cleanly',
      (tester) async {
        final (store, api, sent) = await buildHarness();
        await pumpHome(tester, store: store, api: api);

        await tapText(tester, '很好');
        await tapText(tester, '不练腿');
        await tapText(tester, '文字补充');
        await tester.enterText(
          find.byKey(const ValueKey('home_checkin_text_input')),
          '今天半小时，不想做有氧',
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('让 Kimo 重新规划 · 30 分钟'), findsOneWidget);
        expect(find.text('✓ 不做有氧'), findsOneWidget);
        expect(find.text('✓ 不练腿'), findsOneWidget);

        // Clearing text removes deleted text duration/avoided constraints while
        // preserving explicit button selections.
        await tester.enterText(
          find.byKey(const ValueKey('home_checkin_text_input')),
          '',
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('让 Kimo 重新规划 · 40 分钟'), findsOneWidget);
        expect(find.text('✓ 不练腿'), findsOneWidget);
        expect(find.text('✓ 不做有氧'), findsNothing);

        await tapText(tester, '让 Kimo 重新规划');
        final checkin = sent.single['checkin'] as Map<String, dynamic>;
        expect(checkin['available_minutes'], 40);
        expect(checkin['energy_level'], 4);
        expect(checkin['avoided_focus'], unorderedEquals(['legs']));
      },
    );

    testWidgets(
      'keyboard submit matches direct start and preserves high-risk stop dialog',
      (tester) async {
        final (store, api, sent) = await buildHarness();
        await pumpHome(tester, store: store, api: api);

        await tapText(tester, '文字补充');
        await tester.enterText(
          find.byKey(const ValueKey('home_checkin_text_input')),
          '今天胸痛，25分钟',
        );
        await tester.pumpAndSettle();
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();

        expect(find.text('今天先休息'), findsOneWidget);
        expect(find.byType(PlanScreen), findsNothing);
        expect(sent, isEmpty);

        await tapText(tester, '知道了');
        await tester.enterText(
          find.byKey(const ValueKey('home_checkin_text_input')),
          '今天不要有氧，练核心，30分钟',
        );
        await tester.pumpAndSettle();
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();

        final checkin = sent.single['checkin'] as Map<String, dynamic>;
        expect(checkin['available_minutes'], 30);
        expect(checkin['avoided_focus'], unorderedEquals(['cardio']));
        expect(checkin['wanted_focus'], unorderedEquals(['core']));
        final plan = tester.widget<PlanScreen>(find.byType(PlanScreen)).plan;
        expect(plan.estimatedMinutes, lessThanOrEqualTo(30));
        expect(plan.exercises.where((e) => e.isCardio), isEmpty);
      },
    );

    testWidgets(
      'tapping text-derived avoided pill gives feedback, focuses text input, and keeps manual toggle transparent',
      (tester) async {
        final (store, api, sent) = await buildHarness();
        await pumpHome(tester, store: store, api: api);

        final inputFinder = find.byKey(
          const ValueKey('home_checkin_text_input'),
        );
        await tapText(tester, '文字补充');
        await tester.enterText(inputFinder, '今天只有25分钟，不能练腿');
        await tester.pumpAndSettle();
        expect(find.text('✓ 不练腿'), findsOneWidget);
        expect(find.textContaining('让 Kimo 重新规划 · 25 分钟'), findsOneWidget);

        // Collapse text input, then tap the text-derived constraint pill.
        await tapText(tester, '收起输入');
        expect(inputFinder, findsNothing);

        final noticeFinder = find.byKey(
          const ValueKey('home_avoided_input_notice'),
        );
        await tapText(tester, '✓ 不练腿');
        expect(find.text('✓ 不练腿'), findsOneWidget);
        expect(find.text('这项限制来自下方文字，修改后即可取消'), findsOneWidget);
        expect(inputFinder, findsOneWidget);
        expect(
          tester.getBottomLeft(noticeFinder).dy,
          lessThan(tester.getTopLeft(inputFinder).dy),
        );
        expect(
          tester.widget<TextField>(inputFinder).focusNode?.hasFocus,
          isTrue,
        );
        expect(sent, isEmpty);

        // Clearing text removes the constraint, confirming tap did not lock it.
        await tester.enterText(inputFinder, '');
        await tester.pumpAndSettle();
        expect(find.text('✓ 不练腿'), findsNothing);
        expect(noticeFinder, findsNothing);

        // When selected by both manual toggle and text, user sees overlap and
        // tapping once clears manual state with explicit feedback while keeping
        // the text-derived protection active.
        await tapText(tester, '不练腿');
        await tester.enterText(inputFinder, '今天不能练腿，30分钟');
        await tester.pumpAndSettle();
        expect(find.text('这项限制也写在下方，关闭选项后仍需修改文字'), findsOneWidget);
        expect(
          tester.getBottomLeft(noticeFinder).dy,
          lessThan(tester.getTopLeft(inputFinder).dy),
        );

        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(inputFinder).focusNode?.hasFocus,
          isFalse,
        );

        await tapText(tester, '✓ 不练腿');
        expect(find.text('✓ 不练腿'), findsOneWidget);
        expect(find.text('已关闭手动选项，修改下方文字才能解除限制'), findsOneWidget);
        expect(
          tester.getBottomLeft(noticeFinder).dy,
          lessThan(tester.getTopLeft(inputFinder).dy),
        );
        expect(
          tester.widget<TextField>(inputFinder).focusNode?.hasFocus,
          isTrue,
        );
        expect(sent, isEmpty);

        // A second tap keeps manual off and switches to the text-only hint.
        await tapText(tester, '✓ 不练腿');
        expect(find.text('这项限制来自下方文字，修改后即可取消'), findsOneWidget);
        expect(
          tester.widget<TextField>(inputFinder).focusNode?.hasFocus,
          isTrue,
        );

        // Removing the text constraint now clears the pill completely.
        await tester.enterText(inputFinder, '');
        await tester.pumpAndSettle();
        expect(find.text('✓ 不练腿'), findsNothing);

        // Legacy fallback preserved: if manual toggle was not turned off,
        // clearing the text keeps the explicit manual selection.
        await tapText(tester, '不练腿');
        await tester.enterText(inputFinder, '今天不能练腿，30分钟');
        await tester.pumpAndSettle();
        await tester.enterText(inputFinder, '');
        await tester.pumpAndSettle();
        expect(find.text('✓ 不练腿'), findsOneWidget);
        expect(sent, isEmpty);
      },
    );

    testWidgets(
      're-tapping text-derived avoided pill while focused re-shows hidden keyboard and places notice above input',
      (tester) async {
        final (store, api, sent) = await buildHarness();
        await pumpHome(tester, store: store, api: api);

        final inputFinder = find.byKey(
          const ValueKey('home_checkin_text_input'),
        );
        final noticeFinder = find.byKey(
          const ValueKey('home_avoided_input_notice'),
        );

        await tapText(tester, '文字补充');
        await tester.enterText(inputFinder, '今天腿先别练，来套核心，25分钟');
        await tester.pumpAndSettle();
        expect(find.text('✓ 不练腿'), findsOneWidget);
        expect(find.textContaining('让 Kimo 重新规划 · 25 分钟'), findsOneWidget);
        expect(
          tester.widget<TextField>(inputFinder).focusNode?.hasFocus,
          isTrue,
        );
        expect(tester.testTextInput.isVisible, isTrue);

        // Simulate Android Back dismissing the IME while the input keeps focus.
        await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
        await tester.pump();
        expect(
          tester.widget<TextField>(inputFinder).focusNode?.hasFocus,
          isTrue,
        );
        expect(tester.testTextInput.isVisible, isFalse);

        final showCallsBefore = tester.testTextInput.log
            .where((call) => call.method == 'TextInput.show')
            .length;

        await tapText(tester, '✓ 不练腿');
        expect(find.text('✓ 不练腿'), findsOneWidget);
        expect(find.text('这项限制来自下方文字，修改后即可取消'), findsOneWidget);
        expect(noticeFinder, findsOneWidget);
        expect(
          tester.getBottomLeft(noticeFinder).dy,
          lessThan(tester.getTopLeft(inputFinder).dy),
        );
        expect(
          tester.widget<TextField>(inputFinder).focusNode?.hasFocus,
          isTrue,
        );
        expect(tester.testTextInput.isVisible, isTrue);
        final showCallsAfter = tester.testTextInput.log
            .where((call) => call.method == 'TextInput.show')
            .length;
        expect(showCallsAfter, greaterThan(showCallsBefore));
        expect(sent, isEmpty);

        // Unrelated manual toggles must not steal focus or show the keyboard.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        final showCallsBeforeManualTap = tester.testTextInput.log
            .where((call) => call.method == 'TextInput.show')
            .length;
        await tapText(tester, '不做有氧');
        expect(find.text('✓ 不做有氧'), findsOneWidget);
        expect(
          tester.widget<TextField>(inputFinder).focusNode?.hasFocus,
          isFalse,
        );
        expect(
          tester.testTextInput.log
              .where((call) => call.method == 'TextInput.show')
              .length,
          showCallsBeforeManualTap,
        );

        // Tapping the text-derived pill while unfocused focuses and shows IME.
        await tapText(tester, '✓ 不练腿');
        expect(find.text('✓ 不练腿'), findsOneWidget);
        expect(
          tester.widget<TextField>(inputFinder).focusNode?.hasFocus,
          isTrue,
        );
        expect(tester.testTextInput.isVisible, isTrue);
        expect(
          tester.testTextInput.log
              .where((call) => call.method == 'TextInput.show')
              .length,
          greaterThan(showCallsBeforeManualTap),
        );
        expect(
          tester.getBottomLeft(noticeFinder).dy,
          lessThan(tester.getTopLeft(inputFinder).dy),
        );
        expect(sent, isEmpty);
      },
    );

    testWidgets('home preview follows edits to the training style', (
      tester,
    ) async {
      final (store, api, sent) = await buildHarness();
      await pumpHome(tester, store: store, api: api);
      await tapText(tester, '文字补充');
      final field = find.byKey(const ValueKey('home_checkin_text_input'));
      for (final (text, title) in [
        ('我想练普拉提深层肌肉', '垫上普拉提 · 深层核心'),
        ('想练深层核心', '深层核心稳定训练'),
        ('今天不练普拉提', '今日全身训练'),
        ('普拉提', '垫上普拉提 · 深层核心'),
        ('', '今日全身训练'),
      ]) {
        await tester.enterText(field, text);
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget, reason: text);
      }
      expect(sent, isEmpty);
    });

    for (final voice in [false, true]) {
      testWidgets('Pilates check-in survives a cloud outage (voice: $voice)', (
        tester,
      ) async {
        final (store, api, sent) = await buildHarness();
        final today = DateTime.now();
        await pumpHome(
          tester,
          store: store,
          api: api,
          date: today,
          openAdjustment: !voice,
        );
        const raw = '我想练普拉提深层肌肉';
        final field = find.byKey(const ValueKey('home_checkin_text_input'));
        if (voice) {
          final button = find.byKey(const ValueKey('home_voice_orb'));
          await tester.tap(button);
          await tester.pumpAndSettle();
          expect(find.byType(BottomSheet), findsNothing);
          expect(field, findsNothing);
          tester.widget<HoldToTalkVoiceButton>(button).onTranscript(raw);
        } else {
          await tapText(tester, '文字补充');
          await tester.enterText(field, raw);
        }
        if (voice) {
          expect(field, findsNothing);
          expect(find.byKey(const ValueKey('home_generate_plan')), findsNothing);
        } else {
          await tester.pumpAndSettle();
          expect(tester.widget<TextField>(field).controller?.text, raw);
          expect(find.text('垫上普拉提 · 深层核心'), findsOneWidget);
          final start = find.byKey(const ValueKey('home_generate_plan'));
          await tester.ensureVisible(start);
          await tester.tap(start);
        }
        await tester.pumpAndSettle();

        expect(sent, hasLength(1));
        final checkin = sent.single['checkin'] as Map<String, dynamic>;
        expect(checkin['raw_text'], raw);
        expect(checkin['training_style'], 'mat_pilates');
        expect(checkin['wanted_focus'], ['core']);
        final plan = tester.widget<PlanScreen>(find.byType(PlanScreen)).plan;
        expect(plan.source, 'local_fallback');
        expect(find.text('垫上普拉提 · 深层核心'), findsOneWidget);
        expect(find.text(plan.exercises.first.cue), findsOneWidget);
        expect(
          plan.exercises.map((e) => e.slug),
          containsAll(['ex_pelvic_tilt', 'ex_dead_bug']),
        );
        for (final ex in plan.exercises) {
          expect(ex.blockType, 'core');
          expect(ex.isTimed, isTrue);
          expect(ex.isCardio, isFalse);
          expect(ex.loadKg, 0);
        }
        final intent = await store.loadLastIntent();
        expect(intent?.rawText, raw);
        expect(intent?.summary, contains('普拉提 · 深层核心'));
        expect(intent?.wantedFocus, ['core']);
        final cached = await store.loadTodayCachedPlan(now: today);
        expect(cached?.id, plan.id);
        expect(cached?.trainingStyle, TrainingStyle.matPilates);
        expect(
          cached?.exercises.map((e) => e.slug),
          plan.exercises.map((e) => e.slug),
        );
      });
    }
  });
}

class _DummyEnvironment implements EnvironmentService {
  @override
  Future<EnvironmentSnapshot?> cached() async => null;

  @override
  Future<EnvironmentSnapshot> refresh() async => EnvironmentSnapshot(
    locationLabel: '上海市',
    weatherLabel: '晴 26°',
    humidity: 55,
    updatedAt: DateTime(2026, 7, 24, 12),
  );
}
