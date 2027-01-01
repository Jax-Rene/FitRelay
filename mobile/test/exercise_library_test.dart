import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/services/cdn_media.dart';
import 'package:suilian_ai/services/local_planner.dart';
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
    for (final entry in exerciseCatalog) {
      for (final image in entry.images) {
        try {
          if (!isCdnExerciseAsset(image)) {
            failures.add('$image 未走 CDN 路径规则');
            continue;
          }
          final url = resolveCdnAssetUrl(image);
          if (!url.startsWith(
            'https://cdn.jaxrene.dev/fitrelay/assets/exercise_library/',
          )) {
            failures.add('$image CDN URL 异常: $url');
            continue;
          }
          final bytes = File(image).readAsBytesSync();
          if (bytes.lengthInBytes < 512) failures.add('$image 内容为空');
        } on Object catch (error) {
          failures.add('$image: $error');
        }
      }
    }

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

  test(
    'maps curated running, cycling, and plank display names without classifying ex_air_bike as cardio',
    () {
      const expectedNames = <String, String>{
        'ex_run': '原地跑步',
        'ex_run_equipment': '跑步机跑步',
        'ex_short_stride_run': '小步跑',
        'ex_cycle_cross_trainer': '交叉训练单车',
        'ex_hands_bike': '手摇单车',
        'ex_weighted_front_plank': '负重平板支撑',
        'ex_bodyweight_incline_side_plank': '上斜侧平板支撑',
        'ex_stationary_bike_run_v_3': '固定单车有氧',
        'ex_stationary_bike_walk': '固定单车慢骑',
      };

      for (final pair in expectedNames.entries) {
        final entry = catalogEntryForSlug(pair.key)!;
        expect(exerciseDisplayNameForEntry(entry), pair.value);
        expect(exerciseDisplayName(pair.key), pair.value);
        expect(hasChineseDisplayName(entry), isTrue);
        expect(buildExerciseFromCatalog(entry).name, pair.value);
      }

      // Curated slugs must not be added to no-equipment home-only allowlist.
      for (final slug in const [
        'ex_run',
        'ex_run_equipment',
        'ex_short_stride_run',
        'ex_cycle_cross_trainer',
        'ex_hands_bike',
        'ex_weighted_front_plank',
        'ex_bodyweight_incline_side_plank',
      ]) {
        expect(isHomeBodyweightExerciseSlug(slug), isFalse);
      }

      final bike = catalogEntryForSlug('ex_stationary_bike_run_v_3')!;
      expect(isRunningCatalogEntry(bike), isFalse);
      expect(isRunningExercise(buildExerciseFromCatalog(bike)), isFalse);
      expect(
        isRunningExercise(
          buildExerciseFromCatalog(bike).copyWith(name: bike.name),
        ),
        isFalse,
      );
      expect(
        hasPlannerNameBonus(catalogEntryForSlug('ex_run_equipment')!),
        isFalse,
      );
      expect(hasPlannerNameBonus(bike), isTrue);
      expect(riskTagsForEntry(bike), contains('knee_stress'));
      // Running risk tags remain unchanged.
      expect(riskTagsForSlug('ex_run'), contains('knee_stress'));
      expect(riskTagsForSlug('ex_run_equipment'), contains('knee_stress'));
      expect(riskTagsForSlug('ex_short_stride_run'), contains('knee_stress'));

      // ex_air_bike is an ab crunch, not cardio or cycling.
      final airBike = catalogEntryForSlug('ex_air_bike')!;
      expect(isCardioExercise('ex_air_bike'), isFalse);
      for (final query in const ['骑行', '自行车', '动感单车', '单车', 'cycling']) {
        expect(matchesExerciseSearchQuery(airBike, query), isFalse);
      }
    },
  );

  testWidgets(
    'finds running, cycling, and plank movements by Chinese and English aliases while excluding ex_air_bike',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final airBike = catalogEntryForSlug('ex_air_bike')!;
      final airBikeLabel = exerciseDisplayNameForEntry(airBike);

      await tester.pumpWidget(
        MaterialApp(theme: AppTheme.light, home: const ExerciseLibraryScreen()),
      );
      await tester.pumpAndSettle();

      Finder listItem(String text) => find.descendant(
        of: find.byType(SliverList),
        matching: find.text(text),
      );

      Future<void> search(String query) async {
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
      }

      // Running queries return actual running movements, not only incline walk.
      await search('跑步');
      expect(find.text('找到 1 个动作'), findsNothing);
      expect(listItem('原地跑步'), findsOneWidget);
      expect(listItem('跑步机跑步'), findsOneWidget);
      expect(listItem('小步跑'), findsOneWidget);
      expect(listItem('跑步机坡度快走'), findsOneWidget);

      await search('慢跑');
      expect(listItem('原地跑步'), findsOneWidget);
      expect(listItem('跑步机跑步'), findsOneWidget);
      expect(listItem('小步跑'), findsOneWidget);
      expect(listItem('跑步机坡度快走'), findsNothing);

      await search('跑步机');
      expect(listItem('跑步机跑步'), findsOneWidget);
      expect(listItem('跑步机坡度快走'), findsOneWidget);
      expect(listItem('原地跑步'), findsNothing);

      await search('RUNNING');
      expect(listItem('原地跑步'), findsOneWidget);
      expect(listItem('跑步机跑步'), findsOneWidget);
      expect(listItem('小步跑'), findsOneWidget);

      // Cycling queries return stationary/cross/hand bikes and exclude ex_air_bike.
      await search('骑行');
      expect(listItem('固定单车有氧'), findsOneWidget);
      expect(listItem('固定单车慢骑'), findsOneWidget);
      expect(listItem('交叉训练单车'), findsOneWidget);
      expect(listItem('手摇单车'), findsOneWidget);
      expect(listItem(airBikeLabel), findsNothing);
      expect(listItem(airBike.name), findsNothing);

      await search('自行车');
      expect(listItem('固定单车有氧'), findsOneWidget);
      expect(listItem('固定单车慢骑'), findsOneWidget);
      expect(listItem('交叉训练单车'), findsOneWidget);
      expect(listItem(airBikeLabel), findsNothing);

      await search('动感单车');
      expect(listItem('固定单车有氧'), findsOneWidget);
      expect(listItem('固定单车慢骑'), findsOneWidget);
      expect(listItem(airBikeLabel), findsNothing);

      await search('单车');
      expect(listItem('固定单车有氧'), findsOneWidget);
      expect(listItem('固定单车慢骑'), findsOneWidget);
      expect(listItem('交叉训练单车'), findsOneWidget);
      expect(listItem('手摇单车'), findsOneWidget);
      expect(listItem(airBikeLabel), findsNothing);

      await search('cycling');
      expect(listItem('固定单车有氧'), findsOneWidget);
      expect(listItem('固定单车慢骑'), findsOneWidget);
      expect(listItem('交叉训练单车'), findsOneWidget);
      expect(listItem('手摇单车'), findsOneWidget);
      expect(listItem(airBikeLabel), findsNothing);

      // Plank query returns curated plank movements.
      await search('平板');
      expect(listItem('负重平板支撑'), findsOneWidget);
      expect(listItem('上斜侧平板支撑'), findsOneWidget);
    },
  );

  testWidgets(
    'picker mode shares curated alias search for running, cycling, and plank selection',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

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
                              selectionMode: true,
                            ),
                          ),
                        );
                  },
                  child: const Text('打开选择器'),
                ),
              ),
            ),
          ),
        ),
      );

      Future<void> pickByQuery(String query, String displayName) async {
        selection = null;
        await tester.tap(find.text('打开选择器'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
        final pickButton = find.byTooltip('选择 $displayName');
        await tester.ensureVisible(pickButton);
        await tester.pumpAndSettle();
        await tester.tap(pickButton);
        await tester.pumpAndSettle();
      }

      await pickByQuery('跑步', '跑步机跑步');
      expect(selection?.slug, 'ex_run_equipment');

      await pickByQuery('骑行', '交叉训练单车');
      expect(selection?.slug, 'ex_cycle_cross_trainer');

      await pickByQuery('平板', '负重平板支撑');
      expect(selection?.slug, 'ex_weighted_front_plank');
    },
  );

  test(
    'classifies cardio machines under cardio libraryEquipment while keeping ex_run bodyweight',
    () {
      final run = catalogEntryForSlug('ex_run')!;
      expect(run.equipment, ExerciseEquipment.bodyweight);
      expect(run.libraryEquipment, ExerciseEquipment.bodyweight);
      expect(matchesExerciseSearchQuery(run, '自重'), isTrue);
      expect(matchesExerciseSearchQuery(run, '有氧器械'), isFalse);

      final treadmill = catalogEntryForSlug('ex_run_equipment')!;
      expect(treadmill.equipment, ExerciseEquipment.bodyweight);
      expect(treadmill.libraryEquipment, ExerciseEquipment.cardio);

      for (final slug in const [
        'ex_run_equipment',
        'ex_cycle_cross_trainer',
        'ex_stationary_bike_walk',
        'ex_walk_elliptical_cross_trainer',
        'ex_walking_on_incline_treadmill',
      ]) {
        final entry = catalogEntryForSlug(slug)!;
        expect(entry.libraryEquipment, ExerciseEquipment.cardio);
        expect(entry.libraryEquipment, isNot(ExerciseEquipment.bodyweight));
        expect(matchesExerciseSearchQuery(entry, '有氧器械'), isTrue);
        expect(matchesExerciseSearchQuery(entry, '自重'), isFalse);
      }
    },
  );

  testWidgets(
    'filters treadmill running under cardio equipment while keeping ex_run bodyweight',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(theme: AppTheme.light, home: const ExerciseLibraryScreen()),
      );
      await tester.pumpAndSettle();

      Finder listItem(String text) => find.descendant(
        of: find.byType(SliverList),
        matching: find.text(text),
      );

      await tester.enterText(find.byType(TextField), '跑步');
      await tester.pumpAndSettle();

      final bodyweightChip = find.widgetWithText(FilterChip, '自重');
      await tester.ensureVisible(bodyweightChip);
      await tester.pumpAndSettle();
      await tester.tap(bodyweightChip);
      await tester.pumpAndSettle();

      expect(listItem('原地跑步'), findsOneWidget);
      expect(listItem('跑步机跑步'), findsNothing);

      final cardioEquipChip = find.widgetWithText(FilterChip, '有氧器械');
      await tester.ensureVisible(cardioEquipChip);
      await tester.pumpAndSettle();
      await tester.tap(cardioEquipChip);
      await tester.pumpAndSettle();

      expect(listItem('跑步机跑步'), findsOneWidget);
      expect(listItem('跑步机坡度快走'), findsOneWidget);
      expect(listItem('原地跑步'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(SliverList),
          matching: find.textContaining('有氧器械 · '),
        ),
        findsWidgets,
      );
      expect(
        find.descendant(
          of: find.byType(SliverList),
          matching: find.textContaining('自重 · '),
        ),
        findsNothing,
      );
    },
  );
  testWidgets(
    'translated running and cycling respect cardio exclusion in the picker',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: const ExerciseLibraryScreen(
            selectionMode: true,
            excludeCardio: true,
          ),
        ),
      );
      await t.pumpAndSettle();
      for (final slug in const [
        'ex_run',
        'ex_run_equipment',
        'ex_short_stride_run',
        'ex_stationary_bike_run_v_3',
        'ex_stationary_bike_walk',
        'ex_cycle_cross_trainer',
        'ex_hands_bike',
      ]) {
        final e = catalogEntryForSlug(slug)!;
        expect(isCardioExercise(slug), isTrue, reason: slug);
        expect(isCardioCatalogEntry(e), isTrue, reason: slug);
        await t.enterText(find.byType(TextField), e.sourceId);
        await t.pumpAndSettle();
        final name = exerciseDisplayNameForEntry(e);
        expect(find.byTooltip('选择 $name'), findsNothing);
        expect(
          find.byTooltip('$name不可添加：训练限制已排除有氧'),
          findsOneWidget,
          reason: slug,
        );
      }
    },
  );
}
