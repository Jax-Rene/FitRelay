import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/course_packs/course_packs_screen.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/course_pack_filter.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

WorkoutExercise _strengthEx(
  String slug,
  String name, {
  int? targetDurationSeconds,
}) => WorkoutExercise(
  itemId: 'item_$slug',
  slug: slug,
  name: name,
  blockType: 'strength',
  sets: 3,
  repsMin: 12,
  repsMax: 12,
  targetDurationSeconds: targetDurationSeconds,
  restSeconds: 90,
  loadKg: 20,
  cue: '',
);

WorkoutExercise _cardioEx() => const WorkoutExercise(
  itemId: 'item_cardio',
  slug: 'incline_treadmill_walk',
  name: '跑步机快走',
  blockType: 'cardio',
  sets: 1,
  repsMin: 15,
  repsMax: 15,
  targetDurationSeconds: 900,
  restSeconds: 0,
  loadKg: 0,
  cue: '',
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('coursePackFilter model', () {
    test(
      'coursePackMuscles uses muscleForExercise across all exercises including full-body and 4th+ muscle',
      () {
        final pack = WorkoutCoursePack(
          id: 'multi_muscle',
          name: '多部位全身包',
          createdAtMs: 1000,
          updatedAtMs: 1000,
          exercises: [
            _strengthEx('machine_chest_press', '器械推胸'),
            _strengthEx('lat_pulldown', '高位下拉'),
            _strengthEx('leg_press', '腿举'),
            _strengthEx('ex_dumbbell_lateral_raise', '哑铃侧平举'),
            _strengthEx('custom_full_body_flow', '波比跳组合'),
          ],
        );

        // primaryMuscles truncates at 3 and omits full-body, while filter inspection must not.
        expect(pack.primaryMuscles, ['胸部', '背部', '腿部']);

        final muscles = coursePackMuscles(pack);
        expect(muscles, containsAll(['胸部', '背部', '腿部', '肩部', '全身']));
        expect(const CoursePackFilter(muscle: '肩部').matches(pack), isTrue);
        expect(const CoursePackFilter(muscle: '全身').matches(pack), isTrue);
        expect(availableCoursePackMuscles([pack]), [
          '胸部',
          '背部',
          '腿部',
          '肩部',
          '全身',
        ]);
      },
    );

    test(
      'CoursePackTypeFilter classifies strength, cardio, mixed, and timed accurately',
      () {
        final pureStrength = WorkoutCoursePack(
          id: 'pure_strength',
          name: '纯力量',
          createdAtMs: 1,
          updatedAtMs: 1,
          exercises: [_strengthEx('machine_chest_press', '器械推胸')],
        );
        final pureCardio = WorkoutCoursePack(
          id: 'pure_cardio',
          name: '纯有氧',
          createdAtMs: 2,
          updatedAtMs: 2,
          exercises: [_cardioEx()],
        );
        final mixed = WorkoutCoursePack(
          id: 'mixed',
          name: '混合训练',
          createdAtMs: 3,
          updatedAtMs: 3,
          exercises: [_strengthEx('leg_press', '腿举'), _cardioEx()],
        );
        final timedStrength = WorkoutCoursePack(
          id: 'timed_strength',
          name: '计时核心',
          createdAtMs: 4,
          updatedAtMs: 4,
          exercises: [
            _strengthEx(
              'ex_weighted_front_plank',
              '负重平板支撑',
              targetDurationSeconds: 45,
            ),
          ],
        );
        const emptyPack = WorkoutCoursePack(
          id: 'empty',
          name: '空包',
          createdAtMs: 5,
          updatedAtMs: 5,
          exercises: [],
        );

        expect(
          matchesCoursePackType(pureStrength, CoursePackTypeFilter.strength),
          isTrue,
        );
        expect(
          matchesCoursePackType(pureStrength, CoursePackTypeFilter.cardio),
          isFalse,
        );
        expect(
          matchesCoursePackType(pureStrength, CoursePackTypeFilter.mixed),
          isFalse,
        );
        expect(
          matchesCoursePackType(pureStrength, CoursePackTypeFilter.timed),
          isFalse,
        );

        expect(
          matchesCoursePackType(pureCardio, CoursePackTypeFilter.strength),
          isFalse,
        );
        expect(
          matchesCoursePackType(pureCardio, CoursePackTypeFilter.cardio),
          isTrue,
        );
        expect(
          matchesCoursePackType(pureCardio, CoursePackTypeFilter.mixed),
          isFalse,
        );
        expect(
          matchesCoursePackType(pureCardio, CoursePackTypeFilter.timed),
          isTrue,
        );

        expect(
          matchesCoursePackType(mixed, CoursePackTypeFilter.strength),
          isTrue,
        );
        expect(
          matchesCoursePackType(mixed, CoursePackTypeFilter.cardio),
          isTrue,
        );
        expect(
          matchesCoursePackType(mixed, CoursePackTypeFilter.mixed),
          isTrue,
        );
        expect(
          matchesCoursePackType(mixed, CoursePackTypeFilter.timed),
          isTrue,
        );

        expect(
          matchesCoursePackType(timedStrength, CoursePackTypeFilter.strength),
          isTrue,
        );
        expect(
          matchesCoursePackType(timedStrength, CoursePackTypeFilter.cardio),
          isFalse,
        );
        expect(
          matchesCoursePackType(timedStrength, CoursePackTypeFilter.mixed),
          isFalse,
        );
        expect(
          matchesCoursePackType(timedStrength, CoursePackTypeFilter.timed),
          isTrue,
        );

        expect(CoursePackFilter.empty.matches(emptyPack), isTrue);
        expect(
          const CoursePackFilter(
            type: CoursePackTypeFilter.strength,
          ).matches(emptyPack),
          isFalse,
        );
        expect(
          const CoursePackFilter(
            muscle: '腿部',
            type: CoursePackTypeFilter.mixed,
          ).apply([pureStrength, pureCardio, mixed, timedStrength]),
          [mixed],
        );
      },
    );

    test(
      'resolveCoursePackColumns applies breakpoints and degrades under large font scales',
      () {
        expect(resolveCoursePackColumns(contentWidth: 320, textScale: 1.0), 1);
        expect(resolveCoursePackColumns(contentWidth: 679, textScale: 1.0), 1);
        expect(resolveCoursePackColumns(contentWidth: 680, textScale: 1.0), 2);
        expect(resolveCoursePackColumns(contentWidth: 1079, textScale: 1.0), 2);
        expect(resolveCoursePackColumns(contentWidth: 1080, textScale: 1.0), 3);
        expect(resolveCoursePackColumns(contentWidth: 1440, textScale: 1.0), 3);

        // Large text scales automatically step down column density.
        expect(resolveCoursePackColumns(contentWidth: 680, textScale: 1.5), 1);
        expect(resolveCoursePackColumns(contentWidth: 1080, textScale: 1.5), 2);
        expect(resolveCoursePackColumns(contentWidth: 1080, textScale: 2.0), 1);
      },
    );
  });

  group('CoursePacksScreen filtering and adaptive layout', () {
    testWidgets(
      'a single filtered match uses the row on a foldable and phone',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(850, 820));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final store = FitRelayStore();
        await store.saveCoursePack(
          WorkoutCoursePack(
            id: 'legs',
            name: '腿部力量',
            createdAtMs: 101,
            updatedAtMs: 101,
            exercises: [_strengthEx('leg_press', '腿举')],
          ),
        );
        await store.saveCoursePack(
          WorkoutCoursePack(
            id: 'bike',
            name: '教练带练',
            createdAtMs: 102,
            updatedAtMs: 102,
            exercises: [_cardioEx()],
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark,
            home: CoursePacksScreen(store: store),
          ),
        );
        await tester.pumpAndSettle();
        final row = find.byKey(const ValueKey('course_pack_row_mine_bike'));
        final section = find.byKey(const Key('course_pack_my_section'));
        final dividers = find.descendant(
          of: section,
          matching: find.byType(Divider),
        );
        // Two courses fill both halves even if the screen has room for three.
        for (final width in [850.0, 1100.0]) {
          await tester.binding.setSurfaceSize(Size(width, 820));
          await tester.pumpAndSettle();
          expect(
            tester.getSize(row).width * 2 + 12,
            closeTo(tester.getSize(section).width, 1),
          );
          expect(dividers, findsNothing);
        }
        await tester.tap(
          find.byKey(const Key('course_pack_type_filter_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('有氧'),
          ),
        );
        await tester.pumpAndSettle();
        for (final width in [850.0, 360.0, 1100.0]) {
          await tester.binding.setSurfaceSize(Size(width, 820));
          await tester.pumpAndSettle();
          expect(find.text('教练带练'), findsOneWidget);
          expect(dividers, findsNWidgets(2));
          expect(find.text('腿部力量'), findsNothing);
          expect(
            tester.getSize(row).width,
            closeTo(tester.getSize(section).width, 1),
          );
          expect(tester.takeException(), isNull);
        }
      },
    );

    testWidgets(
      'filters custom and starter packs with combined criteria, accurate counts, and empty reset',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        await store.saveCoursePack(
          WorkoutCoursePack(
            id: 'custom_combo',
            name: '四部位全身综合',
            createdAtMs: 2000,
            updatedAtMs: 2000,
            exercises: [
              _strengthEx('machine_chest_press', '器械推胸'),
              _strengthEx('lat_pulldown', '高位下拉'),
              _strengthEx('leg_press', '腿举'),
              _strengthEx('ex_dumbbell_lateral_raise', '哑铃侧平举'),
              _strengthEx('custom_full_body_flow', '波比跳组合'),
              _strengthEx(
                'ex_weighted_front_plank',
                '负重平板支撑',
                targetDurationSeconds: 45,
              ),
            ],
          ),
        );
        await store.saveCoursePack(
          WorkoutCoursePack(
            id: 'custom_cardio',
            name: '纯有氧快走',
            createdAtMs: 1000,
            updatedAtMs: 1000,
            exercises: [_cardioEx()],
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark,
            home: CoursePacksScreen(store: store),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('训练部位'), findsOneWidget);
        expect(find.text('训练类型'), findsOneWidget);
        expect(
          find.byKey(const Key('course_pack_filter_reset_button')),
          findsNothing,
        );

        // Select full-body muscle option derived from custom exercise.
        await tester.tap(
          find.byKey(const Key('course_pack_muscle_filter_button')),
        );
        await tester.pumpAndSettle();
        final fullBodyOption = find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('全身'),
        );
        expect(fullBodyOption, findsOneWidget);
        await tester.tap(fullBodyOption);
        await tester.pumpAndSettle();

        expect(find.text('训练部位 · 全身'), findsOneWidget);
        expect(find.text('已筛选 · 共 1 / 6 个课程包'), findsOneWidget);
        expect(find.text('1 / 2 个'), findsOneWidget);
        expect(find.text('0 / 4 个'), findsOneWidget);
        expect(find.text('四部位全身综合'), findsOneWidget);
        expect(find.text('纯有氧快走'), findsNothing);
        expect(find.text('全身经典力量'), findsNothing);

        // Combine with cardio type to produce empty results and reset from empty state.
        await tester.tap(
          find.byKey(const Key('course_pack_type_filter_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('有氧'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('已筛选 · 共 0 / 6 个课程包'), findsOneWidget);
        expect(find.text('没有符合条件的课程包'), findsOneWidget);
        expect(find.text('当前筛选：全身 · 有氧'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('course_pack_empty_clear_filter_button')),
        );
        await tester.pumpAndSettle();

        expect(find.text('训练部位'), findsOneWidget);
        expect(find.text('训练类型'), findsOneWidget);
        expect(find.text('四部位全身综合'), findsOneWidget);
        expect(find.text('纯有氧快走'), findsOneWidget);
        expect(find.text('全身经典力量'), findsOneWidget);

        // Combine 4th muscle ('肩部') with timed type to verify non-truncated muscle + timed matching.
        await tester.tap(
          find.byKey(const Key('course_pack_muscle_filter_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('肩部'),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('course_pack_type_filter_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('计时'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('已筛选 · 共 1 / 6 个课程包'), findsOneWidget);
        expect(find.text('四部位全身综合'), findsOneWidget);
        expect(find.text('背肩塑形日'), findsNothing);

        // Reset via top filter bar reset button.
        await tester.tap(
          find.byKey(const Key('course_pack_filter_reset_button')),
        );
        await tester.pumpAndSettle();
        expect(find.text('背肩塑形日'), findsOneWidget);
        expect(
          find.byKey(const Key('course_pack_filter_reset_button')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'switches 1/2/3 columns across widths while keeping filter and scroll offset',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 520));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        for (var i = 1; i <= 12; i++) {
          await store.saveCoursePack(
            WorkoutCoursePack(
              id: 'chest_$i',
              name: '胸推训练 $i',
              createdAtMs: i * 1000,
              updatedAtMs: i * 1000,
              exercises: [_strengthEx('machine_chest_press', '器械推胸')],
            ),
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark,
            home: CoursePacksScreen(store: store),
          ),
        );
        await tester.pumpAndSettle();

        // Filter by chest so both custom and starter chest packs remain.
        await tester.tap(
          find.byKey(const Key('course_pack_muscle_filter_button')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.text('胸部'),
          ),
        );
        await tester.pumpAndSettle();

        // Single column at 430px.
        final firstKey = const ValueKey('course_pack_row_mine_chest_12');
        final secondKey = const ValueKey('course_pack_row_mine_chest_11');
        final thirdKey = const ValueKey('course_pack_row_mine_chest_10');

        final single1 = tester.getRect(find.byKey(firstKey));
        final single2 = tester.getRect(find.byKey(secondKey));
        expect((single1.left - single2.left).abs(), lessThan(1));
        expect(single2.top, greaterThanOrEqualTo(single1.bottom));

        // Scroll down before widening to unfolded foldable width (>= 680px).
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        scrollable.position.jumpTo(120);
        await tester.pumpAndSettle();
        expect(scrollable.position.pixels, closeTo(120, 1));

        await tester.binding.setSurfaceSize(const Size(760, 520));
        await tester.pumpAndSettle();

        expect(find.text('训练部位 · 胸部', skipOffstage: false), findsOneWidget);
        expect(
          tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position
              .pixels,
          greaterThan(100),
        );

        // Scroll to top to inspect 2-column geometry.
        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .jumpTo(0);
        await tester.pumpAndSettle();
        final two1 = tester.getRect(find.byKey(firstKey));
        final two2 = tester.getRect(find.byKey(secondKey));
        final two3 = tester.getRect(find.byKey(thirdKey));
        expect((two1.top - two2.top).abs(), lessThan(1));
        expect(two2.left, greaterThan(two1.right));
        expect(two3.top, greaterThanOrEqualTo(two1.bottom));

        // Scroll again and widen to 3-column desktop/tablet width (>= 1080px).
        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .jumpTo(110);
        await tester.pumpAndSettle();

        await tester.binding.setSurfaceSize(const Size(1120, 520));
        await tester.pumpAndSettle();

        expect(find.text('训练部位 · 胸部', skipOffstage: false), findsOneWidget);
        expect(
          tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position
              .pixels,
          greaterThan(90),
        );

        tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position
            .jumpTo(0);
        await tester.pumpAndSettle();
        final three1 = tester.getRect(find.byKey(firstKey));
        final three2 = tester.getRect(find.byKey(secondKey));
        final three3 = tester.getRect(find.byKey(thirdKey));
        expect((three1.top - three2.top).abs(), lessThan(1));
        expect((three2.top - three3.top).abs(), lessThan(1));
        expect(three2.left, greaterThan(three1.right));
        expect(three3.left, greaterThan(three2.right));
      },
    );

    testWidgets(
      'degrades columns under large font and renders cleanly on 320px at 2.0x text scale',
      (tester) async {
        final store = FitRelayStore();
        await store.saveCoursePack(
          WorkoutCoursePack(
            id: 'small_screen_pack',
            name: '超长自定义力量与有氧课程包',
            createdAtMs: 1000,
            updatedAtMs: 1000,
            exercises: [
              _strengthEx('machine_chest_press', '器械推胸'),
              _cardioEx(),
            ],
          ),
        );

        // 720px unfolded width with 1.5x font degrades from 2 columns down to 1.
        await tester.binding.setSurfaceSize(const Size(720, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.dark,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.5)),
              child: child!,
            ),
            home: CoursePacksScreen(store: store),
          ),
        );
        await tester.pumpAndSettle();

        final starter1 = tester.getRect(
          find.byKey(
            const ValueKey('course_pack_row_template_builtin_full_body'),
          ),
        );
        final starter2 = tester.getRect(
          find.byKey(
            const ValueKey('course_pack_row_template_builtin_chest_push'),
          ),
        );
        expect((starter1.left - starter2.left).abs(), lessThan(1));
        expect(starter2.top, greaterThanOrEqualTo(starter1.bottom));
        expect(tester.takeException(), isNull);

        // Only one personal course remains a row alongside a two-column
        // template section. Large text still gets the second line.
        await tester.binding.setSurfaceSize(const Size(1100, 900));
        await tester.pumpAndSettle();
        expect(tester.widget<Text>(find.text('超长自定义力量与有氧课程包')).maxLines, 2);
        expect(tester.takeException(), isNull);

        // 320px narrow phone with 2.0x font renders filter bar, sheets, and actions cleanly.
        await tester.binding.setSurfaceSize(const Size(320, 640));
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey('narrow_2x_app'),
            theme: AppTheme.dark,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2.0)),
              child: child!,
            ),
            home: CoursePacksScreen(store: store),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(
          find.byKey(const Key('course_pack_type_filter_button')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final mixedOption = find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('混合'),
        );
        await tester.ensureVisible(mixedOption);
        await tester.tap(mixedOption);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('超长自定义力量与有氧课程包'), findsOneWidget);

        // More action button remains reachable and opens the pack menu.
        final moreBtn = find.byTooltip('更多操作 超长自定义力量与有氧课程包');
        await tester.ensureVisible(moreBtn);
        await tester.pumpAndSettle();
        await tester.tap(moreBtn);
        await tester.pumpAndSettle();
        expect(find.text('直接开练'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
