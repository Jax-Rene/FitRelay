import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/course_packs/course_packs_screen.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/features/home/home_screen.dart';
import 'package:suilian_ai/features/home/main_tab_shell.dart';
import 'package:suilian_ai/features/home/training_cover.dart';
import 'package:suilian_ai/features/home/training_gallery.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/adaptive_layout.dart';
import 'package:suilian_ai/widgets/adjustment_physics.dart';
import 'package:suilian_ai/widgets/editorial_widgets.dart';
import 'package:suilian_ai/widgets/exercise_cover.dart';

Finder _find(String value) => find.byKey(ValueKey(value));

Widget _window(
  Widget page, {
  Rect? seam,
  double scale = 1,
  bool fold = false,
  bool flat = false,
}) => MaterialApp(
  theme: AppTheme.light,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      displayFeatures: [
        if (seam != null)
          ui.DisplayFeature(
            bounds: seam,
            type: fold
                ? ui.DisplayFeatureType.fold
                : ui.DisplayFeatureType.hinge,
            state: flat
                ? ui.DisplayFeatureState.postureFlat
                : ui.DisplayFeatureState.postureHalfOpened,
          ),
      ],
      textScaler: TextScaler.linear(scale),
    ),
    child: TrainingViewport(child: child!),
  ),
  home: page,
);

