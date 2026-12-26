import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/course_packs/course_packs_screen.dart';
import 'package:suilian_ai/features/summary/summary_screen.dart';
import 'package:suilian_ai/models/coach_memory.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/exercise_preset.dart';
import 'package:suilian_ai/models/user_profile.dart';
import 'package:suilian_ai/models/workout_plan.dart';
import 'package:suilian_ai/models/workout_record.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';
import 'package:suilian_ai/widgets/coach_companion.dart';

class _ControlledSummaryStore extends FitRelayStore {
  _ControlledSummaryStore({this.remoteSyncEnabled = false});

  bool remoteSyncEnabled;
  @override
  bool get hasRemoteSync => remoteSyncEnabled;

  Completer<Map<String, ExerciseCapability>>? loadCapabilitiesGate;
  Completer<void>? saveWorkoutGate;
  Completer<UserProfile>? loadProfileGate;
  Completer<Map<String, ExerciseTrainingPreset>>? loadPresetsGate;
  Completer<void>? saveCoursePackGate;

  final Completer<void> saveWorkoutStarted = Completer<void>();
  final Completer<void> saveCoursePackStarted = Completer<void>();

  int saveWorkoutCalls = 0;
  int clearActiveSessionCalls = 0;
  int updateRecordSummaryCalls = 0;
  int clearCachedCoachGreetingCalls = 0;
  int saveMemoryCalls = 0;
  int deleteRecordCalls = 0;
  int saveCoursePackCalls = 0;

  @override
  Future<Map<String, ExerciseCapability>> loadCapabilities() async {
    final gate = loadCapabilitiesGate;
    if (gate != null) return gate.future;
    return super.loadCapabilities();
  }

  @override
  Future<UserProfile> loadProfile() async {
    final gate = loadProfileGate;
    if (gate != null) return gate.future;
    return super.loadProfile();
  }

  @override
  Future<Map<String, ExerciseTrainingPreset>> loadExercisePresets() async {
    final gate = loadPresetsGate;
    if (gate != null) return gate.future;
    return super.loadExercisePresets();
  }

  @override
  Future<void> saveWorkoutAndDeriveStats(WorkoutRecord record) async {
    saveWorkoutCalls++;
    if (!saveWorkoutStarted.isCompleted) {
      saveWorkoutStarted.complete();
    }
    final gate = saveWorkoutGate;
    if (gate != null) {
      await gate.future;
      return;
    }
    await super.saveWorkoutAndDeriveStats(record);
  }

  @override
  Future<void> clearActiveSession() async {
    clearActiveSessionCalls++;
    await super.clearActiveSession();
  }

  @override
  Future<void> updateRecordSummary({
    required String recordId,
    String? headline,
    String? factualMessage,
    String? moodTag,
    String? selfNote,
    String? coachComment,
  }) async {
    updateRecordSummaryCalls++;
    await super.updateRecordSummary(
      recordId: recordId,
      headline: headline,
      factualMessage: factualMessage,
      moodTag: moodTag,
      selfNote: selfNote,
      coachComment: coachComment,
    );
  }

  @override
  Future<void> clearCachedCoachGreeting() async {
    clearCachedCoachGreetingCalls++;
    await super.clearCachedCoachGreeting();
  }

  @override
  Future<void> saveMemory(CoachMemory memory) async {
    saveMemoryCalls++;
    await super.saveMemory(memory);
  }

  @override
  Future<void> deleteRecord(String recordId) async {
    deleteRecordCalls++;
    await super.deleteRecord(recordId);
  }

  @override
  Future<WorkoutCoursePack> saveCoursePack(WorkoutCoursePack pack) async {
    saveCoursePackCalls++;
    if (!saveCoursePackStarted.isCompleted) {
      saveCoursePackStarted.complete();
    }
    final gate = saveCoursePackGate;
    if (gate != null) {
      await gate.future;
      return pack;
    }
    return super.saveCoursePack(pack);
  }
}

