import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('stale exercise detail cannot update another account', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final prefs = await SharedPreferences.getInstance();
    const origin = 'https://exercise.test';
    await AccountPreferences.activateForLogin(
      prefs,
      origin: origin,
      apiKey: 'account-a',
    );
    final store = FitRelayStore();
    const slug = 'dumbbell_bench_press';
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: ExerciseDetailScreen(
          entry: catalogEntryForSlug(slug)!,
          store: store,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('设置'));
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await AccountPreferences.activateForLogin(
      prefs,
      origin: origin,
      apiKey: 'account-b',
    );
    await tester.ensureVisible(find.text('保存设定'));
    await tester.tap(find.text('保存设定'));
    await tester.pumpAndSettle();
    expect(await store.loadExercisePresets(), isEmpty);
    await tester.drag(find.text('常用重量与组数'), const Offset(0, 420));
    await tester.pumpAndSettle();
    for (final label in ['标记常做', '不喜欢']) {
      expect(find.text(label), findsOneWidget);
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      final preferences = await store.loadExercisePreferences();
      expect(preferences.isFrequent(slug), isFalse);
      expect(preferences.isDisliked(slug), isFalse);
    }
  });

  test('imports the complete exercise catalog with unique local media', () {
    expect(exerciseCatalog, hasLength(1324));
    expect(
      exerciseCatalog.map((entry) => entry.sourceId).toSet(),
      hasLength(1324),
    );
    expect(exerciseCatalog.every((entry) => entry.images.length == 2), isTrue);
    expect(exerciseCatalog.every((entry) => entry.hasLoopAnimation), isTrue);
    expect(
      exerciseCatalog.every((entry) => entry.instructions.isNotEmpty),
      isTrue,
    );
    expect(
      exerciseCatalog.map((entry) => entry.muscle).toSet(),
      containsAll(<String>['胸部', '背部', '腿部', '肩部', '二头', '三头', '核心', '有氧']),
    );
    expect(
      exerciseCatalog.map((entry) => entry.category).toSet(),
      containsAll(ExerciseCategory.values),
    );
  });

  testWidgets('bundles every cover and demonstration image', (tester) async {
    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.light, home: const SizedBox.shrink()),
    );

    final failures = <String>[];
    await tester.runAsync(() async {
      for (final entry in exerciseCatalog) {
        for (final image in entry.images) {
          try {
            final bytes = await rootBundle.load(image);
            if (bytes.lengthInBytes < 512) failures.add('$image 内容为空');
          } on Object catch (error) {
            failures.add('$image: $error');
          }
        }
      }
    });

    expect(failures, isEmpty, reason: failures.take(10).join('\n'));
  });

  testWidgets('shows an explicit fallback when an image cannot load', (
    tester,
  ) async {
    final missingImageEntry = ExerciseCatalogEntry(
      slug: 'missing_image_test',
      sourceId: 'missing_image_test',
      name: '缺图测试动作',
      muscle: '全身',
      equipment: ExerciseEquipment.bodyweight,
      level: '测试',
      images: const [
        'assets/exercise_library/not-found-0.jpg',
        'assets/exercise_library/not-found-1.jpg',
      ],
      instructions: const ['测试'],
      cue: '测试',
      defaultLoadKg: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(body: AnimatedExercisePreview(entry: missingImageEntry)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('示范图暂不可用'), findsOneWidget);
  });

  testWidgets('plays looping animation and supports pause/resume toggle', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: AnimatedExercisePreview(entry: exerciseCatalog.first),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('动图演示'), findsOneWidget);
    expect(find.text('动作循环演示中'), findsOneWidget);
    expect(find.byTooltip('暂停播放'), findsOneWidget);

    await tester.tap(find.byTooltip('暂停播放'));
    await tester.pump();
    expect(find.text('静态预览'), findsOneWidget);
    expect(find.text('已暂停（静态帧）'), findsOneWidget);
    expect(find.byTooltip('继续播放'), findsOneWidget);

    await tester.tap(find.byTooltip('继续播放'));
    await tester.pump();
    expect(find.text('动图演示'), findsOneWidget);
  });

  testWidgets('respects reduced motion and allows manual animation playback', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: AnimatedExercisePreview(entry: exerciseCatalog.first),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('静态预览'), findsOneWidget);
    expect(find.byTooltip('继续播放'), findsOneWidget);
    await tester.tap(find.byTooltip('继续播放'));
    await tester.pump();
    expect(find.text('动图演示'), findsOneWidget);
  });

  testWidgets('opens the full catalog and filters a non-chest muscle', (
    tester,
  ) async {
    final legCount = exerciseCatalog
        .where((entry) => entry.muscle == '腿部')
        .length;
    await tester.pumpWidget(
      MaterialApp(theme: AppTheme.light, home: const ExerciseLibraryScreen()),
    );
    await tester.pumpAndSettle();

    expect(find.text('找到 1324 个动作'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilterChip, '腿部'));
    await tester.pumpAndSettle();
    expect(legCount, greaterThan(100));
    expect(find.text('找到 $legCount 个动作'), findsOneWidget);
  });

  testWidgets(
    'filters chest exercises by equipment and returns a replacement',
    (tester) async {
      final chestStrengthCount = exerciseCatalog
          .where(
            (entry) =>
                entry.muscle == '胸部' &&
                entry.category == ExerciseCategory.strength,
          )
          .length;
      final dumbbellChestStrengthCount = exerciseCatalog
          .where(
            (entry) =>
                entry.muscle == '胸部' &&
                entry.category == ExerciseCategory.strength &&
                entry.equipment == ExerciseEquipment.dumbbell,
          )
          .length;
      ExerciseCatalogEntry? selection;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    selection = await Navigator.of(context)
                        .push<ExerciseCatalogEntry>(
                          MaterialPageRoute(
                            builder: (_) => const ExerciseLibraryScreen(
                              initialMuscle: '胸部',
                              selectionMode: true,
                            ),
                          ),
                        );
                  },
                  child: const Text('打开动作库'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开动作库'));
      await tester.pumpAndSettle();
      expect(chestStrengthCount, greaterThan(12));
      expect(find.text('找到 $chestStrengthCount 个动作'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilterChip, '哑铃'));
      await tester.pumpAndSettle();
      expect(find.text('找到 $dumbbellChestStrengthCount 个动作'), findsOneWidget);
      expect(find.text('哑铃卧推'), findsOneWidget);
      expect(find.text('杠铃卧推'), findsNothing);

      final selectDumbbellBenchPress = find.byTooltip('选择 哑铃卧推');
      await tester.ensureVisible(selectDumbbellBenchPress);
      await tester.pumpAndSettle();
      await tester.tap(selectDumbbellBenchPress);
      await tester.pumpAndSettle();
      expect(selection?.slug, 'dumbbell_bench_press');
    },
  );

  testWidgets('replaces a plan exercise with the selected catalog entry', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: PlanScreen(plan: fallbackPlan(60)),
      ),
    );

    await tester.tap(find.byTooltip('调整器械推胸'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('替换动作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('浏览全部动作库  ›'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, '哑铃'));
    await tester.pumpAndSettle();
    final selectDumbbellBenchPress = find.byTooltip('选择 哑铃卧推');
    await tester.ensureVisible(selectDumbbellBenchPress);
    await tester.pumpAndSettle();
    await tester.tap(selectDumbbellBenchPress);
    await tester.pumpAndSettle();

    expect(find.text('器械推胸'), findsNothing);
    expect(find.text('哑铃卧推'), findsWidgets);
    expect(find.text('已换成 哑铃卧推'), findsOneWidget);
  });

  testWidgets(
    'matches localized Chinese and original English names with consistent detail title',
    (tester) async {
      final entry = catalogEntryForSlug(homeBodyweightCardioSlug)!;
      final displayName = exerciseDisplayNameForEntry(entry);
      expect(displayName, '前后踏步');
      expect(entry.name, isNot(displayName));

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: const ExerciseLibraryScreen(selectionMode: true),
        ),
      );
      await tester.pumpAndSettle();

      final listTitle = find.descendant(
        of: find.byType(SliverList),
        matching: find.text(displayName),
      );
      final rawEnglishListTitle = find.descendant(
        of: find.byType(SliverList),
        matching: find.text(entry.name),
      );

      // Search by localized Chinese name.
      await tester.enterText(find.byType(TextField), displayName);
      await tester.pumpAndSettle();
      expect(listTitle, findsOneWidget);
      expect(rawEnglishListTitle, findsNothing);
      expect(find.byTooltip('选择 $displayName'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Image && widget.semanticLabel == '$displayName动作封面',
        ),
        findsOneWidget,
      );

      // Search by original English name and expect the same Chinese title.
      await tester.enterText(find.byType(TextField), entry.name);
      await tester.pumpAndSettle();
      expect(listTitle, findsOneWidget);
      expect(rawEnglishListTitle, findsNothing);
      expect(find.byTooltip('选择 $displayName'), findsOneWidget);

      // Search by sourceId still matches the same localized entry.
      await tester.enterText(find.byType(TextField), entry.sourceId);
      await tester.pumpAndSettle();
      expect(listTitle, findsOneWidget);

      // Open detail screen and verify title and preview semantics stay consistent.
      await tester.ensureVisible(listTitle);
      await tester.pumpAndSettle();
      await tester.tap(listTitle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.widgetWithText(AppBar, displayName), findsOneWidget);
      expect(find.widgetWithText(AppBar, entry.name), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == '$displayName动作动画演示',
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'uses add copy without currentSlug and blocks cardio selection when excluded',
    (tester) async {
      final cardioEntry = catalogEntryForSlug(homeBodyweightCardioSlug)!;
      final cardioName = exerciseDisplayNameForEntry(cardioEntry);
      const blockedReason = '训练限制已排除有氧';
      final blockedLabel = '$cardioName不可添加：$blockedReason';
      ExerciseCatalogEntry? selection;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  FilledButton(
                    onPressed: () async {
                      selection = await Navigator.of(context)
                          .push<ExerciseCatalogEntry>(
                            MaterialPageRoute(
                              builder: (_) => const ExerciseLibraryScreen(
                                selectionMode: true,
                                excludeCardio: true,
                              ),
                            ),
                          );
                    },
                    child: const Text('新增动作'),
                  ),
                  FilledButton(
                    onPressed: () async {
                      selection = await Navigator.of(context)
                          .push<ExerciseCatalogEntry>(
                            MaterialPageRoute(
                              builder: (_) => const ExerciseLibraryScreen(
                                initialMuscle: '有氧',
                                selectionMode: true,
                                excludeCardio: true,
                                currentSlug: homeBodyweightCardioSlug,
                              ),
                            ),
                          );
                    },
                    child: const Text('替换有氧'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // Add mode with cardio excluded: cardio can still be inspected but not added.
      await tester.tap(find.text('新增动作'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), cardioName);
      await tester.pumpAndSettle();
      expect(find.byTooltip('选择 $cardioName'), findsNothing);
      expect(find.byIcon(Icons.block_rounded), findsOneWidget);
      expect(find.byTooltip(blockedLabel), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.label == blockedLabel,
        ),
        findsOneWidget,
      );

      final cardioTitle = find.descendant(
        of: find.byType(SliverList),
        matching: find.text(cardioName),
      );
      await tester.ensureVisible(cardioTitle);
      await tester.pumpAndSettle();
      await tester.tap(cardioTitle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.widgetWithText(AppBar, cardioName), findsOneWidget);
      final blockedButton = find.widgetWithText(FilledButton, blockedReason);
      expect(blockedButton, findsOneWidget);
      expect(tester.widget<FilledButton>(blockedButton).onPressed, isNull);
      expect(find.text('添加这个动作'), findsNothing);
      expect(find.text('换成这个动作'), findsNothing);

      await tester.tap(
        find.descendant(
          of: find.byType(ExerciseDetailScreen),
          matching: find.byType(BackButton),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(selection, isNull);

      // Strength entry in add mode shows add copy and returns the selection.
      await tester.enterText(find.byType(TextField), '哑铃卧推');
      await tester.pumpAndSettle();
      final strengthTitle = find.descendant(
        of: find.byType(SliverList),
        matching: find.text('哑铃卧推'),
      );
      await tester.ensureVisible(strengthTitle);
      await tester.pumpAndSettle();
      await tester.tap(strengthTitle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final addButton = find.widgetWithText(FilledButton, '添加这个动作');
      expect(addButton, findsOneWidget);
      expect(tester.widget<FilledButton>(addButton).onPressed, isNotNull);
      expect(find.text('换成这个动作'), findsNothing);

      await tester.tap(addButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(selection?.slug, 'dumbbell_bench_press');

      // Replace mode: conflicting default cardio filters are cleared so
      // selectable items appear immediately, while in-use cardio keeps current
      // status and strength search works without clearing chips manually.
      selection = null;
      await tester.tap(find.text('替换有氧'));
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '全部'))
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '全部类型'))
            .selected,
        isTrue,
      );
      expect(find.byIcon(Icons.add_circle_outline_rounded), findsWidgets);

      await tester.enterText(find.byType(TextField), cardioName);
      await tester.pumpAndSettle();
      expect(find.byTooltip('当前动作'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(find.byIcon(Icons.block_rounded), findsNothing);

      await tester.ensureVisible(cardioTitle);
      await tester.pumpAndSettle();
      await tester.tap(cardioTitle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final currentButton = find.widgetWithText(FilledButton, '当前正在使用');
      expect(currentButton, findsOneWidget);
      expect(tester.widget<FilledButton>(currentButton).onPressed, isNull);
      expect(find.text(blockedReason), findsNothing);

      await tester.tap(
        find.descendant(
          of: find.byType(ExerciseDetailScreen),
          matching: find.byType(BackButton),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '哑铃卧推');
      await tester.pumpAndSettle();
      await tester.ensureVisible(strengthTitle);
      await tester.pumpAndSettle();
      await tester.tap(strengthTitle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final replaceButton = find.widgetWithText(FilledButton, '换成这个动作');
      expect(replaceButton, findsOneWidget);
      expect(tester.widget<FilledButton>(replaceButton).onPressed, isNotNull);
      expect(find.text('添加这个动作'), findsNothing);

      await tester.tap(replaceButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(selection?.slug, 'dumbbell_bench_press');
    },
  );
  testWidgets('switching a built-in treadmill exercise opens cardio results', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: const ExerciseLibraryScreen(
          initialMuscle: '有氧',
          currentSlug: 'incline_treadmill_walk',
          selectionMode: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('找到 0 个动作'), findsNothing);
    await tester.enterText(find.byType(TextField), '前后踏步');
    await tester.pumpAndSettle();
    expect(find.byTooltip('选择 前后踏步'), findsOneWidget);
  });

  testWidgets(
    'replacing treadmill under excludeCardio clears conflicting cardio filters while blocking manual cardio picks',
    (tester) async {
      final cardioEntry = catalogEntryForSlug(homeBodyweightCardioSlug)!;
      final cardioName = exerciseDisplayNameForEntry(cardioEntry);
      const blockedReason = '训练限制已排除有氧';
      ExerciseCatalogEntry? selection;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async {
                    selection = await Navigator.of(context)
                        .push<ExerciseCatalogEntry>(
                          MaterialPageRoute(
                            builder: (_) => const ExerciseLibraryScreen(
                              initialMuscle: '有氧',
                              currentSlug: 'incline_treadmill_walk',
                              selectionMode: true,
                              excludeCardio: true,
                            ),
                          ),
                        );
                  },
                  child: const Text('替换跑步机'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('替换跑步机'));
      await tester.pumpAndSettle();

      // Default filters drop conflicting cardio muscle/category so initial
      // screen shows selectable options and strength search works immediately.
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '全部'))
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '全部类型'))
            .selected,
        isTrue,
      );
      expect(find.text('找到 0 个动作'), findsNothing);
      expect(find.byIcon(Icons.add_circle_outline_rounded), findsWidgets);

      await tester.enterText(find.byType(TextField), '哑铃卧推');
      await tester.pumpAndSettle();
      expect(find.byTooltip('选择 哑铃卧推'), findsOneWidget);

      // Clearing search and manually filtering to cardio muscle/category lets
      // users inspect demonstrations while strictly blocking selection.
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      final muscleCardioChip = find.widgetWithText(FilterChip, '有氧').first;
      await tester.ensureVisible(muscleCardioChip);
      await tester.pumpAndSettle();
      await tester.tap(muscleCardioChip);
      await tester.pumpAndSettle();

      expect(find.text('找到 0 个动作'), findsNothing);
      expect(find.byIcon(Icons.add_circle_outline_rounded), findsNothing);
      expect(find.byIcon(Icons.block_rounded), findsWidgets);

      await tester.enterText(find.byType(TextField), cardioName);
      await tester.pumpAndSettle();
      final cardioTitle = find.descendant(
        of: find.byType(SliverList),
        matching: find.text(cardioName),
      );
      await tester.ensureVisible(cardioTitle);
      await tester.pumpAndSettle();
      await tester.tap(cardioTitle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(AnimatedExercisePreview), findsOneWidget);
      final blockedButton = find.widgetWithText(FilledButton, blockedReason);
      expect(blockedButton, findsOneWidget);
      expect(tester.widget<FilledButton>(blockedButton).onPressed, isNull);

      await tester.tap(
        find.descendant(
          of: find.byType(ExerciseDetailScreen),
          matching: find.byType(BackButton),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(selection, isNull);

      // Manually filtering by cardio category also blocks all selection.
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      final allMusclesChip = find.widgetWithText(FilterChip, '全部');
      await tester.ensureVisible(allMusclesChip);
      await tester.pumpAndSettle();
      await tester.tap(allMusclesChip);
      await tester.pumpAndSettle();
      final categoryCardioChip = find.widgetWithText(FilterChip, '有氧').last;
      await tester.ensureVisible(categoryCardioChip);
      await tester.pumpAndSettle();
      await tester.tap(categoryCardioChip);
      await tester.pumpAndSettle();

      expect(find.text('找到 0 个动作'), findsNothing);
      expect(find.byIcon(Icons.add_circle_outline_rounded), findsNothing);
      expect(find.byIcon(Icons.block_rounded), findsWidgets);

      // Reset to all categories and confirm strength replacement returns entry.
      final allCategoriesChip = find.widgetWithText(FilterChip, '全部类型');
      await tester.ensureVisible(allCategoriesChip);
      await tester.pumpAndSettle();
      await tester.tap(allCategoriesChip);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '哑铃卧推');
      await tester.pumpAndSettle();
      final pickBench = find.byTooltip('选择 哑铃卧推');
      await tester.ensureVisible(pickBench);
      await tester.pumpAndSettle();
      await tester.tap(pickBench);
      await tester.pumpAndSettle();
      expect(selection?.slug, 'dumbbell_bench_press');
    },
  );

  testWidgets(
    'preserves strength same-muscle and explicit category defaults under excludeCardio without allowing cardio picks',
    (tester) async {
      const blockedReason = '训练限制已排除有氧';
      final chestStrengthCount = exerciseCatalog
          .where(
            (entry) =>
                entry.muscle == '胸部' &&
                entry.category == ExerciseCategory.strength,
          )
          .length;

      // Strength same-muscle replacement keeps muscle and strength category.
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: const ExerciseLibraryScreen(
            initialMuscle: '胸部',
            currentSlug: 'machine_chest_press',
            selectionMode: true,
            excludeCardio: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '胸部'))
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<FilterChip>(
              find.widgetWithText(FilterChip, ExerciseCategory.strength.label),
            )
            .selected,
        isTrue,
      );
      expect(find.text('找到 $chestStrengthCount 个动作'), findsOneWidget);

      // Explicit initialCategory is respected while still blocking cardio picks.
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('explicit_cardio_category_app'),
          theme: AppTheme.light,
          home: const ExerciseLibraryScreen(
            initialMuscle: '有氧',
            initialCategory: ExerciseCategory.cardio,
            currentSlug: 'incline_treadmill_walk',
            selectionMode: true,
            excludeCardio: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '有氧').first)
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, '有氧').last)
            .selected,
        isTrue,
      );
      expect(find.text('找到 0 个动作'), findsNothing);
      expect(find.byIcon(Icons.add_circle_outline_rounded), findsNothing);
      expect(find.byIcon(Icons.block_rounded), findsWidgets);

      final cardioEntry = catalogEntryForSlug(homeBodyweightCardioSlug)!;
      final cardioName = exerciseDisplayNameForEntry(cardioEntry);
      await tester.enterText(find.byType(TextField), cardioName);
      await tester.pumpAndSettle();
      final cardioTitle = find.descendant(
        of: find.byType(SliverList),
        matching: find.text(cardioName),
      );
      await tester.ensureVisible(cardioTitle);
      await tester.pumpAndSettle();
      await tester.tap(cardioTitle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.byType(AnimatedExercisePreview), findsOneWidget);
      final blockedButton = find.widgetWithText(FilledButton, blockedReason);
      expect(blockedButton, findsOneWidget);
      expect(tester.widget<FilledButton>(blockedButton).onPressed, isNull);
    },
  );
}
