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
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/services/update_service.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/adaptive_layout.dart';
import 'package:suilian_ai/widgets/adjustment_physics.dart';
import 'package:suilian_ai/widgets/editorial_widgets.dart';

Finder _find(String value) => find.byKey(ValueKey(value));

Widget _window(
  Widget page, {
  Rect? seam,
  double scale = 1,
  bool fold = false,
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
            state: ui.DisplayFeatureState.postureHalfOpened,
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
        const Size(674, 790),
        const Size(704, 550),
        const Size(834, 1194),
        const Size(1366, 1024),
        const Size(320, 640),
      ]) {
        t.view.physicalSize = size;
        await t.pumpAndSettle();
        final wide = size.width >= 660;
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
        expect(t.takeException(), isNull, reason: '$size');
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
          check(_find('home_direct_start'), true);
          check(_find('home_time_scale'), true);
          check(_find('home_exercise_0'), false);
          check(find.text('课程'), true);
          check(find.text('记录'), false);
        } else if (page is CoursePacksScreen) {
          check(find.text('我的课程包'), true);
          check(find.text('常见训练模板'), false);
        } else if (page is ExerciseLibraryScreen) {
          check(find.byType(TextField).first, true);
          check(find.byType(Image).first, false);
        } else if (page is PlanScreen) {
          check(_find('plan_slide_start_button'), true);
          check(find.text('腿举').first, false);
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
