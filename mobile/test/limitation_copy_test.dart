import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/account/account_screen.dart';
import 'package:suilian_ai/features/onboarding/onboarding_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/checkin_parser.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  Widget host(
    ThemeData theme,
    Widget child, {
    double scale = 1.0,
    double inset = 0,
  }) => MaterialApp(
    theme: theme,
    builder: (context, nav) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(scale),
        viewInsets: EdgeInsets.only(bottom: inset),
      ),
      child: nav!,
    ),
    home: child,
  );

  void setPhoneSize(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  test(
    'UserProfile limitation copy preserves storage keys and accurate boundaries',
    () {
      expect(UserProfile.limitationOptions, const ['暂无', '膝盖', '腰背', '肩颈']);
      for (final option in UserProfile.limitationOptions) {
        final description = UserProfile.limitationDescriptionFor(option);
        expect(description, UserProfile.limitationDescriptions[option]);
        expect(description, isNotEmpty);
        expect(description, isNot(contains('角度与幅度')));
        expect(description, isNot(contains('脊柱剪切')));
        expect(description, isNot(contains('绝对安全')));
      }
      expect(UserProfile.limitationDescriptions['肩颈'], contains('过头推举'));
      expect(UserProfile.limitationDescriptions['膝盖'], contains('深蹲'));
      expect(UserProfile.limitationDescriptions['腰背'], contains('硬拉'));
      expect(UserProfile.limitationScopeNotice, contains('已有标签'));
      expect(UserProfile.limitationScopeNotice, isNot(contains('角度')));
      expect(UserProfile.limitationScopeNotice, contains('相关肌群仍可能参与发力'));
      expect(
        UserProfile.limitationDescriptionFor(''),
        UserProfile.limitationDescriptions['暂无'],
      );
      expect(UserProfile.limitationDescriptionFor('手腕'), contains('手腕'));
    },
  );

  testWidgets(
    'onboarding limitation step uses shared copy, fits 320dp 180%, and auto-advances',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = FitRelayStore();
      var completed = false;
      setPhoneSize(tester, const Size(390, 844));

      Widget buildApp({required ThemeData theme, required double scale}) =>
          host(
            theme,
            OnboardingScreen(store: store, onCompleted: () => completed = true),
            scale: scale,
          );

      await tester.pumpWidget(buildApp(theme: AppTheme.dark, scale: 1.0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 800));

      await tester.tap(find.text('开始设置  →'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // Step through gender, birthday, height, weight, and experience to reach limitation.
      for (var step = 0; step < 5; step++) {
        await tester.tap(find.text('继续  →'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }
      expect(find.text('有需要避开的\n部位吗？'), findsOneWidget);

      // Verify narrow screen and large text scale stay scrollable in both themes.
      setPhoneSize(tester, const Size(320, 625));
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        await tester.pumpWidget(buildApp(theme: theme, scale: 1.8));
        await tester.pump();
        expect(tester.takeException(), isNull);
      }

      for (final option in UserProfile.limitationOptions) {
        expect(find.text(option), findsOneWidget);
        expect(
          find.text(UserProfile.limitationDescriptions[option]!),
          findsOneWidget,
        );
      }
      expect(find.textContaining('控制过头推举角度与幅度'), findsNothing);
      expect(
        find.byKey(const ValueKey('onboarding_limitation_notice')),
        findsOneWidget,
      );
      expect(find.text(UserProfile.limitationScopeNotice), findsOneWidget);

      await tester.ensureVisible(find.text('肩颈'));
      await tester.pump();
      await tester.tap(find.text('肩颈'));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
      expect(find.text('还有什么想\n补充的吗？'), findsOneWidget);

      await tester.tap(find.text('保存并进入  →'));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(completed, isTrue);
      final saved = await store.loadProfile();
      expect(saved.limitation, '肩颈');
    },
  );

  testWidgets(
    'account profile edit shows live limitation hint in dark/light themes at 320dp 180% with keyboard',
    (tester) async {
      for (final theme in [AppTheme.dark, AppTheme.light]) {
        SharedPreferences.setMockInitialValues({});
        final store = FitRelayStore();
        await store.saveProfile(UserProfile(limitation: '暂无'));
        setPhoneSize(tester, const Size(320, 625));

        Widget buildApp({required double inset}) => host(
          theme,
          AccountScreen(
            key: ValueKey('account_${theme.brightness}'),
            onLogout: () async {},
            store: store,
          ),
          scale: 1.8,
          inset: inset,
        );

        await tester.pumpWidget(buildApp(inset: 0));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        await tester.tap(find.widgetWithText(TextButton, '编辑'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);

        final hint = find.byKey(const ValueKey('profile_limitation_hint'));
        expect(hint, findsOneWidget);
        expect(
          find.descendant(
            of: hint,
            matching: find.textContaining(
              UserProfile.limitationDescriptions['暂无']!,
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: hint,
            matching: find.text(UserProfile.limitationScopeNotice),
          ),
          findsOneWidget,
        );

        for (final option in const ['膝盖', '腰背', '肩颈']) {
          final chip = find.widgetWithText(ChoiceChip, option);
          await tester.ensureVisible(chip);
          await tester.pump();
          await tester.tap(chip);
          await tester.pump();
          expect(
            find.descendant(
              of: hint,
              matching: find.textContaining(
                UserProfile.limitationDescriptions[option]!,
              ),
            ),
            findsOneWidget,
          );
        }

        // Simulate open IME keyboard and verify scrollable input and save work cleanly.
        await tester.pumpWidget(buildApp(inset: 310));
        await tester.pump();
        expect(tester.takeException(), isNull);

        final noteField = find.byType(TextField).last;
        await tester.ensureVisible(noteField);
        await tester.pump();
        await tester.enterText(noteField, '过头推举不舒服');
        await tester.pump();

        final saveButton = find.widgetWithText(FilledButton, '保存资料');
        await tester.ensureVisible(saveButton);
        await tester.pump();
        await tester.tap(saveButton);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        // Flush post-pop profile persistence and reload microtasks.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);

        final saved = await store.loadProfile();
        expect(saved.limitation, '肩颈');
        expect(saved.spokenIntroduction, '过头推举不舒服');
      }
    },
  );

  testWidgets('plan screen summary labels active limitation as 训练限制', (
    tester,
  ) async {
    Future<void> verifySummary({
      required ThemeData theme,
      required String limitation,
      required bool expectLabel,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final store = FitRelayStore();
      await store.saveProfile(UserProfile(limitation: limitation));
      final generated = await const LocalWorkoutPlanner().generate(
        WorkoutPlanningContext(
          profile: UserProfile(limitation: limitation),
          parsedCheckIn: CheckInParser.parse('今天练 30 分钟'),
          daysSinceLastWorkout: 1,
          memories: const [],
          capabilities: const {},
          muscleStates: const [],
        ),
      );
      final plan = (generated as WorkoutPlanResult).plan.copyWith(
        exercises: const [],
      );

      await tester.pumpWidget(
        host(
          theme,
          PlanScreen(
            key: ValueKey('plan_${theme.brightness}_$limitation'),
            plan: plan,
            store: store,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      if (expectLabel) {
        expect(find.textContaining('训练限制 · $limitation'), findsOneWidget);
        expect(find.textContaining('关注部位 · $limitation'), findsNothing);
      } else {
        expect(find.textContaining('训练限制'), findsNothing);
      }
    }

    await verifySummary(
      theme: AppTheme.dark,
      limitation: '肩颈',
      expectLabel: true,
    );
    await verifySummary(
      theme: AppTheme.light,
      limitation: '暂无',
      expectLabel: false,
    );
  });

  group('manual cardio choices', () {
    final step = catalogEntryForSlug(homeBodyweightCardioSlug)!;
    final cardio = buildExerciseFromCatalog(step, itemId: 'c');
    const strength = WorkoutExercise(
      itemId: 's',
      slug: 'machine_chest_press',
      name: '器械推胸',
      sets: 4,
      repsMin: 12,
      repsMax: 12,
      restSeconds: 90,
      loadKg: 30,
      cue: '',
    );
    const constraint = CoachMemory(
      id: 'cardio',
      type: MemoryType.constraint,
      content: '个人说明：不能做有氧',
      source: 'user',
      confidence: 1,
      status: 'confirmed',
      createdAtMs: 1,
      updatedAtMs: 1,
    );
    final preference = constraint.copyWith(type: MemoryType.preference);

    Future<FitRelayStore> showPlan(
      WidgetTester tester,
      List<WorkoutExercise> items, {
      CoachMemory memory = constraint,
      double scale = 1,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final store = FitRelayStore();
      await store.saveProfile(UserProfile(limitation: '暂无'));
      await store.saveMemory(memory);
      final plan = WorkoutPlan(
        id: 'manual',
        title: '全身训练',
        goalSummary: '测试',
        coachMessage: '稳定完成',
        estimatedMinutes: 25,
        source: 'local_fallback',
        exercises: items,
        sessionAvoidedFocus: const ['cardio'],
      );
      await tester.pumpWidget(
        host(
          AppTheme.light,
          PlanScreen(plan: plan, store: store),
          scale: scale,
        ),
      );
      await tester.pumpAndSettle();
      return store;
    }

    Future<void> tap(WidgetTester tester, Finder control) async {
      await tester.ensureVisible(control);
      await tester.pumpAndSettle();
      await tester.tap(control);
      await tester.pumpAndSettle();
    }

    Future<void> chooseStep(WidgetTester tester) async {
      tester.state<NavigatorState>(find.byType(Navigator)).pop(step);
      await tester.pumpAndSettle();
    }

    test('only confirmed constraints block cardio and its replacements', () {
      const planner = LocalWorkoutPlanner();
      final profile = UserProfile(limitation: '暂无');
      expect(
        isCardioEntryBlockedByConstraints(step, profile, [constraint]),
        isTrue,
      );
      expect(
        isCardioEntryBlockedByConstraints(step, profile, [
          preference,
          constraint.copyWith(status: 'suggested'),
        ]),
        isFalse,
      );
      for (final blocked in [true, false]) {
        final limits = <String>{if (blocked) '不能做有氧'};
        final swaps = planner.pickQuickSwapCandidates(
          current: cardio,
          excludeSlugs: const {},
          constraints: limits,
        );
        final replacement = planner.pickReplacementExercise(
          current: cardio,
          excludeSlugs: const {},
          constraints: limits,
        );
        expect(swaps.isEmpty, blocked);
        expect(replacement == null, blocked);
      }
    });

    testWidgets('explains the excluded choice at large text sizes', (
      tester,
    ) async {
      setPhoneSize(tester, const Size(320, 625));
      await showPlan(tester, [strength], scale: 1.8);
      final label = find.text('有氧已排除');
      await tester.scrollUntilVisible(
        label,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      final chip = find
          .ancestor(of: label, matching: find.byType(InkWell))
          .first;
      expect(tester.getSize(chip).height, greaterThanOrEqualTo(44));
      expect(find.text('＋ 有氧'), findsNothing);
      await tap(tester, label);
      expect(find.text(cardioExcludedByConstraintMessage), findsOneWidget);
      expect(find.textContaining('个人说明'), findsNothing);
    });

    for (final onlyCardio in [true, false]) {
      testWidgets(
        'allows removal unless the plan would be empty ($onlyCardio)',
        (tester) async {
          setPhoneSize(tester, const Size(390, 844));
          final other = onlyCardio ? cardio.copyWith(itemId: 'c2') : strength;
          final store = await showPlan(tester, [other, cardio]);
          await tap(tester, find.text('取消有氧'));
          final saved = (await store.loadTodayCachedPlan())!;
          if (onlyCardio) {
            expect(find.text('当前只有有氧动作，请先添加其他动作。'), findsOneWidget);
            expect(saved.exercises, hasLength(2));
          } else {
            expect(find.text('有氧已排除'), findsOneWidget);
            expect(saved.exercises.single.slug, strength.slug);
          }
        },
      );
    }

    for (final replace in [false, true]) {
      testWidgets(
        'rejects a blocked pick before logging it (replace=$replace)',
        (tester) async {
          setPhoneSize(tester, const Size(390, 844));
          final store = await showPlan(tester, [strength]);
          if (replace) {
            await tap(tester, find.byTooltip('调整器械推胸'));
            await tap(tester, find.text('替换动作'));
            await tap(tester, find.text('浏览全部动作库  ›'));
          } else {
            await tap(tester, find.text('＋ 加动作'));
          }
          await chooseStep(tester);
          expect(find.text(cardioExcludedByConstraintMessage), findsOneWidget);
          expect(find.textContaining('个人说明'), findsNothing);
          expect(
            (await store.loadExercisePreferences()).usageCount(step.slug),
            0,
          );
          expect(
            (await store.loadTodayCachedPlan())!.exercises.single.slug,
            strength.slug,
          );
        },
      );
    }

    testWidgets('preferences and same-day exclusions allow a manual choice', (
      tester,
    ) async {
      setPhoneSize(tester, const Size(390, 844));
      final store = await showPlan(tester, [strength], memory: preference);
      expect(find.text('有氧已排除'), findsNothing);
      await tap(tester, find.text('＋ 有氧'));
      expect(find.text('取消有氧'), findsOneWidget);
      await tap(tester, find.text('取消有氧'));
      await tap(tester, find.text('＋ 加动作'));
      await chooseStep(tester);
      expect(
        (await store.loadTodayCachedPlan())!.exercises.last.slug,
        step.slug,
      );
      expect((await store.loadExercisePreferences()).usageCount(step.slug), 1);
    });
  });
}