class _DelayedSummaryApi extends ApiClient {
  _DelayedSummaryApi({required super.store, required this.onSummary})
    : super(
        baseUrl: 'https://summary-epoch.test',
        client: MockClient((_) async => http.Response('{}', 503)),
      );
  final Future<Map<String, dynamic>> Function() onSummary;
  @override
  Future<Map<String, dynamic>> createSummary({
    required int seconds,
    required int completedSets,
    Map<String, double> muscleCoverage = const {},
    int skippedItems = 0,
    int cardioMinutes = 0,
    List<Map<String, String>> comparableHistory = const [],
    List<String> notes = const [],
    String? moodTag,
    String? selfNote,
    String? planTitle,
  }) => onSummary();
}

void main() {
  const activeSessionKey = 'active_workout_session_v1';
  const sampleExercise = WorkoutExercise(
    itemId: 'item_1',
    slug: 'machine_chest_press',
    name: '器械推胸',
    sets: 4,
    repsMin: 12,
    repsMax: 12,
    restSeconds: 90,
    loadKg: 40,
    cue: '沉肩',
  );
  const sampleLogs = [
    CompletedSetLog(
      exerciseSlug: 'machine_chest_press',
      exerciseName: '器械推胸',
      setIndex: 1,
      loadKg: 40,
      reps: 12,
      completedAtMs: 1000,
    ),
  ];

  Future<void> activate(String key) async {
    await AccountPreferences.activateForLogin(
      await SharedPreferences.getInstance(),
      origin: 'https://summary-epoch.test',
      apiKey: key,
    );
  }

  Future<void> seedActiveSessionMarker(String marker) async {
    final prefs = await AccountPreferences.resolve();
    await prefs.setString(activeSessionKey, marker);
  }

  Future<String?> readActiveSessionMarker() async {
    final prefs = await AccountPreferences.resolve();
    return prefs.getString(activeSessionKey);
  }

  ApiClient offlineApiClient(FitRelayStore store, {VoidCallback? onRequest}) =>
      ApiClient(
        baseUrl: 'https://offline.fitrelay.test',
        store: store,
        client: MockClient((_) async {
          onRequest?.call();
          return http.Response('{}', 503);
        }),
      );

  Future<void> prepare(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await activate('account-a');
  });

  group('SummaryScreen _persistAndSummarize epoch guards', () {
    testWidgets(
      'account switch while loadCapabilities is pending aborts persistence, active-session clear, PRs, and summary call',
      (tester) async {
        await prepare(tester);
        final store = _ControlledSummaryStore()
          ..loadCapabilitiesGate = Completer<Map<String, ExerciseCapability>>();
        var apiCalls = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              completedAt: DateTime(2026, 12, 26, 10),
              completedSetsByExercise: const {'machine_chest_press': 4},
              setLogs: sampleLogs,
              performedExercises: const [sampleExercise],
              store: store,
              apiClient: offlineApiClient(store, onRequest: () => apiCalls++),
            ),
          ),
        );
        await tester.pump();

        await activate('account-b');
        await seedActiveSessionMarker('account-b-active');

        store.loadCapabilitiesGate!.complete(const {
          'machine_chest_press': ExerciseCapability(
            exerciseSlug: 'machine_chest_press',
            lastLoadKg: 30,
            lastReps: 12,
            consecutiveEasyCount: 0,
            confidence: 0.8,
            lastPerformedAtMs: 500,
          ),
        });
        await tester.pumpAndSettle();

        expect(store.saveWorkoutCalls, 0);
        expect(store.clearActiveSessionCalls, 0);
        expect(store.updateRecordSummaryCalls, 0);
        expect(apiCalls, 0);
        expect(await store.loadRecords(), isEmpty);
        expect(await readActiveSessionMarker(), 'account-b-active');
        expect(find.textContaining('新纪录'), findsNothing);
      },
    );

    testWidgets(
      'account switch while saveWorkoutAndDeriveStats is pending does not clear new account active session or call summary API',
      (tester) async {
        await prepare(tester);
        final store = _ControlledSummaryStore()
          ..saveWorkoutGate = Completer<void>();
        var apiCalls = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              completedAt: DateTime(2026, 12, 26, 11),
              completedSetsByExercise: const {'machine_chest_press': 4},
              setLogs: sampleLogs,
              store: store,
              apiClient: offlineApiClient(store, onRequest: () => apiCalls++),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(store.saveWorkoutStarted.isCompleted, isTrue);

        await activate('account-b');
        await seedActiveSessionMarker('account-b-active');

        store.saveWorkoutGate!.complete();
        await tester.pumpAndSettle();

        expect(store.saveWorkoutCalls, 1);
        expect(store.clearActiveSessionCalls, 0);
        expect(store.updateRecordSummaryCalls, 0);
        expect(apiCalls, 0);
        expect(await readActiveSessionMarker(), 'account-b-active');
      },
    );

    testWidgets(
      'account switch while remote createSummary is pending blocks UI update and updateRecordSummary on new account',
      (tester) async {
        await prepare(tester);
        final store = _ControlledSummaryStore();
        final summaryRequestStarted = Completer<void>();
        final summaryResponseGate = Completer<Map<String, dynamic>>();
        final completedAt = DateTime(2026, 12, 26, 12);
        final sharedRecordId = 'workout_${completedAt.millisecondsSinceEpoch}';

        final apiClient = _DelayedSummaryApi(
          store: store,
          onSummary: () {
            if (!summaryRequestStarted.isCompleted) {
              summaryRequestStarted.complete();
            }
            return summaryResponseGate.future;
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              completedAt: completedAt,
              completedSetsByExercise: const {'machine_chest_press': 4},
              setLogs: sampleLogs,
              store: store,
              apiClient: apiClient,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(summaryRequestStarted.isCompleted, isTrue);
        expect(store.saveWorkoutCalls, 1);
        expect(store.clearActiveSessionCalls, 1);

        await activate('account-b');
        await FitRelayStore().saveWorkoutAndDeriveStats(
          WorkoutRecord(
            id: sharedRecordId,
            completedAt: completedAt,
            durationSeconds: 900,
            completedSets: 2,
            completedSetsByExercise: const {'leg_press': 2},
            headline: '账号B原标题',
            factualMessage: '账号B原复盘',
          ),
        );

        summaryResponseGate.complete({
          'headline': '账号A云端标题',
          'factual_message': '账号A云端复盘',
          'coach_comment': '账号A云端点评',
          'memory_candidates': [
            {
              'memory_type': 'preference',
              'content': '账号A云端记忆',
              'confidence': 0.9,
            },
          ],
        });
        await tester.pumpAndSettle();

        expect(store.updateRecordSummaryCalls, 0);
        expect(find.text('账号A云端标题'), findsNothing);
        expect(find.text('账号A云端点评'), findsNothing);
        expect(find.text('账号A云端记忆'), findsNothing);

        final accountBRecords = await store.loadRecords();
        expect(accountBRecords.single.headline, '账号B原标题');
        expect(accountBRecords.single.factualMessage, '账号B原复盘');
      },
    );

    testWidgets(
      'rapidly leaving SummaryScreen on the same account still persists workout and clears active session',
      (tester) async {
        await prepare(tester);
        await seedActiveSessionMarker('account-a-active');
        final store = _ControlledSummaryStore()
          ..loadCapabilitiesGate = Completer<Map<String, ExerciseCapability>>();
        var apiCalls = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              completedAt: DateTime(2026, 12, 26, 13),
              completedSetsByExercise: const {'machine_chest_press': 4},
              setLogs: sampleLogs,
              store: store,
              apiClient: offlineApiClient(store, onRequest: () => apiCalls++),
            ),
          ),
        );
        await tester.pump();

        // Pop / unmount before loadCapabilities finishes, without switching account.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        store.loadCapabilitiesGate!.complete(const {});
        await tester.pumpAndSettle();

        expect(store.saveWorkoutCalls, 1);
        expect(store.clearActiveSessionCalls, 1);
        expect(apiCalls, 0);
        expect(await readActiveSessionMarker(), isNull);
        final saved = await store.loadRecords();
        expect(saved, hasLength(1));
        expect(saved.single.completedSets, 4);
      },
    );
  });

  group('SummaryScreen review, reflection, memory, delete, and close guards', () {
    testWidgets(
      'pending _buildNextPlanHints does not display new account profile limitation after switch',
      (tester) async {
        await prepare(tester);
        final store = _ControlledSummaryStore()
          ..loadProfileGate = Completer<UserProfile>();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              saveRecord: false,
              reviewOnly: true,
              completedSetsByExercise: const {'machine_chest_press': 4},
              setLogs: sampleLogs,
              store: store,
              apiClient: offlineApiClient(store),
            ),
          ),
        );
        await tester.pump();

        await activate('account-b');
        store.loadProfileGate!.complete(UserProfile(limitation: '账号B右膝不适'));
        await tester.pumpAndSettle();

        expect(find.textContaining('账号B右膝不适'), findsNothing);
      },
    );

    testWidgets(
      'account switch invalidates mood sticker, self-note sheet, remote reflection refresh, and memory confirmation',
      (tester) async {
        await prepare(tester);
        final store = _ControlledSummaryStore(remoteSyncEnabled: true);
        final summaryResponses = <Completer<Map<String, dynamic>>>[];
        final firstRequestStarted = Completer<void>();
        final secondRequestStarted = Completer<void>();
        final apiClient = _DelayedSummaryApi(
          store: store,
          onSummary: () {
            final completer = Completer<Map<String, dynamic>>();
            summaryResponses.add(completer);
            if (summaryResponses.length == 1 &&
                !firstRequestStarted.isCompleted) {
              firstRequestStarted.complete();
            } else if (summaryResponses.length == 2 &&
                !secondRequestStarted.isCompleted) {
              secondRequestStarted.complete();
            }
            return completer.future;
          },
        );

        final completedAt = DateTime(2026, 12, 26, 14);
        final recordId = 'workout_${completedAt.millisecondsSinceEpoch}';

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              completedAt: completedAt,
              completedSetsByExercise: const {'machine_chest_press': 4},
              setLogs: sampleLogs,
              store: store,
              apiClient: apiClient,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(firstRequestStarted.isCompleted, isTrue);
        expect(summaryResponses, hasLength(1));

        // Return initial summary with a memory candidate on Account A.
        summaryResponses.first.complete({
          'headline': '账号A标题',
          'factual_message': '账号A复盘',
          'coach_comment': '账号A初始点评',
          'memory_candidates': [
            {
              'memory_type': 'preference',
              'content': '账号A候选记忆',
              'confidence': 0.85,
            },
          ],
        });
        await tester.pumpAndSettle();
        expect(find.text('账号A候选记忆'), findsOneWidget);
        final initialUpdateCalls = store.updateRecordSummaryCalls;

        // Start a mood reflection refresh on Account A; hold remote response.
        final firstMood = find.text(WorkoutMoodSticker.values.first.label);
        await tester.ensureVisible(firstMood);
        await tester.tap(firstMood);
        await tester.pump();
        await tester.pump();
        expect(secondRequestStarted.isCompleted, isTrue);
        expect(summaryResponses, hasLength(2));
        final updatesAfterMoodWrite = store.updateRecordSummaryCalls;
        final greetingClearsAfterMood = store.clearCachedCoachGreetingCalls;

        // Open self-note sheet before switching accounts.
        final selfNoteTrigger = find.textContaining('给下次自己留张小纸条');
        await tester.ensureVisible(selfNoteTrigger);
        await tester.tap(selfNoteTrigger);
        await tester.pumpAndSettle();

        // Switch to Account B and seed a same-ID record.
        await activate('account-b');
        await FitRelayStore().saveWorkoutAndDeriveStats(
          WorkoutRecord(
            id: recordId,
            completedAt: completedAt,
            durationSeconds: 600,
            completedSets: 2,
            completedSetsByExercise: const {'leg_press': 2},
            headline: '账号B记录',
            factualMessage: '账号B复盘',
          ),
        );

        // Complete the stale reflection HTTP response from Account A.
        summaryResponses[1].complete({'coach_comment': '账号A延迟新点评'});
        await tester.pump();

        // Submit the already-open self-note sheet after switching accounts.
        await tester.enterText(find.byType(TextField), '旧账号延迟纸条');
        await tester.tap(find.text('贴好纸条'));
        await tester.pumpAndSettle();

        expect(store.updateRecordSummaryCalls, updatesAfterMoodWrite);
        expect(store.clearCachedCoachGreetingCalls, greetingClearsAfterMood);
        expect(updatesAfterMoodWrite, greaterThan(initialUpdateCalls));
        expect(find.text('账号A延迟新点评'), findsNothing);
        expect(find.text('旧账号延迟纸条'), findsNothing);

        // Confirming a memory candidate after account switch must not save to Account B.
        final confirmBtn = find.text('记住');
        await tester.ensureVisible(confirmBtn);
        await tester.tap(confirmBtn);
        await tester.pumpAndSettle();
        expect(store.saveMemoryCalls, 0);
        expect(await store.loadMemories(), isEmpty);

        // Selecting another mood sticker after switch must be ignored.
        final lastMood = find.text(WorkoutMoodSticker.values.last.label);
        await tester.ensureVisible(lastMood);
        await tester.tap(lastMood);
        await tester.pumpAndSettle();
        expect(summaryResponses, hasLength(2));
        expect(store.updateRecordSummaryCalls, updatesAfterMoodWrite);

        final accountBRecords = await store.loadRecords();
        expect(accountBRecords.single.headline, '账号B记录');
        expect(accountBRecords.single.coachComment, isNull);
        expect(accountBRecords.single.selfNote, isNull);
      },
    );

    testWidgets(
      'account switch blocks open delete dialog and close buttons on review SummaryScreen',
      (tester) async {
        await prepare(tester);
        final store = _ControlledSummaryStore();
        final completedAt = DateTime(2026, 12, 26, 15);
        final record = WorkoutRecord(
          id: 'workout_shared_delete',
          completedAt: completedAt,
          durationSeconds: 1200,
          completedSets: 4,
          completedSetsByExercise: const {'machine_chest_press': 4},
          headline: '账号A旧记录',
          factualMessage: '已完成',
          setLogs: sampleLogs,
        );

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            navigatorKey: navKey,
            home: const Scaffold(body: Text('RootPage')),
          ),
        );
        unawaited(
          navKey.currentState!.push<bool>(
            MaterialPageRoute(
              builder: (_) => SummaryScreen.fromRecord(
                record,
                store: store,
                apiClient: offlineApiClient(store),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SummaryScreen), findsOneWidget);

        // Open delete confirmation dialog on Account A.
        await tester.tap(find.text('删除'));
        await tester.pumpAndSettle();
        expect(find.text('删除这条训练记录？'), findsOneWidget);

        // Switch to Account B and save a record with the same ID.
        await activate('account-b');
        await FitRelayStore().saveWorkoutAndDeriveStats(
          WorkoutRecord(
            id: 'workout_shared_delete',
            completedAt: completedAt,
            durationSeconds: 800,
            completedSets: 3,
            completedSetsByExercise: const {'leg_press': 3},
            headline: '账号B记录',
            factualMessage: '保留',
          ),
        );

        // Confirm delete inside the stale dialog.
        await tester.tap(find.text('删除').last);
        await tester.pumpAndSettle();

        expect(store.deleteRecordCalls, 0);
        expect((await store.loadRecords()).single.headline, '账号B记录');
        expect(find.byType(SummaryScreen), findsOneWidget);

        // Close buttons must be no-ops when the session epoch is stale.
        await tester.tap(find.text('训练记录'));
        await tester.pumpAndSettle();
        expect(find.byType(SummaryScreen), findsOneWidget);

        await tester.tap(find.text('返回'));
        await tester.pumpAndSettle();
        expect(find.byType(SummaryScreen), findsOneWidget);

        // Also verify non-review close ("完成，回到首页") is blocked when stale.
        await activate('account-a');
        unawaited(
          navKey.currentState!.push<void>(
            MaterialPageRoute(
              builder: (_) => SummaryScreen(
                completedSets: 4,
                durationSeconds: 1200,
                saveRecord: false,
                completedSetsByExercise: const {'machine_chest_press': 4},
                store: store,
                apiClient: offlineApiClient(store),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('完成，回到首页'), findsOneWidget);
        await activate('account-b');
        await tester.tap(find.text('完成，回到首页'));
        await tester.pumpAndSettle();
        expect(find.text('完成，回到首页'), findsOneWidget);
      },
    );
  });

  group('Save course pack sheet & SummaryScreen _saveAsCoursePack epoch guards', () {
    testWidgets(
      'account switch while SummaryScreen._saveAsCoursePack awaits presets prevents opening sheet',
      (tester) async {
        await prepare(tester);
        final store = _ControlledSummaryStore()
          ..loadPresetsGate = Completer<Map<String, ExerciseTrainingPreset>>();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              saveRecord: false,
              completedSetsByExercise: const {'machine_chest_press': 4},
              performedExercises: const [sampleExercise],
              store: store,
              apiClient: offlineApiClient(store),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('存为课程包'));
        await tester.pump();

        await activate('account-b');
        store.loadPresetsGate!.complete(const {});
        await tester.pumpAndSettle();

        expect(find.text('保存为课程包'), findsNothing);
        expect(store.saveCoursePackCalls, 0);
      },
    );

    testWidgets(
      '_SaveCoursePackSheet blocks submit when account switches before tap or during feedback animation',
      (tester) async {
        await prepare(tester);
        final store = _ControlledSummaryStore();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              saveRecord: false,
              planTitle: '账号A推胸',
              completedSetsByExercise: const {'machine_chest_press': 4},
              performedExercises: const [sampleExercise],
              store: store,
              apiClient: offlineApiClient(store),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Case 1: switch before tapping save button.
        await tester.tap(find.text('存为课程包'));
        await tester.pumpAndSettle();
        expect(find.text('保存为课程包'), findsOneWidget);

        await activate('account-b');
        await tester.tap(find.text('保存课程包'));
        await tester.pumpAndSettle();

        expect(store.saveCoursePackCalls, 0);
        expect(await store.loadCoursePacks(), isEmpty);
        expect(find.text('已存课程包 ✓'), findsNothing);

        // Case 2: switch mid-animation (after validate, before _save runs).
        await activate('account-a');
        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            navigatorKey: navKey,
            home: const Scaffold(body: SizedBox.shrink()),
          ),
        );
        await tester.pumpAndSettle();

        unawaited(
          showSaveCoursePackSheet(
            navKey.currentContext!,
            store: store,
            exercises: const [sampleExercise],
            suggestedName: '账号A课程包',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('保存课程包'));
        await tester.pump(const Duration(milliseconds: 200));

        await activate('account-b');
        await tester.pumpAndSettle();

        expect(store.saveCoursePackCalls, 0);
        expect(await store.loadCoursePacks(), isEmpty);
      },
    );

    testWidgets(
      '_SaveCoursePackSheet does not pop or mark saved when account switches while saveCoursePack is in flight',
      (tester) async {
        await prepare(tester);
        final store = _ControlledSummaryStore()
          ..saveCoursePackGate = Completer<void>();

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: SummaryScreen(
              completedSets: 4,
              durationSeconds: 1200,
              saveRecord: false,
              planTitle: '账号A推胸',
              completedSetsByExercise: const {'machine_chest_press': 4},
              performedExercises: const [sampleExercise],
              store: store,
              apiClient: offlineApiClient(store),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('存为课程包'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('保存课程包'));
        await tester.pumpAndSettle();
        expect(store.saveCoursePackStarted.isCompleted, isTrue);
        expect(store.saveCoursePackCalls, 1);

        await activate('account-b');
        store.saveCoursePackGate!.complete();
        await tester.pumpAndSettle();

        expect(find.text('保存为课程包'), findsOneWidget);
        expect(find.text('已存课程包 ✓'), findsNothing);
        expect(find.textContaining('已保存课程包'), findsNothing);
        expect(await store.loadCoursePacks(), isEmpty);
      },
    );
  });
}
