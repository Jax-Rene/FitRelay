import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/workout/workout_screen.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/exercise_preferences.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/active_workout_coordinator.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/live_adjustment.dart';
import 'package:suilian_ai/services/local_planner.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

Set<String> _dislikedAllNonKneeExcept(Set<String> keepSlugs) {
  // Keep both names for a retained movement. Disliking its catalog alias
  // would also rule out the legacy slot this fixture expects to reuse.
  final keepIds = keepSlugs.map(exerciseSourceId).toSet();
  final allSlugs = <String>{
    ...exerciseNames.keys,
    ...exerciseCatalog.map((e) => e.slug),
  };
  return allSlugs
      .where(
        (slug) =>
            !riskTagsForSlug(slug).contains('knee_stress') &&
            !keepIds.contains(exerciseSourceId(slug)),
      )
      .toSet();
}

ApiClient _offlineApiClient(FitRelayStore store) => ApiClient(
  baseUrl: 'https://api.test',
  store: store,
  client: MockClient((_) async => http.Response('{}', 503)),
);

class _ControlledAdjustApiClient extends ApiClient {
  _ControlledAdjustApiClient({required super.store, required this.completer})
    : super(
        baseUrl: 'https://api.test',
        client: MockClient((_) async => http.Response('{}', 503)),
      );

  final Completer<WorkoutPlan> completer;

