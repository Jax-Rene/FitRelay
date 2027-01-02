import 'package:flutter/material.dart';
import 'package:suilian_ai/widgets/start_training_button.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/home/main_tab_shell.dart';
import 'package:suilian_ai/features/home/today_plan.dart';
import 'package:suilian_ai/features/home/training_cover.dart';
import 'package:suilian_ai/features/home/training_gallery.dart';
import 'package:suilian_ai/features/home/workout_controls.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/atlas_tile.dart';
import 'package:suilian_ai/widgets/coach_companion.dart';

const _pull = TodayDraft(TodayOptions(text: '今天练背和二头'));

WorkoutPlanningContext _context({
  UserProfile? profile,
  int? daysSince,
  Set<String> disliked = const {},
  Set<String> frequent = const {},
  Map<String, ExerciseTrainingPreset> presets = const {},
}) => WorkoutPlanningContext(
  profile: profile ?? UserProfile(),
  parsedCheckIn: const TodayOptions().checkIn,
  daysSinceLastWorkout: daysSince,
  memories: const [],
  capabilities: const {},
  muscleStates: const [],
  exercisePresets: presets,
  frequentSlugs: frequent,
  dislikedSlugs: disliked,
);

Finder _key(String name) => find.byKey(ValueKey(name));
WorkoutPlan _shown(WidgetTester tester) =>
    tester.widget<TrainingGallery>(find.byType(TrainingGallery)).plan;
TrainingCover _cover(WidgetTester tester) =>
    tester.widget<TrainingCover>(find.byType(TrainingCover));

Future<FitRelayStore> _home(
  WidgetTester tester, {
  Size size = const Size(411, 840),
  double scale = 1,
  bool reduce = false,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  final store = FitRelayStore();
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          disableAnimations: reduce,
        ),
        child: child!,
      ),
      home: HomeScreen(
        date: DateTime(2027, 1, 1, 14),
        store: store,
        autoCheckUpdate: false,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return store;
}

