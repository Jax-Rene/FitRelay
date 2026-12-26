import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

ExerciseCatalogEntry _requireEntry(String slug) {
  final entry = catalogEntryForSlug(slug);
  expect(entry, isNotNull, reason: 'Missing catalog entry for $slug');
  return entry!;
}

ExerciseCatalogEntry _requireStationaryBike() => exerciseCatalog.firstWhere(
  (entry) =>
      entry.slug.contains('stationary_bike') ||
      entry.name.toLowerCase().contains('stationary bike'),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('Catalog timed hold defaults', () {
    test(
      'defaultHoldDurationSeconds matches only the two static hold slugs',
      () {
        final sidePlank = _requireEntry('ex_bodyweight_incline_side_plank');
        final weightedPlank = _requireEntry('ex_weighted_front_plank');
        final twistPlank = _requireEntry('ex_front_plank_with_twist');
        final chestPress = _requireEntry('machine_chest_press');
        final stationaryBike = _requireStationaryBike();

        expect(sidePlank.defaultHoldDurationSeconds, 30);
        expect(weightedPlank.defaultHoldDurationSeconds, 30);
        expect(twistPlank.defaultHoldDurationSeconds, isNull);
        expect(chestPress.defaultHoldDurationSeconds, isNull);
        expect(stationaryBike.defaultHoldDurationSeconds, isNull);
      },
    );

    test(
      'buildExerciseFromCatalog seeds editable 30s holds and leaves others unchanged',
      () {
        final sidePlank = _requireEntry('ex_bodyweight_incline_side_plank');
        final weightedPlank = _requireEntry('ex_weighted_front_plank');
        final twistPlank = _requireEntry('ex_front_plank_with_twist');
        final chestPress = _requireEntry('machine_chest_press');
        final stationaryBike = _requireStationaryBike();

        final builtSide = buildExerciseFromCatalog(sidePlank, itemId: 'hold_1');
        expect(builtSide.itemId, 'hold_1');
        expect(builtSide.blockType, 'strength');
        expect(builtSide.isCardio, isFalse);
        expect(builtSide.isTimed, isTrue);
        expect(builtSide.sets, defaultStrengthSets);
        expect(builtSide.targetDurationSeconds, 30);
        expect(builtSide.timedSeconds(builtSide.initialReps), 30);
        expect(builtSide.restSeconds, sidePlank.restSeconds.clamp(15, 300));
        expect(builtSide.loadKg, sidePlank.defaultLoadKg);

        // Starting duration remains editable after creation.
        final editedSide = builtSide.copyWith(targetDurationSeconds: 45);
        expect(editedSide.targetDurationSeconds, 45);
        expect(editedSide.timedSeconds(editedSide.initialReps), 45);
        expect(editedSide.isCardio, isFalse);

        final builtWeighted = buildExerciseFromCatalog(
          weightedPlank,
          preset: const ExerciseTrainingPreset(
            exerciseSlug: 'ex_weighted_front_plank',
            loadKg: 12.5,
            sets: 5,
            restSeconds: 60,
            updatedAtMs: 1,
          ),
        );
        expect(builtWeighted.blockType, 'strength');
        expect(builtWeighted.isCardio, isFalse);
        expect(builtWeighted.isTimed, isTrue);
        expect(builtWeighted.targetDurationSeconds, 30);
        expect(builtWeighted.sets, 5);
        expect(builtWeighted.loadKg, 12.5);
        expect(builtWeighted.loadBasis, 'user_input');
        expect(builtWeighted.restSeconds, 60);

        final builtTwist = buildExerciseFromCatalog(twistPlank);
        expect(builtTwist.isCardio, isFalse);
        expect(builtTwist.isTimed, isFalse);
        expect(builtTwist.targetDurationSeconds, isNull);

        final builtChest = buildExerciseFromCatalog(chestPress);
        expect(builtChest.isCardio, isFalse);
        expect(builtChest.isTimed, isFalse);
        expect(builtChest.targetDurationSeconds, isNull);

        final builtBike = buildExerciseFromCatalog(stationaryBike);
        expect(builtBike.blockType, 'cardio');
        expect(builtBike.isCardio, isTrue);
        expect(builtBike.isTimed, isTrue);
        expect(builtBike.sets, 1);
        expect(builtBike.targetDurationSeconds, 900);
        expect(builtBike.restSeconds, 0);
        expect(builtBike.loadKg, 0);
      },
    );

    test(
      'ExerciseCatalogEntry.replace sets 30s for hold slugs and preserves sets/non-holds',
      () {
        final sidePlank = _requireEntry('ex_bodyweight_incline_side_plank');
        final weightedPlank = _requireEntry('ex_weighted_front_plank');
        final twistPlank = _requireEntry('ex_front_plank_with_twist');
        final chestPress = _requireEntry('machine_chest_press');
        final stationaryBike = _requireStationaryBike();

        const currentStrength = WorkoutExercise(
          itemId: 'item_strength',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 30,
          cue: '沉肩',
        );
        final currentCardio = buildExerciseFromCatalog(
          stationaryBike,
          itemId: 'item_cardio',
        );

        final replacedSide = sidePlank.replace(currentStrength);
        expect(replacedSide.itemId, 'item_strength');
        expect(replacedSide.blockType, 'strength');
        expect(replacedSide.isCardio, isFalse);
        expect(replacedSide.isTimed, isTrue);
        expect(replacedSide.sets, 3);
        expect(replacedSide.targetDurationSeconds, 30);
        expect(replacedSide.restSeconds, sidePlank.restSeconds);
        expect(replacedSide.loadKg, sidePlank.defaultLoadKg);

        final replacedWeighted = weightedPlank.replace(currentCardio);
        expect(replacedWeighted.itemId, 'item_cardio');
        expect(replacedWeighted.blockType, 'strength');
        expect(replacedWeighted.isCardio, isFalse);
        expect(replacedWeighted.isTimed, isTrue);
        expect(replacedWeighted.sets, defaultStrengthSets);
        expect(replacedWeighted.targetDurationSeconds, 30);
        expect(replacedWeighted.restSeconds, weightedPlank.restSeconds);
        expect(replacedWeighted.loadKg, weightedPlank.defaultLoadKg);

        final replacedTwist = twistPlank.replace(replacedSide);
        expect(replacedTwist.isCardio, isFalse);
        expect(replacedTwist.isTimed, isFalse);
        expect(replacedTwist.sets, 3);
        expect(replacedTwist.targetDurationSeconds, isNull);

        final replacedChest = chestPress.replace(replacedWeighted);
        expect(replacedChest.isCardio, isFalse);
        expect(replacedChest.isTimed, isFalse);
        expect(replacedChest.sets, defaultStrengthSets);
        expect(replacedChest.targetDurationSeconds, isNull);

        final replacedBike = stationaryBike.replace(replacedSide);
        expect(replacedBike.blockType, 'cardio');
        expect(replacedBike.isCardio, isTrue);
        expect(replacedBike.isTimed, isTrue);
        expect(replacedBike.sets, 1);
        expect(replacedBike.targetDurationSeconds, 900);
        expect(replacedBike.restSeconds, 0);
        expect(replacedBike.loadKg, 0);
      },
    );

    test(
      'legacy reps-only saved plans and explicit durations remain unchanged',
      () {
        final legacyRepsOnly = WorkoutExercise.fromJson(const {
          'exercise_slug': 'ex_bodyweight_incline_side_plank',
          'name': '斜板侧撑',
          'sets': 4,
          'reps_min': 12,
          'reps_max': 12,
          'rest_seconds': 60,
          'cue': '保持核心稳定',
        });
        expect(legacyRepsOnly.isCardio, isFalse);
        expect(legacyRepsOnly.isTimed, isFalse);
        expect(legacyRepsOnly.targetDurationSeconds, isNull);

        final legacyHydrated = applyExercisePresetToExercise(
          legacyRepsOnly,
          preset: const ExerciseTrainingPreset(
            exerciseSlug: 'ex_bodyweight_incline_side_plank',
            sets: 5,
            restSeconds: 45,
            updatedAtMs: 1,
          ),
        );
        expect(legacyHydrated.sets, 5);
        expect(legacyHydrated.restSeconds, 45);
        expect(legacyHydrated.isTimed, isFalse);
        expect(legacyHydrated.targetDurationSeconds, isNull);

        final explicitDuration = WorkoutExercise.fromJson(const {
          'exercise_slug': 'ex_weighted_front_plank',
          'name': '负重平板支撑',
          'sets': 3,
          'reps_min': 12,
          'reps_max': 12,
          'target_duration_seconds': 60,
          'rest_seconds': 75,
          'suggested_load_kg': 10,
          'cue': '收紧核心',
        });
        expect(explicitDuration.isCardio, isFalse);
        expect(explicitDuration.isTimed, isTrue);
        expect(explicitDuration.targetDurationSeconds, 60);

        final explicitHydrated = applyExercisePresetToExercise(
          explicitDuration,
          preset: const ExerciseTrainingPreset(
            exerciseSlug: 'ex_weighted_front_plank',
            loadKg: 15,
            sets: 4,
            restSeconds: 90,
            updatedAtMs: 1,
          ),
        );
        expect(explicitHydrated.targetDurationSeconds, 60);
        expect(explicitHydrated.loadKg, 15);
        expect(explicitHydrated.sets, 4);
        expect(explicitHydrated.restSeconds, 90);
      },
    );
  });

  group('Exercise library UI for timed holds', () {
    testWidgets(
      'ExerciseDetailScreen preset summary and editor show 30 秒 instead of 12 次',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        final weightedPlank = _requireEntry('ex_weighted_front_plank');
        await store.saveExercisePreset(
          slug: weightedPlank.slug,
          loadKg: 10,
          sets: 5,
          restSeconds: 60,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: ExerciseDetailScreen(entry: weightedPlank, store: store),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('10 kg · 5 组 × 30 秒 · 休 60 秒'), findsOneWidget);
        expect(find.textContaining('12 次'), findsNothing);

        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();

        final displayName = exerciseDisplayNameForEntry(weightedPlank);
        expect(find.text('$displayName · 默认 4 组 × 30 秒'), findsOneWidget);
        expect(find.textContaining('12 次'), findsNothing);
      },
    );

    testWidgets(
      'ExerciseLibraryScreen meta line shows 30 秒 for holds and 12 次 for non-holds',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        final sidePlank = _requireEntry('ex_bodyweight_incline_side_plank');
        final weightedPlank = _requireEntry('ex_weighted_front_plank');
        final twistPlank = _requireEntry('ex_front_plank_with_twist');
        final stationaryBike = _requireStationaryBike();

        await store.saveExercisePreset(
          slug: weightedPlank.slug,
          loadKg: 12.5,
          sets: 5,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: ExerciseLibraryScreen(store: store),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), sidePlank.name);
        await tester.pumpAndSettle();
        expect(
          find.text('4 组 × 30 秒 · 休 ${sidePlank.restSeconds} 秒'),
          findsOneWidget,
        );
        expect(
          find.text('4 组 × 12 次 · 休 ${sidePlank.restSeconds} 秒'),
          findsNothing,
        );

        await tester.enterText(find.byType(TextField), weightedPlank.name);
        await tester.pumpAndSettle();
        expect(find.text('12.5 kg · 5 组 × 30 秒'), findsOneWidget);
        expect(find.text('12.5 kg · 5 组 × 12 次'), findsNothing);

        await tester.enterText(find.byType(TextField), twistPlank.name);
        await tester.pumpAndSettle();
        expect(
          find.text('4 组 × 12 次 · 休 ${twistPlank.restSeconds} 秒'),
          findsWidgets,
        );
        expect(find.textContaining('30 秒'), findsNothing);

        await tester.enterText(find.byType(TextField), stationaryBike.name);
        await tester.pumpAndSettle();
        expect(find.text('有氧训练 · 按时长记录'), findsWidgets);
      },
    );
  });
}