void main() {
  late FitRelayStore store;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
    store = FitRelayStore();
  });
  tearDown(() => ActiveWorkoutCoordinator.instance.resetForTest());

  testWidgets(
    'outer screen, inner screen and tablet preserve edits and visible start',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      t.view.physicalSize = const Size(344, 832);
      await t.pumpWidget(
        _window(HomeScreen(store: store, autoCheckUpdate: false)),
      );
      await t.pumpAndSettle();
      await t.drag(_find('home_time_scale'), const Offset(-94, 0));
      await t.pumpAndSettle();
      final minutes = t
          .widget<TrainingCover>(find.byType(TrainingCover))
          .minutes;
      expect(minutes, greaterThan(40));
      for (final size in [
        const Size(600, 736),
        const Size(674, 790),
        const Size(704, 550),
        const Size(834, 1194),
        const Size(1366, 1024),
        const Size(320, 640),
      ]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        final wide = size.width >= 600;
        expect(_find('home_wide_layout'), wide ? findsOneWidget : findsNothing);
        expect(
          _find(wide ? 'home_exercise_grid' : 'home_exercise_gallery'),
          findsOneWidget,
        );
        expect(_find('home_direct_start').hitTestable(), findsOneWidget);
        expect(
          t.widget<TrainingCover>(find.byType(TrainingCover)).minutes,
          minutes,
        );
        expect(find.byType(TrainingGallery), findsOneWidget);
        if (wide) {
          final cover = t.getRect(find.byType(TrainingCover));
          final moves = t.getRect(_find('home_exercise_grid'));
          expect(cover.width, greaterThan(size.width * .86));
          expect(cover.left, closeTo(moves.left, .1));
          expect(cover.right, closeTo(moves.right, .1));
          expect(cover.height, lessThanOrEqualTo(240));
          expect(
            t.getRect(_find('home_distribution')).left,
            closeTo(cover.left, .1),
          );
          expect(
            t.getRect(_find('home_pack_list')).right,
            closeTo(cover.right, .1),
          );
          expect(moves.top, greaterThan(cover.bottom));
          expect(moves.width, greaterThan(size.width * .85));
          expect(
            t.getRect(_find('home_exercise_0')).left,
            lessThan(size.width * .2),
          );
          expect(
            t.getRect(_find('home_exercise_1')).top,
            t.getRect(_find('home_exercise_0')).top,
          );
          expect(
            find.descendant(
              of: _find('home_wide_layout'),
              matching: find.byType(SingleChildScrollView),
            ),
            findsOneWidget,
          );
          expect(_find('home_voice_orb').hitTestable(), findsOneWidget);
        }
        expect(t.takeException(), isNull, reason: '$size');
      }
    },
  );

  testWidgets(
    'unfolded masthead and allocation share a grid as the plan changes',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      t.view.physicalSize = const Size(768, 828);
      await t.pumpWidget(
        _window(HomeScreen(store: store, autoCheckUpdate: false)),
      );
      await t.pumpAndSettle();
      final banner = t.getRect(find.byType(TrainingCover));
      expect(banner.height, lessThan(200));
      expect(
        t.getRect(find.text('训练分配')).center.dy,
        closeTo(t.getRect(find.text('常用训练')).center.dy, 1),
      );
      await t.drag(_find('home_time_scale'), const Offset(-180, 0));
      await t.pumpAndSettle();
      final plan = t.widget<TrainingGallery>(find.byType(TrainingGallery)).plan;
      final counts = <String, int>{};
      for (final move in plan.exercises) {
        counts.update(
          move.primaryMuscle,
          (n) => n + move.sets,
          ifAbsent: () => move.sets,
        );
      }
      expect(counts.length, greaterThan(3));
      final total = counts.values.reduce((a, b) => a + b);
      expect(find.text('共 $total 组'), findsOneWidget);
      Rect? previous;
      for (final entry in counts.entries) {
        final item = _find('home_volume_${entry.key}');
        final bar = find.descendant(
          of: item,
          matching: find.byType(LinearProgressIndicator),
        );
        final current = t.getRect(bar);
        expect(
          t.widget<LinearProgressIndicator>(bar).value,
          closeTo(entry.value / total, .001),
        );
        if (previous != null) {
          expect(
            current.center.dy - previous.center.dy,
            greaterThanOrEqualTo(32),
          );
          expect(current.left, previous.left);
          expect(current.right, previous.right);
        }
        previous = current;
      }
      await t.tap(find.byTooltip('切换列表'));
      await t.pumpAndSettle();
      final rows = t.getRect(_find('home_exercise_list'));
      expect(rows.left, banner.left);
      expect(rows.right, banner.right);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'a flat fold has one continuous canvas even with a narrow inner display',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      t.view.physicalSize = const Size(600, 736);
      const crease = Rect.fromLTRB(300, 0, 300, 736);
      for (final page in <Widget>[
        HomeScreen(store: store, autoCheckUpdate: false),
        CoursePacksScreen(store: store),
        ExerciseLibraryScreen(store: store),
        ExerciseDetailScreen(
          store: store,
          entry: catalogEntryForSlug(
            'ex_cable_lat_pulldown_full_range_of_motion',
          )!,
        ),
        PlanScreen(plan: fallbackPlan(60), store: store),
        WorkoutScreen(plan: fallbackPlan(60), store: store),
      ]) {
        await t.pumpWidget(
          _window(page, seam: crease, fold: true, flat: true, scale: 1.25),
        );
        await t.pumpAndSettle();
        final ctx = t.element(find.byWidget(page));
        final panels = TrainingPanels.resolve(
          ctx,
          MediaQuery.sizeOf(ctx).width,
        )!;
        expect(panels.hinged, isFalse);
        expect(panels.width, greaterThan(555));
        if (page is HomeScreen) {
          expect(t.getSize(find.byType(TrainingCover)).width, greaterThan(555));
          expect(_find('home_direct_start').hitTestable(), findsOneWidget);
          expect(_find('home_voice_orb').hitTestable(), findsOneWidget);
        } else if (page is WorkoutScreen) {
          expect(t.getSize(_find('workout_sequence')).width, greaterThan(555));
          expect(_find('complete_set_button').hitTestable(), findsOneWidget);
        }
        expect(t.takeException(), isNull, reason: '${page.runtimeType}');
      }
    },
  );

  testWidgets(
    'off-centre hinge separates controls on every main training surface',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      t.view.physicalSize = const Size(862, 820);
      const seam = Rect.fromLTRB(357, 0, 385, 820);
      final api = ApiClient(store: store, baseUrl: 'http://api.test');
      final plan = fallbackPlan(60);
      for (final page in <Widget>[
        MainTabShell(
          onLogout: () async {},
          store: store,
          apiClient: api,
          updateService: UpdateService(baseUrl: api.baseUrl),
          autoCheckUpdate: false,
        ),
        CoursePacksScreen(store: store),
        ExerciseLibraryScreen(store: store),
        PlanScreen(plan: plan, store: store),
        WorkoutScreen(plan: plan, store: store),
      ]) {
        await t.pumpWidget(_window(page, seam: seam));
        await t.pumpAndSettle();
        void check(Finder finder, bool left) {
          final r = t.getRect(finder);
          if (left) {
            expect(r.right, lessThanOrEqualTo(seam.left), reason: '$finder');
          } else {
            expect(r.left, greaterThanOrEqualTo(seam.right), reason: '$finder');
          }
        }

        if (page is MainTabShell) {
          check(_find('home_direct_start'), false);
          check(_find('home_voice_orb'), true);
          check(_find('home_time_scale'), true);
          check(_find('home_exercise_0'), true);
          final count = t
              .widget<TrainingGallery>(find.byType(TrainingGallery))
              .plan
              .exercises
              .length;
          for (var i = 0; i < count; i++) {
            final card = t.getRect(_find('home_exercise_$i'));
            expect(card.overlaps(seam), isFalse, reason: 'movement $i');
          }
          await t.tap(find.byTooltip('切换列表'));
          await t.pumpAndSettle();
          check(_find('home_exercise_0'), true);
          check(_find('home_exercise_1'), false);
          check(find.text('课程'), true);
          check(find.text('记录'), false);
        } else if (page is CoursePacksScreen) {
          check(find.text('我的课程包'), true);
          check(find.text('常见训练模板'), true);
          check(find.text('AI 导入'), false);
          check(
            find.byKey(const Key('course_pack_muscle_filter_button')),
            true,
          );
          expect(find.byType(ListView), findsOneWidget);
          final start = find.widgetWithText(FilledButton, '开练');
          check(start.first, true);
          check(start.at(1), false);
          expect(
            t.getTopLeft(start.first).dy,
            closeTo(t.getTopLeft(start.at(1)).dy, 1),
          );
        } else if (page is ExerciseLibraryScreen) {
          check(find.byType(TextField).first, true);
          check(_find('library_view_mode'), false);
          // Each movement can contain both the preview and its CDN image.
          final covers = find.byType(ExercisePhoto);
          check(covers.first, true);
          check(covers.at(1), true);
          check(covers.at(2), false);
          check(covers.at(3), false);
          expect(find.byType(CustomScrollView), findsOneWidget);
          void checkImages() {
            final images = find.descendant(
              of: covers,
              matching: find.byType(Image),
            );
            expect(
              images.evaluate().length,
              greaterThanOrEqualTo(covers.evaluate().length),
            );
            for (final image in images.evaluate()) {
              expect(
                t.getRect(find.byWidget(image.widget)).overlaps(seam),
                isFalse,
              );
            }
          }

          checkImages();
          await t.tap(_find('library_view_mode'));
          await t.pumpAndSettle();
          check(covers.first, true);
          check(covers.at(1), false);
          checkImages();
        } else if (page is PlanScreen) {
          check(_find('plan_slide_start_button'), false);
          check(find.text('腿举').first, true);
          check(find.byTooltip('调整腿举'), false);
          expect(t.getRect(_find('plan_row_0')).width, greaterThan(800));
        } else {
          check(_find('workout_queue_0'), true);
          check(_find('workout_weight_display'), false);
          check(_find('complete_set_button'), false);
        }
        expect(t.takeException(), isNull, reason: '${page.runtimeType}');
      }
    },
  );

  testWidgets(
    'a library search stays focused across postures and the demo avoids the hinge',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      const seam = Rect.fromLTRB(357, 0, 385, 820);
      const wide = Size(862, 820);
      final page = ExerciseLibraryScreen(store: store);
      final field = find.byType(TextField);
      t.view.physicalSize = wide;
      await t.pumpWidget(_window(page));
      await t.pumpAndSettle();
      await t.tap(_find('library_view_mode'));
      await t.pumpAndSettle();
      await t.enterText(field, '高位下拉');
      await t.pumpAndSettle();
      for (final size in [const Size(350, 816), wide]) {
        t.view.physicalSize = size;
        await t.pumpWidget(_window(page, seam: size == wide ? seam : null));
        await t.pumpAndSettle();
        expect(t.widget<TextField>(field).controller!.text, '高位下拉');
        expect(
          t.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
          isTrue,
        );
        expect(find.text('高位下拉'), findsWidgets);
        expect(t.takeException(), isNull);
      }
      expect(find.byTooltip('切换封面网格'), findsOneWidget);
      await t.tap(find.byType(Image).first);
      await t.pumpAndSettle();
      expect(_find('library_wide_demo'), findsOneWidget);
      expect(
        t.getRect(find.byType(AnimatedExercisePreview)).right,
        lessThanOrEqualTo(seam.left),
      );
      expect(t.getRect(find.text('标记常做')).right, lessThanOrEqualTo(seam.left));
      for (final title in ['动作步骤', '发力提示', '返回动作库']) {
        expect(
          t.getRect(find.text(title)).left,
          greaterThanOrEqualTo(seam.right),
        );
      }
      await t.tap(find.text('返回动作库'));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(field).controller!.text, '高位下拉');
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'tabletop and narrow leaf keep the whole window on a usable side',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      t.view.physicalSize = const Size(760, 820);
      final page = HomeScreen(store: store, autoCheckUpdate: false);
      await t.pumpWidget(
        _window(page, seam: const Rect.fromLTRB(0, 462, 760, 462), fold: true),
      );
      await t.pumpAndSettle();
      expect(
        t.getBottomLeft(_find('home_direct_start')).dy,
        lessThanOrEqualTo(462),
      );
      await t.pumpWidget(
        _window(page, seam: const Rect.fromLTRB(250, 0, 271, 820), scale: 1.55),
      );
      await t.pumpAndSettle();
      expect(
        t.getTopLeft(_find('home_direct_start')).dx,
        greaterThanOrEqualTo(271),
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'the actual workout dial takes the drag before the page does, even after unfolding',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      t.view.physicalSize = const Size(344, 832);
      await t.pumpWidget(
        _window(WorkoutScreen(plan: fallbackPlan(60), store: store)),
      );
      await t.pumpAndSettle();
      final dial = _find('workout_rotary_dial');
      final center = t.getCenter(dial);
      final finger = await t.startGesture(center + const Offset(0, -56));
      for (var i = 1; i <= 12; i++) {
        await finger.moveTo(center + Offset(i * 4.5, -56 + i * 4.5));
        await t.pump(const Duration(milliseconds: 17));
      }
      await finger.up();
      await t.pumpAndSettle();
      final session = (await store.loadActiveSession())!;
      expect(session.currentExerciseIndex, 0);
      expect(session.perExerciseLoadKg[0], 90);
      t.view.physicalSize = const Size(740, 725);
      await t.pumpAndSettle();
      expect(dial.hitTestable(), findsOneWidget);
      expect(find.text('90'), findsOneWidget);
      await t.drag(_find('workout_weight_display'), const Offset(-50, 0));
      await t.pumpAndSettle();
      final edited = (await store.loadActiveSession())!;
      expect(edited.sessionId, session.sessionId);
      expect(edited.perExerciseLoadKg[0], 80);
      expect(edited.currentExerciseIndex, 0);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'expanded workout has a session-wide queue and retains the selected movement',
    (t) async {
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      t.view.physicalSize = const Size(828, 796);
      final plan = fallbackPlan(60);
      final page = WorkoutScreen(plan: plan, store: store);
      await t.pumpWidget(_window(page));
      await t.pumpAndSettle();
      expect(t.getRect(_find('workout_sequence')).width, greaterThan(760));
      expect(
        t.getRect(_find('workout_instruction')).top,
        greaterThan(t.getRect(_find('workout_sequence')).bottom),
      );
      expect(
        t.getRect(_find('workout_queue_0')).top,
        t.getRect(_find('workout_queue_3')).top,
      );
      await t.tap(_find('workout_queue_1'));
      await t.pumpAndSettle();
      expect(
        find.descendant(
          of: _find('workout_instruction'),
          matching: find.text('器械推胸'),
        ),
        findsOneWidget,
      );
      for (final size in [
        const Size(600, 704),
        const Size(690, 490),
        const Size(344, 820),
        const Size(1024, 800),
        const Size(1366, 1024),
      ]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        expect(find.text('器械推胸'), findsWidgets);
        expect(
          _find('complete_set_button').hitTestable(),
          findsOneWidget,
          reason: '$size',
        );
        expect(t.takeException(), isNull, reason: '$size');
      }
      final saved = await store.loadActiveSession();
      expect(saved?.currentExerciseIndex, 1);
    },
  );

  test(
    'adjustment resistance softens at marks, is monotone and bounded at stops',
    () {
      expect(AdjustmentPhysics.detent(.1), lessThan(.1));
      expect(AdjustmentPhysics.detent(.9), greaterThan(.9));
      for (var i = 1; i <= 1800; i++) {
        expect(
          AdjustmentPhysics.scale(i / 10, 10, 180, step: 5),
          greaterThan(AdjustmentPhysics.scale((i - 1) / 10, 10, 180, step: 5)),
        );
      }
      expect(AdjustmentPhysics.scale(-1e6, 10, 180), greaterThan(8.4));
      expect(AdjustmentPhysics.scale(1e6, 10, 180), lessThan(181.6));
      expect(
        AdjustmentPhysics.resist(20, 8) - AdjustmentPhysics.resist(10, 8),
        lessThan(AdjustmentPhysics.resist(10, 8)),
      );
    },
  );
  testWidgets(
    'weight ruler resists both limits and restores a cancelled drag',
    (t) async {
      var weight = 68;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Center(
                child: TactileScaleRuler(
                  value: weight,
                  min: 65,
                  max: 72,
                  onChanged: (v) => setState(() => weight = v),
                ),
              ),
            ),
          ),
        ),
      );
      final ruler = find.byType(TactileScaleRuler);
      final touch = await t.startGesture(t.getCenter(ruler));
      await touch.moveBy(const Offset(-65, 0));
      await touch.moveBy(const Offset(-135, 0));
      await t.pump();
      expect(weight, 72);
      await touch.cancel();
      await t.pumpAndSettle();
      expect(weight, 68);
      await t.drag(ruler, const Offset(200, 0));
      await t.pumpAndSettle();
      expect(weight, 65);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('large text on an asymmetric folding screen and on a tablet', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    for (final size in [const Size(698, 744), const Size(1024, 768)]) {
      t.view.physicalSize = size;
      final hinge = size.width == 698
          ? Rect.fromLTRB(319, 0, 333, size.height)
          : null;
      for (final page in <Widget>[
        HomeScreen(store: store, autoCheckUpdate: false),
        CoursePacksScreen(store: store),
        ExerciseLibraryScreen(store: store),
        ExerciseDetailScreen(
          store: store,
          entry: catalogEntryForSlug(
            'ex_cable_lat_pulldown_full_range_of_motion',
          )!,
        ),
        PlanScreen(plan: fallbackPlan(60), store: store),
        WorkoutScreen(plan: fallbackPlan(60), store: store),
      ]) {
        await t.pumpWidget(_window(page, scale: 1.6, seam: hinge));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: '${page.runtimeType} $size');
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      ActiveWorkoutCoordinator.instance.resetForTest();
      await store.clearActiveSession();
    }
  });
}