Future<void> _choosePull(WidgetTester tester) async {
  await tester.tap(_key('home_adjust'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('背部与二头'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text('应用调整'));
  await tester.tap(find.text('应用调整'));
  await tester.pumpAndSettle();
  expect(_shown(tester).totalSets, 13);
}

Future<void> _swapFirst(WidgetTester tester) async {
  await tester.tap(_key('home_exercise_0'));
  await tester.pumpAndSettle();
  expect(find.text('换成器械高位划船'), findsOneWidget);
  await tester.tap(_key('home_swap_button'));
  await tester.pumpAndSettle();
}

Future<TestGesture> _ruler(WidgetTester tester) async {
  final scale = _key('home_time_scale');
  final rect = tester.getRect(scale);
  final pointer = await tester.startGesture(
    rect.centerLeft + const Offset(6, 0),
  );
  await pointer.moveBy(Offset(rect.width * 15 / 23, 0));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return pointer;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
  });
  tearDown(() => ActiveWorkoutCoordinator.instance.resetForTest());

  testWidgets(
    'saved today plan shows on start button, cancels cleanly, and leaves courses intact',
    (tester) async {
      final store = FitRelayStore();
      final today = DateTime(2027, 1, 1, 14);
      final plan = fallbackPlan(40);
      await store.saveCoursePack(
        buildStarterCoursePacks().first.copyWith(id: 'mine', isBuiltIn: false),
      );
      await store.saveTodayCachedPlan(plan, now: today);
      await _home(tester);
      expect(find.text('继续今日计划'), findsOneWidget);
      expect(find.text(plan.title), findsOneWidget);
      final cancel = _key('cancel_today_plan_button');
      expect(cancel, findsOneWidget);
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      await tester.tap(find.text('保留计划'));
      await tester.pumpAndSettle();
      expect(await store.loadTodayCachedPlan(now: today), isNotNull);
      expect(find.text('继续今日计划'), findsOneWidget);
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      await tester.tap(_key('confirm_cancel_today_plan'));
      await tester.pumpAndSettle();
      expect(cancel, findsNothing);
      expect(find.text('继续今日计划'), findsNothing);
      expect(find.text('开始训练'), findsOneWidget);
      expect(await store.loadTodayCachedPlan(now: today), isNull);
      expect((await store.loadCoursePacks()).single.id, 'mine');
      expect(_key('home_direct_start').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'a changed, expired or previous-account plan cannot be cancelled',
    () async {
      final store = FitRelayStore();
      final today = DateTime(2027, 1, 1, 10);
      final prefs = await SharedPreferences.getInstance();
      await AccountPreferences.activateForLogin(
        prefs,
        origin: 'https://api.test',
        apiKey: 'first',
      );
      final plan = fallbackPlan(40);
      await store.saveTodayCachedPlan(plan, now: today);
      final saved = (await store.loadTodayCachedPlan(now: today))!;
      expect(
        await store.cancelTodayPlan(
          saved,
          now: today.add(const Duration(days: 1)),
        ),
        isFalse,
      );
      await store.saveTodayCachedPlan(plan.copyWith(title: '新版'), now: today);
      expect(await store.cancelTodayPlan(saved, now: today), isFalse);
      expect((await store.loadTodayCachedPlan(now: today))!.title, '新版');
      final cancel = store.cancelTodayPlan(saved, now: today);
      await AccountPreferences.activateForLogin(
        prefs,
        origin: 'https://api.test',
        apiKey: 'second',
      );
      await store.saveTodayCachedPlan(plan, now: today);
      expect(await cancel, isFalse);
      expect(await store.loadTodayCachedPlan(now: today), isNotNull);
    },
  );

  test(
    'the same pull session is rebalanced, never duplicated or over budget',
    () {
      final context = _context();
      for (final minutes in [
        10,
        15,
        20,
        25,
        30,
        35,
        40,
        45,
        50,
        60,
        75,
        90,
        180,
      ]) {
        final plan = TodayPreview(context, _pull.retime(minutes)).plan!;
        expect(plan.estimatedMinutes, lessThanOrEqualTo(minutes));
        expect(plan.sessionMaxMinutes, minutes);
        expect(
          plan.exercises.map((e) => exerciseSourceId(e.slug)).toSet(),
          hasLength(plan.exercises.length),
        );
        expect(plan.exercises.every((e) => e.sets > 0 && !e.isCardio), isTrue);
      }
      expect(TodayPreview(context, _pull).plan!.totalSets, 13);
      final short = TodayPreview(context, _pull.retime(25)).plan!;
      expect(short.totalSets, 8);
      expect(short.exercises, hasLength(3));
      expect(
        TodayPreview(_context(daysSince: 9), _pull).plan!.totalSets,
        lessThan(13),
      );
      expect(
        TodayPreview(
          context,
          _pull.adjust(_pull.options.edit(energy: 2)),
        ).plan!.totalSets,
        lessThan(13),
      );
    },
  );

  test('replacement follows the same muscle and uses only its own load', () {
    final context = _context(
      presets: {
        'lat_pulldown': const ExerciseTrainingPreset(
          exerciseSlug: 'lat_pulldown',
          loadKg: 45,
          updatedAtMs: 1,
        ),
        'ex_lever_high_row': const ExerciseTrainingPreset(
          exerciseSlug: 'ex_lever_high_row',
          loadKg: 15,
          sets: 2,
          updatedAtMs: 1,
        ),
      },
    );
    final preview = TodayPreview(context, _pull);
    final original = preview.plan!.exercises.first;
    final suggestion = preview.replacement(0)!;
    expect(original.loadKg, 45);
    expect(suggestion.slug, 'ex_lever_high_row');
    expect(suggestion.primaryMuscle, original.primaryMuscle);
    expect(suggestion.loadKg, 15);
    expect(suggestion.sets, original.sets);
    expect(suggestion.restSeconds, original.restSeconds);
    final changed = _pull.replace(original.slug, suggestion.slug);
    expect(
      TodayPreview(context, changed.retime(25)).plan!.exercises.first.slug,
      suggestion.slug,
    );
    final revised = TodayPreview(
      _context(disliked: {suggestion.slug}),
      changed,
    );
    expect(revised.plan!.exercises.first.slug, original.slug);
    expect(revised.replacement(0)!.slug, isNot(suggestion.slug));
    expect(
      exerciseSourceId('lat_pulldown'),
      exerciseSourceId('ex_cable_lat_pulldown_full_range_of_motion'),
    );
    expect(exerciseDisplayName('ex_cable_pushdown_straight_arm_v_2'), '绳索直臂下压');
  });

  test(
    'returning favorites cannot duplicate an alias or override restrictions',
    () {
      final ctx = _context(
        frequent: {'ex_cable_lat_pulldown_full_range_of_motion'},
      );
      final plan = TodayPreview(ctx, _pull).plan!;
      expect(
        plan.exercises.map((e) => exerciseSourceId(e.slug)).toSet(),
        hasLength(plan.exercises.length),
      );
      final home = _context(profile: UserProfile(defaultEnvironment: '居家训练'));
      final preview = TodayPreview(home, _pull);
      for (final (index, item) in preview.plan!.exercises.indexed) {
        expect(isHomeBodyweightExerciseSlug(item.slug), isTrue);
        final alternative = preview.replacement(index);
        if (alternative != null) {
          expect(isHomeBodyweightExerciseSlug(alternative.slug), isTrue);
        }
      }
      final avoid = TodayPreview(
        _context(),
        const TodayDraft(TodayOptions(minutes: 60, avoid: {'legs', 'cardio'})),
      );
      expect(
        avoid.plan!.exercises.where(
          (e) => e.isCardio || e.primaryMuscle == '腿部',
        ),
        isEmpty,
      );
      expect(
        TodayPreview(
          _context(),
          const TodayDraft(TodayOptions(text: '今天胸痛')),
        ).plan,
        isNull,
      );
    },
  );

  test('timed core replacements preserve the training style and duration', () {
    final preview = TodayPreview(
      _context(),
      const TodayDraft(TodayOptions(text: '练普拉提深层核心')),
    );
    final item = preview.plan!.exercises.first;
    final next = preview.replacement(0)!;
    expect(preview.plan!.trainingStyle, TrainingStyle.matPilates);
    expect(next.slug, isNot(item.slug));
    expect(next.isTimed, isTrue);
    expect(next.targetDurationSeconds, item.targetDurationSeconds);
    expect(next.sets, item.sets);
    expect(next.loadKg, 0);
  });

  test(
    'shortening a saved plan does not rewrite the original or its loads',
    () {
      final context = _context();
      final saved = TodayPreview(context, _pull).plan!;
      const draft = TodayDraft(TodayOptions(), useSaved: true);
      final shortened = TodayPreview(
        context,
        draft.retime(20),
        saved: saved,
      ).plan!;
      expect(shortened.id, saved.id);
      expect(shortened.sessionMaxMinutes, 20);
      expect(shortened.estimatedMinutes, lessThanOrEqualTo(20));
      expect(shortened.exercises.first.slug, saved.exercises.first.slug);
      expect(shortened.exercises.first.loadKg, saved.exercises.first.loadKg);
      expect(TodayPreview(context, draft, saved: saved).plan, same(saved));
      expect(saved.totalSets, 13);
    },
  );

  test(
    'cached routines keep risk filters and repeated lifts have independent replacements',
    () {
      final context = _context();
      final pull = TodayPreview(context, _pull).plan!;
      final row = pull.exercises[1];
      final saved = pull.copyWith(
        sessionBlockedRiskTags: ['knee_stress'],
        sessionAvoidRunning: true,
        exercises: [
          row,
          row.copyWith(itemId: 'second-row'),
        ],
      );
      const draft = TodayDraft(TodayOptions(), useSaved: true);
      final original = TodayPreview(context, draft, saved: saved);
      final replacement = original.replacement(1)!;
      final swapped = TodayPreview(
        context,
        draft.replace(original.slotKey(1), replacement.slug),
        saved: saved,
      ).plan!;
      expect(swapped.exercises.first.slug, row.slug);
      expect(swapped.exercises.last.slug, replacement.slug);
      expect(swapped.exercises.last.itemId, 'second-row');
      final changed = TodayPreview(
        context,
        draft.adjust(draft.options.edit(energy: 2)),
        saved: saved,
      ).plan!;
      expect(changed.sessionBlockedRiskTags, contains('knee_stress'));
      expect(changed.sessionAvoidRunning, isTrue);
      expect(
        changed.exercises.any(
          (e) => riskTagsForSlug(e.slug).contains('knee_stress'),
        ),
        isFalse,
      );
    },
  );

  testWidgets('a tap starts once, slides and cancelled taps do not', (
    tester,
  ) async {
    var starts = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: StartTrainingButton(
                key: const ValueKey('home_direct_start'),
                onStart: () => starts++,
              ),
            ),
          ),
        ),
      ),
    );
    final track = _key('home_direct_start');
    final finger = await tester.startGesture(tester.getCenter(track));
    await finger.moveBy(const Offset(42, 0));
    await finger.up();
    await tester.pumpAndSettle();
    expect(starts, 0);
    await tester.tap(track);
    await tester.pumpAndSettle();
    expect(starts, 1);
    await tester.pump(const Duration(milliseconds: 520));
  });

  testWidgets('Kimo greets once in an empty chat and responds to another tap', (
    tester,
  ) async {
    await _home(tester);
    await tester.tap(_key('home_kimo_avatar'));
    await tester.pumpAndSettle();
    final greeting = find.bySemanticsLabel('和 Kimo 打招呼');
    expect(greeting, findsOneWidget);
    await tester.tap(greeting);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 480));
    final frame = tester.widget<AtlasTile>(
      find.descendant(of: greeting, matching: find.byType(AtlasTile)),
    );
    expect(frame.index, inInclusiveRange(1, 36));
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(_key('home_kimo_avatar'), findsOneWidget);
  });

  testWidgets(
    'Kimo never drags, exercise menus preview a swap and support undo',
    (tester) async {
      await _home(tester);
      await _choosePull(tester);
      final before = _shown(tester);
      await tester.drag(_key('home_kimo_avatar'), const Offset(100, 8));
      await tester.pumpAndSettle();
      expect(find.byType(Draggable<String>), findsNothing);
      expect(_shown(tester), same(before));
      await tester.tap(_key('home_exercise_0'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(_shown(tester), same(before));
      await _swapFirst(tester);
      expect(_shown(tester).exercises.first.slug, 'ex_lever_high_row');
      expect(_shown(tester).totalSets, 13);
      final time = await _ruler(tester);
      expect(_cover(tester).scrubbing, isTrue);
      expect(_cover(tester).minutes, 25);
      expect(_shown(tester).totalSets, 8);
      await time.up();
      await tester.pumpAndSettle();
      expect(_cover(tester).scrubbing, isFalse);
      expect(_shown(tester).exercises.first.slug, 'ex_lever_high_row');
      await tester.tap(find.byTooltip('撤销上次修改'));
      await tester.pumpAndSettle();
      expect(_shown(tester).totalSets, 13);
      expect(_shown(tester).exercises.first.slug, 'ex_lever_high_row');
      await tester.tap(find.byTooltip('撤销上次修改'));
      await tester.pumpAndSettle();
      expect(_shown(tester).exercises.first.slug, before.exercises.first.slug);
      final abort = await _ruler(tester);
      await abort.cancel();
      await tester.pumpAndSettle();
      expect(_cover(tester).minutes, 40);
    },
  );

  testWidgets(
    'a slide never starts a workout, tapping starts exactly the displayed plan',
    (tester) async {
      final store = await _home(tester);
      await _choosePull(tester);
      await _swapFirst(tester);
      final time = await _ruler(tester);
      await time.up();
      await tester.pumpAndSettle();
      final plan = _shown(tester);
      final track = tester.getRect(_key('home_direct_start'));
      final start = track.centerLeft + const Offset(28, 0);
      final short = await tester.startGesture(start);
      await short.moveBy(Offset(track.width * .32, 0));
      await tester.pump();
      expect(find.text('开始训练'), findsOneWidget);
      await short.up();
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(await store.loadLastIntent(), isNull);
      expect(find.text('开始训练'), findsOneWidget);
      final aborted = await tester.startGesture(start);
      await aborted.moveTo(track.centerRight - const Offset(28, 0));
      await tester.pump();
      await aborted.cancel();
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(await store.loadLastIntent(), isNull);
      final full = await tester.startGesture(start);
      await full.moveTo(track.centerRight - const Offset(28, 0));
      await tester.pump();
      expect(find.text('松手开练'), findsNothing);
      expect(find.byType(WorkoutScreen), findsNothing);
      await full.up();
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);
      await tester.tap(_key('home_direct_start'));
      await tester.pumpAndSettle();
      final workout = tester.widget<WorkoutScreen>(find.byType(WorkoutScreen));
      expect(workout.plan, same(plan));
      expect(workout.plan.totalSets, 8);
      expect((await store.loadLastIntent())?.availableMinutes, 25);
      await tester.tap(_key('complete_set_button'));
      await tester.pumpAndSettle();
      expect(_key('rest_collapse_button'), findsOneWidget);
      await tester.tap(_key('rest_collapse_button'));
      await tester.pumpAndSettle();
      expect(_key('workout_minimize_button'), findsOneWidget);
    },
  );

  testWidgets(
    'a tap opens movement details and a one-handed swap also works in list view',
    (tester) async {
      await _home(tester, reduce: true);
      await _choosePull(tester);
      await tester.drag(_key('home_exercise_gallery'), const Offset(-180, 0));
      await tester.pumpAndSettle();
      expect(_key('home_exercise_2').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('切换列表'));
      await tester.pumpAndSettle();
      expect(_key('home_exercise_list'), findsOneWidget);
      await tester.tap(_key('home_exercise_1'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(_key('home_swap_button'));
      await tester.tap(_key('home_swap_button'));
      await tester.pumpAndSettle();
      expect(_shown(tester).exercises[1].slug, 'ex_cable_seated_row');
      await tester.tap(find.byTooltip('切换卡片'));
      await tester.pumpAndSettle();
      expect(_key('home_exercise_gallery'), findsOneWidget);
      expect(_shown(tester).exercises[1].slug, 'ex_cable_seated_row');
    },
  );

  testWidgets(
    'poster doses clear the handle inside the tab shell at 320 × 640',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      tester.view.padding = const FakeViewPadding(top: 36, bottom: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 36, bottom: 24);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      final store = FitRelayStore();
      final api = ApiClient(
        baseUrl: 'https://offline.fitrelay.test',
        store: store,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: MainTabShell(
            onLogout: () async {},
            store: store,
            apiClient: api,
            updateService: UpdateService(baseUrl: api.baseUrl),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _choosePull(tester);
      for (var i = 0; i < 2; i++) {
        final poster = _key('home_exercise_$i');
        final dose = find.descendant(
          of: poster,
          matching: find.text(_shown(tester).exercises[i].dose),
        );
        expect(
          tester.getBottomLeft(poster).dy,
          lessThan(tester.getTopLeft(_key('home_direct_start')).dy),
        );
        expect(dose.hitTestable(), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'small screen and large type retain usable controls and accessible changes',
    (tester) async {
      await _home(tester, size: const Size(320, 620), scale: 1.8);
      expect(_key('home_exercise_list'), findsOneWidget);
      await tester.tap(find.byTooltip('切换卡片'));
      await tester.pumpAndSettle();
      expect(_key('home_exercise_gallery'), findsOneWidget);
      expect(_key('home_direct_start').hitTestable(), findsOneWidget);
      final semantics = tester
          .widget<Semantics>(
            find.descendant(
              of: find.byType(MinuteRuler),
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.label == '训练时长',
              ),
            ),
          )
          .properties;
      expect(semantics.increasedValue, '45 分钟');
      expect(semantics.decreasedValue, '35 分钟');
      semantics.onIncrease!();
      await tester.pumpAndSettle();
      expect(_cover(tester).minutes, 45);
      await tester.tap(_key('home_adjust'));
      await tester.pumpAndSettle();
      expect(find.text('45 分钟'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Kimo waves, blinks at idle and remains still for reduced motion or a hidden tab',
    (tester) async {
      Widget host({
        bool reduced = false,
        bool visible = true,
        int reaction = 0,
      }) => MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: TickerMode(
            enabled: visible,
            child: Center(child: CoachCompanionAvatar(triggerKey: reaction)),
          ),
        ),
      );
      int frame() => tester.widget<AtlasTile>(find.byType(AtlasTile)).index;
      await tester.pumpWidget(host());
      expect(frame(), 0);
      await tester.pump(const Duration(milliseconds: 530));
      expect(frame(), inInclusiveRange(1, 36));
      await tester.pump(const Duration(milliseconds: 1100));
      expect(frame(), 0);
      // The first idle breath includes a nod and blink without user input.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 740));
      expect(frame(), inInclusiveRange(1, 5));
      final breath = tester.widget<Transform>(_key('kimo_breath'));
      expect(breath.transform.getTranslation().y, lessThan(-1));
      await tester.pump(const Duration(milliseconds: 1010));
      expect(frame(), 38);
      await tester.pump(const Duration(milliseconds: 190));
      expect(frame(), 0);
      await tester.pumpWidget(host(reaction: 1));
      await tester.pump(const Duration(milliseconds: 450));
      expect(frame(), isNonZero);
      await tester.pumpWidget(host(reduced: true));
      await tester.pump(const Duration(seconds: 6));
      expect(frame(), 0);
      await tester.pumpWidget(host(visible: false, reaction: 2));
      await tester.pump(const Duration(milliseconds: 550));
      expect(frame(), 0);
    },
  );
}
