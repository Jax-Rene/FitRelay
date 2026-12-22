import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:suilian_ai/features/exercise_library/exercise_library_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/muscle_body_map.dart';

void main() {
  test('all muscle overlay SVG assets exist on disk', () {
    for (final asset in MuscleRegions.allOverlayAssets()) {
      expect(
        File(asset).existsSync(),
        isTrue,
        reason: 'Missing SVG asset: $asset',
      );
    }
  });

  test('every catalog entry resolves to at least one valid primary region', () {
    final validRegions = {
      ...MuscleRegions.frontAssets.keys,
      ...MuscleRegions.backAssets.keys,
    };
    for (final entry in exerciseCatalog) {
      final focus = ExerciseMuscleFocus.forEntry(entry);
      expect(
        focus.primaryRegions,
        isNotEmpty,
        reason: '${entry.slug} (${entry.muscle}) resolved to no primary region',
      );
      expect(focus.primaryLabels, isNotEmpty);
      for (final r in [...focus.primaryRegions, ...focus.secondaryRegions]) {
        expect(validRegions.contains(r), isTrue, reason: 'Invalid region: $r');
      }
      expect(
        focus.primaryRegions.intersection(focus.secondaryRegions),
        isEmpty,
        reason: '${entry.slug} has overlapping primary/secondary regions',
      );
    }
  });

  test('representative exercises map to accurate synergists', () {
    final chestPress = exerciseCatalog.firstWhere(
      (e) => e.slug == 'machine_chest_press',
    );
    final chestFocus = ExerciseMuscleFocus.forEntry(chestPress);
    expect(chestFocus.primaryRegions, contains(MuscleRegions.chest));
    expect(
      chestFocus.secondaryRegions,
      containsAll([MuscleRegions.shoulders, MuscleRegions.triceps]),
    );

    final pulldown = exerciseCatalog.firstWhere(
      (e) =>
          e.muscle == '背部' && e.name.toLowerCase().contains('lat pulldown'),
    );
    final backFocus = ExerciseMuscleFocus.forEntry(pulldown);
    expect(backFocus.primaryRegions, contains(MuscleRegions.back));
    expect(
      backFocus.secondaryRegions,
      contains(MuscleRegions.biceps),
    );

    final legPress = exerciseCatalog.firstWhere(
      (e) =>
          e.muscle == '腿部' && e.name.toLowerCase().contains('leg press'),
    );
    final legFocus = ExerciseMuscleFocus.forEntry(legPress);
    expect(
      legFocus.primaryRegions,
      containsAll([MuscleRegions.quads, MuscleRegions.glutes]),
    );
    expect(legFocus.secondaryRegions, contains(MuscleRegions.core));

    final curl = exerciseCatalog.firstWhere((e) => e.muscle == '二头');
    final curlFocus = ExerciseMuscleFocus.forEntry(curl);
    expect(curlFocus.primaryRegions, contains(MuscleRegions.biceps));
    expect(curlFocus.secondaryRegions, contains(MuscleRegions.forearms));
  });

  testWidgets('ExerciseDetailScreen renders muscle highlight card and legend', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(430, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: ExerciseDetailScreen(entry: exerciseCatalog.first),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('发力肌群'), findsOneWidget);
    expect(find.text('主要发力'), findsOneWidget);
    expect(find.text('协同参与'), findsOneWidget);
    expect(find.byType(ExerciseMuscleMapCard), findsOneWidget);
  });
}