  @override
  Future<WorkoutPlan> adjustPlan(
    WorkoutPlan current, {
    required String type,
    int? remainingMinutes,
    String? avoidArea,
    String? targetItemId,
    String? rawText,
    List<String> completedItemIds = const [],
    Set<int> completedExerciseIndices = const {},
  }) => completer.future;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ActiveWorkoutCoordinator.instance.resetForTest();
  });

  group('WorkoutScreen live adjustment slot remapping', () {
    testWidgets(
      'dropping leading blocked exercise preserves shifted completed state and focuses next uncompleted slot',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final disliked = _dislikedAllNonKneeExcept(const {
          'machine_chest_press',
          'lat_pulldown',
        });
        SharedPreferences.setMockInitialValues({
          'profile_limitation': '膝盖',
          'exercise_preferences_v1': jsonEncode(
            ExercisePreferences(dislikedSlugs: disliked).toJson(),
          ),
        });
        final store = FitRelayStore();
        final now = DateTime.now().millisecondsSinceEpoch;

        const plan = WorkoutPlan(
          id: 'plan_shift_drop',
          title: '全身训练',
          goalSummary: '跨槽位回归测试',
          coachMessage: '控制节奏',
          estimatedMinutes: 35,
          source: 'local_fallback',
          exercises: [
            WorkoutExercise(
              itemId: 'i1',
              slug: 'machine_leg_curl',
              name: '坐姿腿弯举',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 75,
              loadKg: 25,
              cue: '控制回程',
            ),
            WorkoutExercise(
              itemId: 'i2',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 2,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 40,
              cue: '肩胛稳定',
            ),
            WorkoutExercise(
              itemId: 'i3',
              slug: 'lat_pulldown',
              name: '高位下拉',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 35,
              cue: '拉向锁骨',
            ),
          ],
        );

        final resume = ActiveWorkoutSession(
          sessionId: 'sess_shift_drop',
          plan: plan,
          startedAtMs: now - 600000,
          currentExerciseIndex: 0,
          perExerciseSetIndex: const {0: 2, 1: 2, 2: 2},
          perExerciseLoadKg: const {0: 25.0, 1: 45.0, 2: 37.5},
          perExerciseReps: const {0: 15, 1: 10, 2: 11},
          perExerciseRestSeconds: const {0: 60, 1: 120, 2: 75},
          completedSetLogs: [
            CompletedSetLog(
              exerciseSlug: 'machine_leg_curl',
              exerciseName: '坐姿腿弯举',
              setIndex: 1,
              loadKg: 25,
              reps: 15,
              completedAtMs: now - 400000,
            ),
            CompletedSetLog(
              exerciseSlug: 'machine_chest_press',
              exerciseName: '器械推胸',
              setIndex: 1,
              loadKg: 45,
              reps: 10,
              completedAtMs: now - 300000,
            ),
            CompletedSetLog(
              exerciseSlug: 'machine_chest_press',
              exerciseName: '器械推胸',
              setIndex: 2,
              loadKg: 45,
              reps: 10,
              completedAtMs: now - 200000,
            ),
            CompletedSetLog(
              exerciseSlug: 'lat_pulldown',
              exerciseName: '高位下拉',
              setIndex: 1,
              loadKg: 37.5,
              reps: 11,
              completedAtMs: now - 100000,
            ),
          ],
          skippedExerciseIndices: const [],
          updatedAtMs: now,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: WorkoutScreen(
              plan: plan,
              resumeSession: resume,
              store: store,
              apiClient: _offlineApiClient(store),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('坐姿腿弯举 · 1/3'), findsOneWidget);

        await tester.tap(find.text('调整'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('只剩 15 分钟'));
        await tester.pumpAndSettle();

        final saved = await store.loadActiveSession();
        expect(saved, isNotNull);
        expect(saved!.plan.exercises.map((e) => e.slug).toList(), [
          'machine_chest_press',
          'lat_pulldown',
        ]);
        expect(saved.plan.exercises.map((e) => e.itemId).toList(), [
          'i2',
          'i3',
        ]);

        // Focus must advance to the uncompleted lat_pulldown (new index 1),
        // not land on the already-completed chest press shifted to index 0.
        expect(saved.currentExerciseIndex, 1);
        expect(find.text('高位下拉 · 2/2'), findsOneWidget);
        expect(find.text('37.5'), findsOneWidget);
        expect(find.text('11'), findsOneWidget);

        // Completed chest press shifted 1 -> 0 without losing recorded values.
        expect(saved.plan.exercises[0].sets, 2);
        expect(saved.perExerciseSetIndex[0], 2);
        expect(saved.perExerciseLoadKg[0], 45.0);
        expect(saved.perExerciseReps[0], 10);
        expect(saved.perExerciseRestSeconds[0], 120);

        // Uncompleted lat pulldown shifted 2 -> 1 without inheriting chest press state.
        expect(saved.perExerciseSetIndex[1], 2);
        expect(saved.perExerciseLoadKg[1], 37.5);
        expect(saved.perExerciseReps[1], 11);
        expect(saved.perExerciseRestSeconds[1], 75);

        // The app can restart or change rest duration via a notification.
        expect(saved.completedSetsBySlot, {0: 2, 1: 1});
        final restored = ActiveWorkoutSession.fromJson(
          jsonDecode(jsonEncode(saved.copyWith(restEndsAtMs: 123).toJson()))
              as Map<String, dynamic>,
        );
        expect(restored.completedSetsBySlot, {0: 2, 1: 1});
        expect(restored.copyWith(clearRestEndsAt: true).completedSetsBySlot, {
          0: 2,
          1: 1,
        });

        // Stale index 2 keys must be pruned from all per-slot maps.
        expect(saved.perExerciseSetIndex.containsKey(2), isFalse);
        expect(saved.perExerciseLoadKg.containsKey(2), isFalse);
        expect(saved.perExerciseReps.containsKey(2), isFalse);
        expect(saved.perExerciseRestSeconds.containsKey(2), isFalse);

        // Exercise list sheet reflects shifted completion and load per slot.
        await tester.tap(find.text('全部'));
        await tester.pumpAndSettle();
        expect(find.text('已完成 2 / 2 组 · 45 kg'), findsOneWidget);
        expect(
          find.text('已完成 1 / ${saved.plan.exercises[1].sets} 组 · 37.5 kg'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'dropping earlier blocked item while standing on posterior uncompleted item keeps focus on it without skipping',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final disliked = _dislikedAllNonKneeExcept(const {
          'machine_chest_press',
          'lat_pulldown',
          'incline_treadmill_walk',
        });
        SharedPreferences.setMockInitialValues({
          'profile_limitation': '暂无',
          'exercise_preferences_v1': jsonEncode(
            ExercisePreferences(dislikedSlugs: disliked).toJson(),
          ),
        });
        final store = FitRelayStore();
        final now = DateTime.now().millisecondsSinceEpoch;

        const plan = WorkoutPlan(
          id: 'plan_keep_current',
          title: '全身训练',
          goalSummary: '保持当前未完成动作',
          coachMessage: '稳定',
          estimatedMinutes: 40,
          source: 'local_fallback',
          exercises: [
            WorkoutExercise(
              itemId: 'i1',
              slug: 'machine_leg_curl',
              name: '坐姿腿弯举',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 75,
              loadKg: 25,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'i2',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 2,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 40,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'i3',
              slug: 'lat_pulldown',
              name: '高位下拉',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 35,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'i4',
              slug: 'incline_treadmill_walk',
              name: '跑步机快走',
              blockType: 'cardio',
              sets: 1,
              repsMin: 10,
              repsMax: 10,
              targetDurationSeconds: 600,
              restSeconds: 0,
              loadKg: 0,
              cue: '',
            ),
          ],
        );

        final resume = ActiveWorkoutSession(
          sessionId: 'sess_keep_current',
          plan: plan,
          startedAtMs: now - 300000,
          currentExerciseIndex: 2,
          perExerciseSetIndex: const {0: 1, 1: 2, 2: 2, 3: 1},
          perExerciseLoadKg: const {0: 25.0, 1: 42.5, 2: 37.5, 3: 0.0},
          perExerciseReps: const {0: 12, 1: 10, 2: 11, 3: 10},
          perExerciseRestSeconds: const {0: 75, 1: 60, 2: 105, 3: 0},
          completedSetLogs: [
            CompletedSetLog(
              exerciseSlug: 'machine_chest_press',
              exerciseName: '器械推胸',
              setIndex: 1,
              loadKg: 42.5,
              reps: 10,
              completedAtMs: now - 200000,
            ),
            CompletedSetLog(
              exerciseSlug: 'machine_chest_press',
              exerciseName: '器械推胸',
              setIndex: 2,
              loadKg: 42.5,
              reps: 10,
              completedAtMs: now - 150000,
            ),
            CompletedSetLog(
              exerciseSlug: 'lat_pulldown',
              exerciseName: '高位下拉',
              setIndex: 1,
              loadKg: 37.5,
              reps: 11,
              completedAtMs: now - 50000,
            ),
          ],
          skippedExerciseIndices: const [],
          updatedAtMs: now,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: WorkoutScreen(
              plan: plan,
              resumeSession: resume,
              store: store,
              apiClient: _offlineApiClient(store),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('高位下拉 · 3/4'), findsOneWidget);

        await tester.tap(find.text('调整'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '膝盖不舒服');
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('重排剩余训练'));
        await tester.tap(find.text('重排剩余训练'));
        await tester.pumpAndSettle();

        final saved = await store.loadActiveSession();
        expect(saved, isNotNull);
        expect(saved!.plan.exercises.map((e) => e.slug).toList(), [
          'machine_chest_press',
          'lat_pulldown',
          'incline_treadmill_walk',
        ]);
        // Must follow lat_pulldown from index 2 -> 1 instead of skipping to index 2 (cardio).
        expect(saved.currentExerciseIndex, 1);
        expect(find.text('高位下拉 · 2/3'), findsOneWidget);
        expect(find.text('第 2 组 / 共 4 组'), findsOneWidget);
        expect(saved.perExerciseLoadKg[1], 37.5);
        expect(saved.perExerciseReps[1], 11);
        expect(saved.perExerciseRestSeconds[1], 105);
        expect(saved.perExerciseLoadKg[0], 42.5);
        expect(saved.perExerciseReps[0], 10);
        expect(saved.perExerciseRestSeconds[0], 60);
        expect(saved.perExerciseSetIndex.containsKey(3), isFalse);
      },
    );

    testWidgets(
      'in-place replacement resets set index and volume instead of inheriting previous exercise',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final disliked = _dislikedAllNonKneeExcept(const {
          'machine_chest_press',
          'lat_pulldown',
        });
        SharedPreferences.setMockInitialValues({
          'profile_limitation': '暂无',
          'exercise_preferences_v1': jsonEncode(
            ExercisePreferences(dislikedSlugs: disliked).toJson(),
          ),
        });
        final store = FitRelayStore();
        await store.saveExercisePreset(
          slug: 'lat_pulldown',
          loadKg: 32.5,
          sets: 3,
          restSeconds: 75,
        );
        final now = DateTime.now().millisecondsSinceEpoch;

        const plan = WorkoutPlan(
          id: 'plan_replace_reset',
          title: '全身训练',
          goalSummary: '替换动作不沿用旧训练量',
          coachMessage: '稳定',
          estimatedMinutes: 30,
          source: 'local_fallback',
          exercises: [
            WorkoutExercise(
              itemId: 'i1',
              slug: 'machine_leg_curl',
              name: '坐姿腿弯举',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 150,
              loadKg: 80,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'i2',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 2,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 40,
              cue: '',
            ),
          ],
        );

        final resume = ActiveWorkoutSession(
          sessionId: 'sess_replace_reset',
          plan: plan,
          startedAtMs: now - 300000,
          currentExerciseIndex: 0,
          perExerciseSetIndex: const {0: 3, 1: 2},
          perExerciseLoadKg: const {0: 80.0, 1: 45.0},
          perExerciseReps: const {0: 15, 1: 10},
          perExerciseRestSeconds: const {0: 150, 1: 60},
          completedSetLogs: [
            CompletedSetLog(
              exerciseSlug: 'machine_leg_curl',
              exerciseName: '坐姿腿弯举',
              setIndex: 1,
              loadKg: 80,
              reps: 15,
              completedAtMs: now - 250000,
            ),
            CompletedSetLog(
              exerciseSlug: 'machine_leg_curl',
              exerciseName: '坐姿腿弯举',
              setIndex: 2,
              loadKg: 80,
              reps: 15,
              completedAtMs: now - 200000,
            ),
            CompletedSetLog(
              exerciseSlug: 'machine_chest_press',
              exerciseName: '器械推胸',
              setIndex: 1,
              loadKg: 45,
              reps: 10,
              completedAtMs: now - 150000,
            ),
            CompletedSetLog(
              exerciseSlug: 'machine_chest_press',
              exerciseName: '器械推胸',
              setIndex: 2,
              loadKg: 45,
              reps: 10,
              completedAtMs: now - 100000,
            ),
          ],
          skippedExerciseIndices: const [],
          updatedAtMs: now,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: WorkoutScreen(
              plan: plan,
              resumeSession: resume,
              store: store,
              apiClient: _offlineApiClient(store),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('第 3 组 / 共 4 组'), findsOneWidget);

        await tester.tap(find.text('调整'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '膝盖不舒服');
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('重排剩余训练'));
        await tester.tap(find.text('重排剩余训练'));
        await tester.pumpAndSettle();

        final saved = await store.loadActiveSession();
        expect(saved, isNotNull);
        expect(saved!.plan.exercises.length, 2);
        expect(saved.plan.exercises[0].slug, 'lat_pulldown');
        expect(saved.plan.exercises[0].itemId, 'i1');
        expect(saved.currentExerciseIndex, 0);

        // Replacement starts fresh and never inherits old leg curl's set 3 / 80kg / 15 reps / 150s.
        expect(saved.perExerciseSetIndex[0], 1);
        expect(saved.perExerciseLoadKg[0], 32.5);
        expect(saved.perExerciseReps[0], 12);
        expect(
          saved.perExerciseRestSeconds[0],
          saved.plan.exercises[0].restSeconds,
        );
        expect(saved.perExerciseRestSeconds[0], isNot(150));
        expect(find.text('第 1 组 / 共 3 组'), findsOneWidget);
        expect(find.text('32.5'), findsOneWidget);

        // Completed slot 1 remains untouched.
        expect(saved.perExerciseSetIndex[1], 2);
        expect(saved.perExerciseLoadKg[1], 45.0);
        expect(saved.perExerciseReps[1], 10);
        expect(saved.perExerciseRestSeconds[1], 60);
      },
    );

    testWidgets(
      'keeps single completed exercise in bounds when all uncompleted items drop',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final keepChestOnly = _dislikedAllNonKneeExcept(const {
          'machine_chest_press',
        });
        SharedPreferences.setMockInitialValues({
          'profile_limitation': '暂无',
          'exercise_preferences_v1': jsonEncode(
            ExercisePreferences(dislikedSlugs: keepChestOnly).toJson(),
          ),
        });
        final store = FitRelayStore();
        final now = DateTime.now().millisecondsSinceEpoch;

        const onlyDoneLeftPlan = WorkoutPlan(
          id: 'plan_only_done',
          title: '全身训练',
          goalSummary: '仅剩已完成项',
          coachMessage: '稳定',
          estimatedMinutes: 20,
          source: 'local_fallback',
          exercises: [
            WorkoutExercise(
              itemId: 'i1',
              slug: 'machine_leg_curl',
              name: '坐姿腿弯举',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 75,
              loadKg: 25,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'i2',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 2,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 40,
              cue: '',
            ),
          ],
        );

        final resume = ActiveWorkoutSession(
          sessionId: 'sess_only_done',
          plan: onlyDoneLeftPlan,
          startedAtMs: now - 200000,
          currentExerciseIndex: 0,
          perExerciseSetIndex: const {0: 1, 1: 2},
          perExerciseLoadKg: const {0: 25.0, 1: 45.0},
          perExerciseReps: const {0: 12, 1: 10},
          perExerciseRestSeconds: const {0: 75, 1: 120},
          completedSetLogs: [
            CompletedSetLog(
              exerciseSlug: 'machine_chest_press',
              exerciseName: '器械推胸',
              setIndex: 1,
              loadKg: 45,
              reps: 10,
              completedAtMs: now - 150000,
            ),
            CompletedSetLog(
              exerciseSlug: 'machine_chest_press',
              exerciseName: '器械推胸',
              setIndex: 2,
              loadKg: 45,
              reps: 10,
              completedAtMs: now - 100000,
            ),
          ],
          skippedExerciseIndices: const [],
          updatedAtMs: now,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: WorkoutScreen(
              plan: onlyDoneLeftPlan,
              resumeSession: resume,
              store: store,
              apiClient: _offlineApiClient(store),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('调整'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '膝盖不舒服');
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('重排剩余训练'));
        await tester.tap(find.text('重排剩余训练'));
        await tester.pumpAndSettle();

        final saved = await store.loadActiveSession();
        expect(saved, isNotNull);
        expect(saved!.plan.exercises.length, 1);
        expect(saved.plan.exercises.single.slug, 'machine_chest_press');
        expect(saved.currentExerciseIndex, 0);
        expect(saved.perExerciseSetIndex[0], 2);
        expect(saved.perExerciseLoadKg[0], 45.0);
        expect(saved.perExerciseReps[0], 10);
        expect(saved.perExerciseRestSeconds[0], 120);
        expect(saved.perExerciseSetIndex.containsKey(1), isFalse);
        expect(find.text('器械推胸 · 1/1'), findsOneWidget);
      },
    );

    testWidgets(
      'preserves empty-set safety when live adjustment drops all exercises',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final dislikeAllNonKnee = _dislikedAllNonKneeExcept(const {});
        SharedPreferences.setMockInitialValues({
          'profile_limitation': '暂无',
          'exercise_preferences_v1': jsonEncode(
            ExercisePreferences(dislikedSlugs: dislikeAllNonKnee).toJson(),
          ),
        });
        final emptyStore = FitRelayStore();
        const blockedOnlyPlan = WorkoutPlan(
          id: 'plan_empty_guard',
          title: '腿部训练',
          goalSummary: '空集保护',
          coachMessage: '稳定',
          estimatedMinutes: 15,
          source: 'local_fallback',
          exercises: [
            WorkoutExercise(
              itemId: 'i1',
              slug: 'machine_leg_curl',
              name: '坐姿腿弯举',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 75,
              loadKg: 25,
              cue: '',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: WorkoutScreen(
              plan: blockedOnlyPlan,
              store: emptyStore,
              apiClient: _offlineApiClient(emptyStore),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('坐姿腿弯举 · 1/1'), findsOneWidget);

        await tester.tap(find.text('调整'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '膝盖不舒服');
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('重排剩余训练'));
        await tester.tap(find.text('重排剩余训练'));
        await tester.pumpAndSettle();

        expect(find.text('坐姿腿弯举 · 1/1'), findsOneWidget);
        expect(find.textContaining('暂无可安全替换的动作'), findsOneWidget);
      },
    );

    testWidgets(
      'locks editing and switching while adjusting, supports cancel, and ignores late response after edits',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        final completer = Completer<WorkoutPlan>();
        final api = _ControlledAdjustApiClient(
          store: store,
          completer: completer,
        );
        const plan = WorkoutPlan(
          id: 'plan_adjust_lock',
          title: '上肢训练',
          goalSummary: '等待保护',
          coachMessage: '稳定',
          estimatedMinutes: 30,
          source: 'ai',
          exercises: [
            WorkoutExercise(
              itemId: 'item_1',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 3,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 40,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'item_2',
              slug: 'lat_pulldown',
              name: '高位下拉',
              sets: 3,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 35,
              cue: '',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: WorkoutScreen(plan: plan, store: store, apiClient: api),
          ),
        );
        await tester.pump();
        expect(find.text('器械推胸 · 1/2'), findsOneWidget);
        expect(find.text('40'), findsOneWidget);
        expect(find.text('12'), findsOneWidget);

        await tester.tap(find.text('调整'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('只剩 15 分钟'));
        await tester.pumpAndSettle();

        expect(find.text('取消重排'), findsOneWidget);
        expect(find.text('正在重排剩余训练…'), findsOneWidget);

        // Editing weight/reps and switching exercises are locked while waiting.
        await tester.tap(find.byKey(const ValueKey('weight_plus_button')));
        await tester.tap(find.byKey(const ValueKey('reps_plus_button')));
        await tester.tap(find.byKey(const ValueKey('workout_weight_display')));
        await tester.tap(find.text('全部'));
        await tester.fling(
          find.byKey(const ValueKey('workout_focus_view')),
          const Offset(-300, 0),
          1000,
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('direct_weight_input')), findsNothing);
        expect(find.text('器械推胸 · 1/2'), findsOneWidget);
        expect(find.text('40'), findsOneWidget);
        expect(find.text('12'), findsOneWidget);

        // Minimize and finish controls remain unlocked while adjusting.
        final minimizeButton = tester.widget<IconButton>(
          find.byKey(const ValueKey('workout_minimize_button')),
        );
        expect(minimizeButton.onPressed, isNotNull);
        final finishButton = tester.widget<TextButton>(
          find.widgetWithText(TextButton, '结束'),
        );
        expect(finishButton.onPressed, isNotNull);

        // Cancel the in-flight adjustment, then edit weight and switch exercise.
        await tester.tap(find.text('取消重排'));
        await tester.pumpAndSettle();
        expect(find.text('调整'), findsOneWidget);
        expect(find.text('正在重排剩余训练…'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('weight_plus_button')));
        await tester.pumpAndSettle();
        expect(find.text('45'), findsOneWidget);

        await tester.tap(find.text('全部'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('高位下拉'));
        await tester.pumpAndSettle();
        expect(find.text('高位下拉 · 2/2'), findsOneWidget);

        // A late response from the cancelled request must never overwrite edits.
        completer.complete(
          const WorkoutPlan(
            id: 'plan_adjust_stale',
            title: '过期重排计划',
            goalSummary: '过期',
            coachMessage: '已过期',
            estimatedMinutes: 15,
            source: 'ai',
            exercises: [
              WorkoutExercise(
                itemId: 'item_1',
                slug: 'machine_chest_press',
                name: '器械推胸',
                sets: 2,
                repsMin: 10,
                repsMax: 10,
                restSeconds: 60,
                loadKg: 30,
                cue: '',
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('高位下拉 · 2/2'), findsOneWidget);
        final saved = await store.loadActiveSession();
        expect(saved, isNotNull);
        expect(saved!.plan.title, '上肢训练');
        expect(saved.plan.exercises.length, 2);
        expect(saved.currentExerciseIndex, 1);
        expect(saved.perExerciseLoadKg[0], 45.0);
      },
    );

    testWidgets(
      'keeps minimize/back unlocked during adjustment and ignores late response after exit',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final store = FitRelayStore();
        final completer = Completer<WorkoutPlan>();
        final api = _ControlledAdjustApiClient(
          store: store,
          completer: completer,
        );
        const plan = WorkoutPlan(
          id: 'plan_adjust_exit',
          title: '上肢训练',
          goalSummary: '退出不阻塞',
          coachMessage: '稳定',
          estimatedMinutes: 30,
          source: 'ai',
          exercises: [
            WorkoutExercise(
              itemId: 'item_1',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 3,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 40,
              cue: '',
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => WorkoutScreen(
                          plan: plan,
                          store: store,
                          apiClient: api,
                        ),
                      ),
                    ),
                    child: const Text('打开训练'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('打开训练'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('调整'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('只剩 15 分钟'));
        await tester.pumpAndSettle();
        expect(find.text('取消重排'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('workout_minimize_button')));
        await tester.pumpAndSettle();
        expect(find.byType(WorkoutScreen), findsNothing);
        expect(find.text('打开训练'), findsOneWidget);
        expect(ActiveWorkoutCoordinator.instance.minimizedSession, isNotNull);

        completer.complete(
          const WorkoutPlan(
            id: 'plan_adjust_late_after_exit',
            title: '退出后迟到计划',
            goalSummary: '',
            coachMessage: '',
            estimatedMinutes: 15,
            source: 'ai',
            exercises: [
              WorkoutExercise(
                itemId: 'item_1',
                slug: 'lat_pulldown',
                name: '高位下拉',
                sets: 2,
                repsMin: 10,
                repsMax: 10,
                restSeconds: 60,
                loadKg: 25,
                cue: '',
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        final saved = await store.loadActiveSession();
        expect(saved, isNotNull);
        expect(saved!.plan.title, '上肢训练');
        expect(saved.plan.exercises.single.slug, 'machine_chest_press');
      },
    );
  });

  group('reconcileLiveAdjustment unit edge cases', () {
    test(
      'preserves duplicate-slug slot identity on drop + intensity reduction without leaking completed flag',
      () {
        const legCurl = WorkoutExercise(
          itemId: 'slot_1',
          slug: 'machine_leg_curl',
          name: '坐姿腿弯举',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 75,
          loadKg: 25,
          cue: '',
        );
        const doneChest = WorkoutExercise(
          itemId: 'slot_2',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        );
        const undoneChest = WorkoutExercise(
          itemId: 'slot_3',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        );
        final reducedUndoneChest = undoneChest.copyWith(sets: 3, loadKg: 35);

        final state = reconcileLiveAdjustment(
          sentExercises: const [legCurl, doneChest, undoneChest],
          adjustedExercises: [doneChest, reducedUndoneChest],
          isLocalFallback: true,
          oldExerciseIndex: 0,
          oldCompletedIndices: const {1},
          oldCompletedSetsBySlot: const {1: 4},
          oldSetIndexByExercise: const {0: 2, 1: 4, 2: 1},
          oldLoadByExercise: const {0: 25.0, 1: 47.5, 2: 40.0},
          oldRepsByExercise: const {0: 15, 1: 10, 2: 12},
          oldRestByExercise: const {0: 60, 1: 120, 2: 90},
          oldSkippedIndices: const {},
        );

        expect(state.exercises.length, 2);
        // Slot 0 is completed doneChest (shifted 1 -> 0).
        expect(state.exercises[0].itemId, 'slot_2');
        expect(state.exercises[0].sets, 4);
        expect(state.completedSetsBySlot[0], 4);
        expect(state.setIndexByExercise[0], 4);
        expect(state.loadByExercise[0], 47.5);
        expect(state.repsByExercise[0], 10);
        expect(state.restByExercise[0], 120);

        // Slot 1 is uncompleted reducedUndoneChest (shifted 2 -> 1).
        expect(state.exercises[1].itemId, 'slot_3');
        expect(state.exercises[1].sets, 3);
        expect(state.completedSetsBySlot[1], isNull);
        expect(state.setIndexByExercise[1], 1);
        expect(state.loadByExercise[1], 35.0);
        expect(state.repsByExercise[1], 12);
        expect(state.restByExercise[1], 90);

        // Focus moves from dropped slot 0 to uncompleted slot 1.
        expect(state.exerciseIndex, 1);
        expect(state.currentExerciseChanged, isTrue);
      },
    );

    test(
      'falls back to earlier uncompleted slot when trailing current slot is dropped',
      () {
        const lat = WorkoutExercise(
          itemId: 'i1',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 35,
          cue: '',
        );
        const chest = WorkoutExercise(
          itemId: 'i2',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        );
        const legCurl = WorkoutExercise(
          itemId: 'i3',
          slug: 'machine_leg_curl',
          name: '坐姿腿弯举',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 75,
          loadKg: 25,
          cue: '',
        );

        final state = reconcileLiveAdjustment(
          sentExercises: const [lat, chest, legCurl],
          adjustedExercises: const [lat, chest],
          isLocalFallback: true,
          oldExerciseIndex: 2,
          oldCompletedIndices: const {1},
          oldCompletedSetsBySlot: const {1: 3},
          oldSetIndexByExercise: const {0: 1, 1: 3, 2: 2},
          oldLoadByExercise: const {0: 35.0, 1: 45.0, 2: 25.0},
          oldRepsByExercise: const {0: 12, 1: 10, 2: 12},
          oldRestByExercise: const {0: 90, 1: 60, 2: 75},
          oldSkippedIndices: const {},
        );

        // Must land on uncompleted slot 0 instead of completed slot 1.
        expect(state.exerciseIndex, 0);
        expect(state.loadByExercise[1], 45.0);
        expect(state.setIndexByExercise[1], 3);
      },
    );

    test(
      'handles remote response that renumbers itemIds after dropping leading slot without overwriting completed item',
      () {
        const legCurl = WorkoutExercise(
          itemId: 'item_1',
          slug: 'machine_leg_curl',
          name: '坐姿腿弯举',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 75,
          loadKg: 25,
          cue: '',
        );
        const chest = WorkoutExercise(
          itemId: 'item_2',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        );
        const lat = WorkoutExercise(
          itemId: 'item_3',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 35,
          cue: '',
        );

        // Remote AI dropped legCurl and renumbered remaining items as item_1/item_2.
        const remoteChest = WorkoutExercise(
          itemId: 'item_1',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 2,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 30,
          cue: '',
        );
        const remoteLat = WorkoutExercise(
          itemId: 'item_2',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 0,
          cue: '',
        );

        final state = reconcileLiveAdjustment(
          sentExercises: const [legCurl, chest, lat],
          adjustedExercises: const [remoteChest, remoteLat],
          isLocalFallback: false,
          oldExerciseIndex: 0,
          oldCompletedIndices: const {1},
          oldCompletedSetsBySlot: const {1: 3},
          oldSetIndexByExercise: const {0: 1, 1: 3, 2: 2},
          oldLoadByExercise: const {0: 25.0, 1: 45.0, 2: 37.5},
          oldRepsByExercise: const {0: 12, 1: 10, 2: 11},
          oldRestByExercise: const {0: 75, 1: 120, 2: 75},
          oldSkippedIndices: const {},
        );

        // Completed chest press keeps its original 3 sets and 45kg/10reps/120s.
        expect(state.exercises[0].slug, 'machine_chest_press');
        expect(state.exercises[0].sets, 3);
        expect(state.loadByExercise[0], 45.0);
        expect(state.repsByExercise[0], 10);
        expect(state.restByExercise[0], 120);
        expect(state.setIndexByExercise[0], 3);

        // Uncompleted lat pulldown keeps user's live load (37.5) when remote omits loadKg.
        expect(state.exercises[1].slug, 'lat_pulldown');
        expect(state.exercises[1].sets, 3);
        expect(state.loadByExercise[1], 37.5);
        expect(state.repsByExercise[1], 11);
        expect(state.restByExercise[1], 75);
        expect(state.setIndexByExercise[1], 2);
        expect(state.exerciseIndex, 1);
      },
    );

    test(
      'advances focus when shortening trims current exercise sets down to already completed count',
      () {
        const lat = WorkoutExercise(
          itemId: 'i1',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 35,
          cue: '',
        );
        const chest = WorkoutExercise(
          itemId: 'i2',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        );

        final trimmedLat = lat.copyWith(sets: 2);
        final state = reconcileLiveAdjustment(
          sentExercises: const [lat, chest],
          adjustedExercises: [trimmedLat, chest],
          isLocalFallback: true,
          oldExerciseIndex: 0,
          oldCompletedIndices: const {},
          oldCompletedSetsBySlot: const {0: 2},
          oldSetIndexByExercise: const {0: 3, 1: 1},
          oldLoadByExercise: const {0: 35.0, 1: 40.0},
          oldRepsByExercise: const {0: 12, 1: 12},
          oldRestByExercise: const {0: 90, 1: 90},
          oldSkippedIndices: const {},
        );

        expect(state.setIndexByExercise[0], lessThanOrEqualTo(2));
        expect(state.setIndexByExercise[0], 2);
        expect(state.exerciseIndex, 1);
        expect(state.currentExerciseChanged, isTrue);
      },
    );

    test(
      'preserves trailing in-progress state when remote keeps completed prefix ID and renumbers after drop',
      () {
        const chest = WorkoutExercise(
          itemId: 'item_1',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        );
        const legCurl = WorkoutExercise(
          itemId: 'item_2',
          slug: 'machine_leg_curl',
          name: '坐姿腿弯举',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 75,
          loadKg: 25,
          cue: '',
        );
        const lat = WorkoutExercise(
          itemId: 'item_3',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 35,
          cue: '',
        );

        // Remote kept completed prefix item_1, dropped legCurl (item_2),
        // and sequentially renumbered lat_pulldown from item_3 -> item_2.
        const remoteChest = WorkoutExercise(
          itemId: 'item_1',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 2,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 30,
          cue: '',
        );
        const remoteLat = WorkoutExercise(
          itemId: 'item_2',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 0,
          cue: '',
        );

        final state = reconcileLiveAdjustment(
          sentExercises: const [chest, legCurl, lat],
          adjustedExercises: const [remoteChest, remoteLat],
          isLocalFallback: false,
          oldExerciseIndex: 1,
          oldCompletedIndices: const {0},
          oldCompletedSetsBySlot: const {0: 3, 2: 1},
          oldSetIndexByExercise: const {0: 3, 1: 1, 2: 2},
          oldLoadByExercise: const {0: 45.0, 1: 25.0, 2: 37.5},
          oldRepsByExercise: const {0: 10, 1: 12, 2: 11},
          oldRestByExercise: const {0: 120, 1: 75, 2: 75},
          oldSkippedIndices: const {},
        );

        // Completed prefix keeps original sets and recorded load/reps/rest.
        expect(state.exercises[0].slug, 'machine_chest_press');
        expect(state.exercises[0].sets, 3);
        expect(state.completedSetsBySlot[0], 3);
        expect(state.setIndexByExercise[0], 3);
        expect(state.loadByExercise[0], 45.0);
        expect(state.repsByExercise[0], 10);
        expect(state.restByExercise[0], 120);

        // Renumbered lat_pulldown preserves its in-progress sets and live edits.
        expect(state.exercises[1].slug, 'lat_pulldown');
        expect(state.exercises[1].sets, 3);
        expect(state.completedSetsBySlot[1], 1);
        expect(state.setIndexByExercise[1], 2);
        expect(state.loadByExercise[1], 37.5);
        expect(state.repsByExercise[1], 11);
        expect(state.restByExercise[1], 75);
        expect(state.exerciseIndex, 1);
      },
    );

    test(
      'does not let replacement inherit another slot progress on local fallback, non-renumbered remote, or ambiguous duplicate slugs',
      () {
        const chest = WorkoutExercise(
          itemId: 'item_1',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        );
        const legCurl = WorkoutExercise(
          itemId: 'item_2',
          slug: 'machine_leg_curl',
          name: '坐姿腿弯举',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 75,
          loadKg: 25,
          cue: '',
        );
        const latInProgress = WorkoutExercise(
          itemId: 'item_3',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 35,
          cue: '',
        );
        const latExtra = WorkoutExercise(
          itemId: 'item_4',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 30,
          cue: '',
        );
        const row = WorkoutExercise(
          itemId: 'item_4',
          slug: 'seated_cable_row',
          name: '坐姿划船',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 30,
          cue: '',
        );
        const replacementLat = WorkoutExercise(
          itemId: 'item_2',
          slug: 'lat_pulldown',
          name: '高位下拉',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 30,
          cue: '',
        );

        // 1. Local fallback never renumbers; item_2 is an in-place replacement.
        final localState = reconcileLiveAdjustment(
          sentExercises: const [chest, legCurl, latInProgress],
          adjustedExercises: const [chest, replacementLat],
          isLocalFallback: true,
          oldExerciseIndex: 1,
          oldCompletedIndices: const {0},
          oldCompletedSetsBySlot: const {0: 3, 2: 1},
          oldSetIndexByExercise: const {0: 3, 1: 1, 2: 2},
          oldLoadByExercise: const {0: 45.0, 1: 25.0, 2: 37.5},
          oldRepsByExercise: const {0: 10, 1: 12, 2: 11},
          oldRestByExercise: const {0: 120, 1: 75, 2: 75},
          oldSkippedIndices: const {},
        );
        expect(localState.completedSetsBySlot[1], isNull);
        expect(localState.setIndexByExercise[1], 1);
        expect(localState.loadByExercise[1], 30.0);
        expect(localState.repsByExercise[1], 12);
        expect(localState.restByExercise[1], 90);

        // 2. Remote kept trailing item_4 unrenumbered -> item_2 is a replacement.
        final nonRenumberedRemote = reconcileLiveAdjustment(
          sentExercises: const [chest, legCurl, latInProgress, row],
          adjustedExercises: const [chest, replacementLat, row],
          isLocalFallback: false,
          oldExerciseIndex: 1,
          oldCompletedIndices: const {0},
          oldCompletedSetsBySlot: const {0: 3, 2: 1},
          oldSetIndexByExercise: const {0: 3, 1: 1, 2: 2, 3: 1},
          oldLoadByExercise: const {0: 45.0, 1: 25.0, 2: 37.5, 3: 30.0},
          oldRepsByExercise: const {0: 10, 1: 12, 2: 11, 3: 12},
          oldRestByExercise: const {0: 120, 1: 75, 2: 75, 3: 90},
          oldSkippedIndices: const {},
        );
        expect(nonRenumberedRemote.completedSetsBySlot[1], isNull);
        expect(nonRenumberedRemote.setIndexByExercise[1], 1);
        expect(nonRenumberedRemote.loadByExercise[1], 30.0);

        // 3. Replacement before an unshifted preserved slot must not inherit later progress.
        final beforePreserved = reconcileLiveAdjustment(
          sentExercises: const [
            WorkoutExercise(
              itemId: 'item_1',
              slug: 'machine_leg_curl',
              name: '坐姿腿弯举',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 75,
              loadKg: 25,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'item_2',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 3,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 40,
              cue: '',
            ),
            latInProgress,
          ],
          adjustedExercises: const [
            WorkoutExercise(
              itemId: 'item_1',
              slug: 'lat_pulldown',
              name: '高位下拉',
              sets: 3,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 30,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'item_2',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 3,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 40,
              cue: '',
            ),
          ],
          isLocalFallback: false,
          oldExerciseIndex: 0,
          oldCompletedIndices: const {1},
          oldCompletedSetsBySlot: const {1: 3, 2: 1},
          oldSetIndexByExercise: const {0: 1, 1: 3, 2: 2},
          oldLoadByExercise: const {0: 25.0, 1: 45.0, 2: 37.5},
          oldRepsByExercise: const {0: 12, 1: 10, 2: 11},
          oldRestByExercise: const {0: 75, 1: 120, 2: 75},
          oldSkippedIndices: const {},
        );
        expect(beforePreserved.completedSetsBySlot[0], isNull);
        expect(beforePreserved.setIndexByExercise[0], 1);
        expect(beforePreserved.loadByExercise[0], 30.0);

        // 4. Ambiguous duplicate slug in sentExercises must not guess progress.
        final ambiguousDuplicate = reconcileLiveAdjustment(
          sentExercises: const [chest, legCurl, latInProgress, latExtra],
          adjustedExercises: const [chest, replacementLat],
          isLocalFallback: false,
          oldExerciseIndex: 1,
          oldCompletedIndices: const {0},
          oldCompletedSetsBySlot: const {0: 3, 2: 1},
          oldSetIndexByExercise: const {0: 3, 1: 1, 2: 2, 3: 1},
          oldLoadByExercise: const {0: 45.0, 1: 25.0, 2: 37.5, 3: 30.0},
          oldRepsByExercise: const {0: 10, 1: 12, 2: 11, 3: 12},
          oldRestByExercise: const {0: 120, 1: 75, 2: 75, 3: 90},
          oldSkippedIndices: const {},
        );
        expect(ambiguousDuplicate.completedSetsBySlot[1], isNull);
        expect(ambiguousDuplicate.setIndexByExercise[1], 1);
        expect(ambiguousDuplicate.loadByExercise[1], 30.0);
      },
    );

    test(
      'preserves live load on remote reduce_intensity when suggested_load_kg is omitted while adopting explicit reductions',
      () {
        const chest = WorkoutExercise(
          itemId: 'item_1',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 4,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        );

        LiveAdjustmentState run(
          WorkoutExercise adjusted, {
          required bool isLocalFallback,
        }) => reconcileLiveAdjustment(
          sentExercises: const [chest],
          adjustedExercises: [adjusted],
          isLocalFallback: isLocalFallback,
          oldExerciseIndex: 0,
          oldCompletedIndices: const {},
          oldCompletedSetsBySlot: const {0: 1},
          oldSetIndexByExercise: const {0: 2},
          oldLoadByExercise: const {0: 42.5},
          oldRepsByExercise: const {0: 12},
          oldRestByExercise: const {0: 90},
          oldSkippedIndices: const {},
        );

        // Remote AI reduced sets and omitted suggested_load_kg (deserialized as 0).
        final remoteOmitted = run(
          chest.copyWith(sets: 3, loadKg: 0),
          isLocalFallback: false,
        );
        expect(remoteOmitted.exercises.single.sets, 3);
        expect(remoteOmitted.loadByExercise[0], 42.5);

        // Remote AI explicitly lowered load to a positive value.
        final remoteLowered = run(
          chest.copyWith(sets: 3, loadKg: 32.5),
          isLocalFallback: false,
        );
        expect(remoteLowered.loadByExercise[0], 32.5);

        // Local fallback explicitly reduced load (even down to 0 kg).
        final localReduced = run(
          chest.copyWith(sets: 3, loadKg: 0),
          isLocalFallback: true,
        );
        expect(localReduced.loadByExercise[0], 0.0);
      },
    );

    test(
      'out-of-order trailing completion + local shorten remaps completed tail and focuses remaining uncompleted slot',
      () async {
        const plan = WorkoutPlan(
          id: 'plan_tail_done_shorten',
          title: '全身训练',
          goalSummary: '乱序完成缩短回归',
          coachMessage: '稳定',
          estimatedMinutes: 48,
          source: 'local_fallback',
          exercises: [
            WorkoutExercise(
              itemId: 'i1',
              slug: 'leg_press',
              name: '腿举',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 60,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'i2',
              slug: 'machine_chest_press',
              name: '器械推胸',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 40,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'i3',
              slug: 'machine_leg_curl',
              name: '坐姿腿弯举',
              sets: 4,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 25,
              cue: '',
            ),
            WorkoutExercise(
              itemId: 'i4',
              slug: 'lat_pulldown',
              name: '高位下拉',
              sets: 3,
              repsMin: 12,
              repsMax: 12,
              restSeconds: 90,
              loadKg: 35,
              cue: '',
            ),
          ],
        );

        final adjusted = await const LocalWorkoutPlanner().adjust(
          plan,
          const WorkoutAdjustmentRequest(type: 'shorten', remainingMinutes: 10),
          completedExerciseIndices: const {3},
        );
        final state = reconcileLiveAdjustment(
          sentExercises: plan.exercises,
          adjustedExercises: adjusted.exercises,
          isLocalFallback: true,
          oldExerciseIndex: 2,
          oldCompletedIndices: const {3},
          oldCompletedSetsBySlot: const {0: 1, 3: 3},
          oldSetIndexByExercise: const {0: 2, 1: 1, 2: 1, 3: 3},
          oldLoadByExercise: const {0: 65.0, 1: 40.0, 2: 25.0, 3: 42.5},
          oldRepsByExercise: const {0: 11, 1: 12, 2: 12, 3: 10},
          oldRestByExercise: const {0: 75, 1: 90, 2: 90, 3: 120},
          oldSkippedIndices: const {},
        );

        expect(state.exercises.map((e) => e.itemId).toList(), ['i1', 'i4']);
        expect(
          estimatePlanMinutes([state.exercises[0]]),
          lessThanOrEqualTo(10),
        );
        // Focus moves from dropped slot 2 to uncompleted slot 0.
        expect(state.exerciseIndex, 0);
        expect(state.completedSetsBySlot[0], 1);
        expect(state.loadByExercise[0], 65.0);
        expect(state.repsByExercise[0], 11);
        expect(state.restByExercise[0], 75);
        // Completed trailing exercise shifted 3 -> 1 with recorded state intact.
        expect(state.exercises[1].sets, 3);
        expect(state.completedSetsBySlot[1], 3);
        expect(state.setIndexByExercise[1], 3);
        expect(state.loadByExercise[1], 42.5);
        expect(state.repsByExercise[1], 10);
        expect(state.restByExercise[1], 120);
      },
    );

    test(
      'matchPreservedCompletedSlots stays consistent with reconcileLiveAdjustment across renumbering, local fallback, missing IDs, duplicate IDs, and same-slug slots',
      () {
        const legCurl = WorkoutExercise(
          itemId: 'item_1',
          slug: 'machine_leg_curl',
          name: '坐姿腿弯举',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 75,
          loadKg: 25,
          cue: '',
        );
        const legPressDone = WorkoutExercise(
          itemId: 'item_2',
          slug: 'leg_press',
          name: '腿举',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 60,
          cue: '',
        );
        const chest = WorkoutExercise(
          itemId: 'item_3',
          slug: 'machine_chest_press',
          name: '器械推胸',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 40,
          cue: '',
        );
        const renumberedLegPress = WorkoutExercise(
          itemId: 'item_1',
          slug: 'leg_press',
          name: '腿举',
          sets: 2,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 50,
          cue: '',
        );

        // 1. Remote sequential renumbering vs local fallback in-place replacement.
        final remotePreserved = matchPreservedCompletedSlots(
          sentExercises: const [legCurl, legPressDone],
          adjustedExercises: const [renumberedLegPress],
          oldCompletedIndices: const {1},
          isLocalFallback: false,
        );
        final localPreserved = matchPreservedCompletedSlots(
          sentExercises: const [legCurl, legPressDone],
          adjustedExercises: const [renumberedLegPress],
          oldCompletedIndices: const {1},
          isLocalFallback: true,
        );
        expect(remotePreserved, {0});
        expect(localPreserved, isEmpty);

        final remoteReconciled = reconcileLiveAdjustment(
          sentExercises: const [legCurl, legPressDone],
          adjustedExercises: const [renumberedLegPress],
          isLocalFallback: false,
          oldExerciseIndex: 0,
          oldCompletedIndices: const {1},
          oldCompletedSetsBySlot: const {1: 3},
          oldSetIndexByExercise: const {0: 1, 1: 3},
          oldLoadByExercise: const {0: 25.0, 1: 65.0},
          oldRepsByExercise: const {0: 12, 1: 10},
          oldRestByExercise: const {0: 75, 1: 90},
          oldSkippedIndices: const {},
        );
        final localReconciled = reconcileLiveAdjustment(
          sentExercises: const [legCurl, legPressDone],
          adjustedExercises: const [renumberedLegPress],
          isLocalFallback: true,
          oldExerciseIndex: 0,
          oldCompletedIndices: const {1},
          oldCompletedSetsBySlot: const {1: 3},
          oldSetIndexByExercise: const {0: 1, 1: 3},
          oldLoadByExercise: const {0: 25.0, 1: 65.0},
          oldRepsByExercise: const {0: 12, 1: 10},
          oldRestByExercise: const {0: 75, 1: 90},
          oldSkippedIndices: const {},
        );
        expect(remoteReconciled.completedSetsBySlot[0], 3);
        expect(localReconciled.completedSetsBySlot[0], isNull);

        // 2. Duplicate item_id: exclusive 1-to-1 same-slug match only.
        expect(
          matchPreservedCompletedSlots(
            sentExercises: const [legPressDone, chest],
            adjustedExercises: [
              legPressDone.copyWith(),
              legPressDone.copyWith(),
            ],
            oldCompletedIndices: const {0},
          ),
          {0},
        );
        expect(
          matchPreservedCompletedSlots(
            sentExercises: const [legPressDone, chest],
            adjustedExercises: [
              legCurl.copyWith(itemId: 'item_2'),
              legPressDone.copyWith(),
            ],
            oldCompletedIndices: const {0},
          ),
          {1},
        );

        // 3. Omitted item_id: at most one slot matches the completed slot.
        const omittedLegPress = WorkoutExercise(
          slug: 'leg_press',
          name: '腿举',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 60,
          cue: '',
        );
        expect(
          matchPreservedCompletedSlots(
            sentExercises: const [legPressDone, chest],
            adjustedExercises: const [omittedLegPress, omittedLegPress],
            oldCompletedIndices: const {0},
          ),
          {0},
        );

        // 4. Same slug across two slots: completed slot 0 vs uncompleted slot 1.
        const legPressSlot1 = WorkoutExercise(
          itemId: 'item_1',
          slug: 'leg_press',
          name: '腿举',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 60,
          cue: '',
        );
        const legPressSlot2 = WorkoutExercise(
          itemId: 'item_2',
          slug: 'leg_press',
          name: '腿举',
          sets: 3,
          repsMin: 12,
          repsMax: 12,
          restSeconds: 90,
          loadKg: 55,
          cue: '',
        );
        expect(
          matchPreservedCompletedSlots(
            sentExercises: const [legPressSlot1, legPressSlot2, chest],
            adjustedExercises: const [legPressSlot2, chest],
            oldCompletedIndices: const {0},
          ),
          isEmpty,
        );
        expect(
          matchPreservedCompletedSlots(
            sentExercises: const [legPressSlot1, legPressSlot2, chest],
            adjustedExercises: const [legPressSlot1, legPressSlot2, chest],
            oldCompletedIndices: const {0},
          ),
          {0},
        );
      },
    );
  });
}
