import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/features/course_packs/course_import_screen.dart';
import 'package:suilian_ai/features/course_packs/course_packs_screen.dart';
import 'package:suilian_ai/features/course_packs/import_movement_editor.dart';
import 'package:suilian_ai/features/plan/plan_screen.dart'
    show applyTimedStrengthAdjustment;
import 'package:suilian_ai/models/course_import.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/course_pack_filter.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/course_photo.dart';
import 'package:suilian_ai/services/local_store.dart';
import 'package:suilian_ai/theme/app_theme.dart';

const _screenshot = {
  'packs': [
    {
      'name': '上肢训练',
      'exercises': [
        {
          'name': '哑铃卧推',
          'muscle': '胸部',
          'kind': 'strength',
          'sets': 3,
          'reps_min': 8,
          'reps_max': 12,
          'load_kg': 12.5,
          'rest_seconds': 60,
          'note': '每只',
        },
        {
          'name': '教练自编支撑',
          'muscle': '核心',
          'kind': 'hold',
          'sets': 2,
          'duration_seconds': 45,
          'load_kg': -1,
          'rest_seconds': -1,
        },
      ],
    },
    {
      'name': '单车课',
      'exercises': [
        {
          'name': '动感单车',
          'muscle': '有氧',
          'kind': 'cardio',
          'sets': 1,
          'duration_seconds': 905,
        },
      ],
    },
  ],
};

class _Client extends ApiClient {
  int calls = 0;
  final deferred = Completer<List<ImportDraft>>();
  bool wait = false;
  bool fail = false;
  @override
  Future<List<ImportDraft>> recognizeCourses({
    required String text,
    required List<String> jpegImages,
  }) async {
    calls++;
    if (wait) return deferred.future;
    if (fail) throw const ApiException('没有识别到动作', 422);
    return ImportDraft.parse(_screenshot);
  }
}

Future<void> _open(
  WidgetTester tester,
  FitRelayStore store,
  _Client api, {
  double width = 390,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.dark,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push<int>(
              MaterialPageRoute(
                builder: (_) => CourseImportScreen(client: api, store: store),
              ),
            ),
            child: const Text('导入'),
          ),
        ),
      ),
    ),
  );
  await _tap(tester, '导入');
  await tester.enterText(find.byType(TextField), '课程原文');
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).last);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test(
    'transcription preserves ranges, timed targets, custom muscles and no invented loads',
    () {
      final drafts = ImportDraft.parse(_screenshot);
      expect(drafts.length, 2);
      expect(drafts.every((d) => d.ready), isTrue);
      final push = drafts.first.exercises.first;
      expect(push.primaryMuscle, '胸部');
      expect(
        (
          push.sets,
          push.repsMin,
          push.repsMax,
          push.loadKg,
          push.restSeconds,
          push.cue,
        ),
        (3, 8, 12, 12.5, 60, '每只'),
      );
      final custom = drafts.first.exercises.last;
      expect(custom.name, '教练自编支撑');
      expect(custom.slug, startsWith('custom_'));
      expect(custom.timedSeconds(custom.initialReps), 45);
      expect(custom.loadBasis, 'explore');
      expect(drafts.first.movements.last.loadKg, isNull);
      expect(drafts.first.movements.last.restSeconds, isNull);
      final bike = drafts.last.exercises.single;
      expect(bike.isCardio, isTrue);
      expect(bike.timedSeconds(bike.initialReps), 905);
      final pack = WorkoutCoursePack(
        id: 'exercise',
        name: '测试',
        createdAtMs: 1,
        updatedAtMs: 2,
        exercises: [push, custom, bike],
      );
      final saved = WorkoutCoursePack.fromJson(
        jsonDecode(jsonEncode(pack.toJson())),
      );
      expect(saved.exercises[1].primaryMuscle, '核心');
      final savedPush = saved.toWorkoutPlan().exercises.first;
      expect(savedPush.courseNote, '每只');
      expect(savedPush.copyWith(sets: 4).courseNote, '每只');
      expect(savedPush.copyWith(slug: 'leg_press').courseNote, isEmpty);
      expect(savedPush.copyWith(cue: '普通动作提示').courseNote, isEmpty);
      expect(saved.exercises.last.courseNote, isEmpty);
      expect(
        saved.exercises.last.toJson(),
        isNot(contains('cue_is_course_note')),
      );
      expect(
        saved.exercises[1].timedSeconds(saved.exercises[1].initialReps),
        45,
      );
      expect(
        const CoursePackFilter(
          muscle: '核心',
          type: CoursePackTypeFilter.mixed,
        ).matches(saved),
        isTrue,
      );
      expect(saved.usageCount, 0);
      expect(saved.lastUsedAtMs, isNull);
    },
  );
  test('rejects empty and oversized responses, flags uncertain movements', () {
    for (final packs in [
      null,
      [],
      List.filled(5, {}),
      [
        {'name': '课', 'exercises': List.filled(21, {})},
      ],
    ]) {
      expect(() => ImportDraft.parse({'packs': packs}), throwsFormatException);
    }
    for (final movement in [
      {'name': '自定义', 'kind': 'strength', 'sets': 0, 'reps_min': 10},
      {'name': '单车', 'kind': 'cardio', 'sets': 1, 'duration_seconds': 0},
      {
        'name': '腿举',
        'kind': 'strength',
        'sets': 2,
        'reps_min': 12,
        'reps_max': 10,
      },
      {
        'name': '腿举',
        'kind': 'strength',
        'sets': 2,
        'reps_min': 8,
        'duration_seconds': 60,
      },
      {'name': '腿举', 'kind': 'strength', 'sets': 9, 'reps_min': 8},
    ]) {
      final bad = ImportMovement.fromJson(movement);
      expect(bad.issue, isNotNull);
      expect(() => bad.toExercise(0), throwsStateError);
    }
  });
  test(
    'API uses authenticated preview with only chosen text and media',
    () async {
      const token = 'abcdefghijklmnopqrstuvwxyz1234567890';
      SharedPreferences.setMockInitialValues({
        'access_token': token,
        'access_token_origin': 'http://api.test',
      });
      final requests = <http.Request>[];
      final client = ApiClient(
        baseUrl: 'http://api.test',
        client: MockClient((r) async {
          requests.add(r);
          return http.Response.bytes(utf8.encode(jsonEncode(_screenshot)), 200);
        }),
      );
      final courses = await client.recognizeCourses(
        text: ' 示例 ',
        jpegImages: ['abc='],
      );
      expect(courses.length, 2);
      final sent = requests.single;
      expect(sent.method, 'POST');
      expect(sent.url.path, '/v1/course-packs/preview');
      expect(sent.headers['Authorization'], 'Bearer $token');
      expect(jsonDecode(utf8.decode(sent.bodyBytes)), {
        'text': '示例',
        'images': [
          {'mime_type': 'image/jpeg', 'data': 'abc='},
        ],
      });
    },
  );
  testWidgets('re-encoding bounds a real screenshot and removes EXIF', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final photo = img.Image(width: 400, height: 2900);
      photo.exif.imageIfd.make = 'Do not forward';
      final file = XFile.fromData(img.encodeJpg(photo), name: 'private.jpg');
      final clean = await prepareCoursePhoto(file);
      expect(clean.length, lessThanOrEqualTo(1 << 20));
      final decoded = img.decodeJpg(clean)!;
      expect(decoded.height, 2560);
      expect(decoded.exif.imageIfd.make, isNot('Do not forward'));
      expect(latin1.decode(clean).contains('Do not forward'), isFalse);
    });
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'review survives a fold and saves only the selected draft without starting a workout',
    (tester) async {
      final store = FitRelayStore(), api = _Client();
      await _open(tester, store, api, width: 854);
      expect(api.calls, 0);
      await _tap(tester, '开始识别');
      expect(api.calls, 1);
      expect(await store.loadCoursePacks(), isEmpty);
      expect(find.text('原始资料'), findsOneWidget);
      await _tap(tester, '第 2 节');
      await tester.enterText(find.byType(TextField), '周六单车');
      tester.view.physicalSize = const Size(348, 780);
      await tester.pumpAndSettle();
      expect(find.text('周六单车'), findsOneWidget);
      expect(find.text('原始资料'), findsNothing);
      await _tap(tester, '保存这节课');
      final packs = await store.loadCoursePacks();
      expect(packs.single.name, '周六单车');
      expect(packs.single.exercises.single.targetDurationSeconds, 905);
      expect(find.text('上肢训练'), findsOneWidget);
      await _tap(tester, '结束');
      await _tap(tester, '结束导入');
      expect((await store.loadCoursePacks()).length, 1);
      expect(await store.loadRecords(), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'duplication requires confirmation and a retry preserves the source',
    (tester) async {
      final store = FitRelayStore(), api = _Client()..fail = true;
      await store.saveCoursePack(
        WorkoutCoursePack(
          id: 'existing',
          name: '上肢训练',
          exercises: ImportDraft.parse(_screenshot).first.exercises,
          createdAtMs: 11,
          updatedAtMs: 11,
        ),
      );
      await _open(tester, store, api);
      await _tap(tester, '开始识别');
      expect(find.text('没有识别到动作'), findsOneWidget);
      expect(find.text('课程原文'), findsOneWidget);
      api.fail = false;
      await _tap(tester, '开始识别');
      await _tap(tester, '保存这节课');
      await _tap(tester, '取消');
      expect((await store.loadCoursePacks()).single.id, 'existing');
      await _tap(tester, '保存这节课');
      await _tap(tester, '另存一份');
      final list = await store.loadCoursePacks();
      expect(list.length, 2);
      expect(list.where((p) => p.id == 'existing'), hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'leaving during recognition ignores a late response and duplicate taps',
    (tester) async {
      final store = FitRelayStore(), api = _Client()..wait = true;
      await _open(tester, store, api);
      await tester.tap(find.text('开始识别'));
      await tester.tap(find.text('开始识别'));
      await tester.pump();
      expect(api.calls, 1);
      await tester.tap(find.byTooltip('返回'));
      await tester.pump(const Duration(seconds: 1));
      api.deferred.complete(ImportDraft.parse(_screenshot));
      await tester.pumpAndSettle();
      expect(await store.loadCoursePacks(), isEmpty);
      expect(find.text('核对课程'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('a response from before logout cannot populate a new session', (
    tester,
  ) async {
    final store = FitRelayStore(), api = _Client()..wait = true;
    await _open(tester, store, api);
    await tester.tap(find.text('开始识别'));
    await tester.pump();
    await AccountPreferences.signOut(
      await SharedPreferences.getInstance(),
      clearCredentials: false,
    );
    api.deferred.complete(ImportDraft.parse(_screenshot));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('上肢训练'), findsNothing);
    expect(find.text('课程原文'), findsNothing);
    expect(await store.loadCoursePacks(), isEmpty);
    expect(tester.takeException(), isNull);
  });
  test(
    'custom holds retain avoidance, rest bounds and duration after a plan edit',
    () {
      final hold = ImportDraft.parse(_screenshot).first.exercises.last;
      expect(isExerciseBlocked(hold, avoidedMuscles: {'核心'}), isTrue);
      expect(isExerciseBlocked(hold, avoidedMuscles: {'胸部'}), isFalse);
      for (final rest in [-5, 0, 5, 360, 600, 610]) {
        final next = applyTimedStrengthAdjustment(
          hold,
          sets: 2,
          loadKg: 1,
          restSeconds: rest,
          durationSeconds: 45,
        );
        expect(next.restSeconds, rest.clamp(0, 600));
        expect(next.targetDurationSeconds, 45);
        expect(next.primaryMuscle, '核心');
      }
      final bike = ImportMovement.fromJson({
        'name': '单车',
        'kind': 'cardio',
        'duration_seconds': 905,
        'sets': 1,
        'load_kg': 20,
      });
      expect(bike.loadKg, isNull);
    },
  );

  testWidgets('transparent backgrounds on screenshots remain legible', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final source = img.Image(width: 64, height: 32, numChannels: 4);
      for (var x = 32; x < 64; x++) {
        for (var y = 0; y < 32; y++) {
          source.setPixelRgba(x, y, 0, 0, 0, 255);
        }
      }
      final bytes = await prepareCoursePhoto(
        XFile.fromData(img.encodePng(source), name: 'lesson.png'),
      );
      final result = img.decodeJpg(bytes)!;
      expect(result.getPixel(5, 10).r, greaterThan(240));
      expect(result.getPixel(52, 10).r, lessThan(15));
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('the library can explain why importing is unavailable offline', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: CoursePacksScreen(store: FitRelayStore()),
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, 'AI 导入');
    expect(find.text('请先连接服务端，再导入课程'), findsOneWidget);
    expect(find.byType(CourseImportScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the library only pushes one importer and clears stale filters when saving two classes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(850, 920);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = FitRelayStore(), client = _Client();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          home: CoursePacksScreen(store: store, apiClient: client),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('course_pack_type_filter_button')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.text('有氧'),
        ),
      );
      await tester.pumpAndSettle();
      final reset = find.byKey(const Key('course_pack_filter_reset_button'));
      expect(reset, findsOneWidget);
      final action = tester
          .widget<InkWell>(
            find
                .ancestor(
                  of: find.text('AI 导入'),
                  matching: find.byType(InkWell),
                )
                .first,
          )
          .onTap!;
      action();
      action();
      await tester.pumpAndSettle();
      expect(
        find.byType(CourseImportScreen, skipOffstage: false),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), '两节课');
      await tester.pump();
      await _tap(tester, '开始识别');
      await _tap(tester, '保存这节课');
      expect(find.text('已保存 1 节 · 还需核对 1 节'), findsOneWidget);
      await _tap(tester, '保存课程包');
      expect(client.calls, 1);
      expect(find.byType(CourseImportScreen), findsNothing);
      expect(reset, findsNothing);
      expect(find.text('上肢训练'), findsWidgets);
      expect(find.textContaining('已保存 2 个课程包'), findsOneWidget);
      expect(await store.loadCoursePacks(), hasLength(2));
      expect(await store.loadRecords(), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('a changed account hides private text in the movement editor', (
    tester,
  ) async {
    final hold = ImportDraft.parse(_screenshot).first.movements.last;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: ImportMovementEditor(store: FitRelayStore(), movement: hold),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('教练自编支撑'), findsOneWidget);
    await AccountPreferences.signOut(
      await SharedPreferences.getInstance(),
      clearCredentials: false,
    );
    await tester.pumpAndSettle();
    expect(find.text('教练自编支撑'), findsNothing);
    expect(find.textContaining('登录已变化'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'saving a later class keeps the remaining lesson numbers stable',
    (tester) async {
      final store = FitRelayStore(), api = _Client()..wait = true;
      await _open(tester, store, api);
      api.deferred.complete([
        ...ImportDraft.parse(_screenshot),
        ImportDraft.parse(_screenshot).first..name = '周五加练',
      ]);
      await _tap(tester, '开始识别');
      await _tap(tester, '第 2 节');
      await _tap(tester, '保存这节课');
      expect(find.text('第 2 节'), findsNothing);
      expect(find.text('第 3 节'), findsOneWidget);
      expect(find.text('周五加练'), findsOneWidget);
      expect((await store.loadCoursePacks()).single.name, '单车课');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'logout hides a duplicate course name while its confirmation is open',
    (tester) async {
      final store = FitRelayStore(), api = _Client();
      await store.saveCoursePack(
        WorkoutCoursePack(
          id: 'original',
          name: '上肢训练',
          exercises: ImportDraft.parse(_screenshot).first.exercises,
          createdAtMs: 1,
          updatedAtMs: 1,
        ),
      );
      await _open(tester, store, api);
      await _tap(tester, '开始识别');
      await _tap(tester, '保存这节课');
      expect(find.text('另存一份'), findsOneWidget);
      await AccountPreferences.signOut(
        await SharedPreferences.getInstance(),
        clearCredentials: false,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('上肢训练'), findsNothing);
      expect(find.text('另存一份'), findsNothing);
      await _tap(tester, '返回');
      expect(find.text('登录已变化，请返回重新导入'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('course notes are editable and can be removed before saving', (
    tester,
  ) async {
    final store = FitRelayStore(), api = _Client();
    await _open(tester, store, api, width: 880);
    await _tap(tester, '开始识别');
    await _tap(tester, '哑铃卧推');
    final noteField = find.byWidgetPredicate(
      (w) => w is TextField && w.maxLength == 140,
    );
    expect(noteField, findsOneWidget);
    await tester.ensureVisible(noteField);
    await tester.enterText(noteField, '左右各做三组');
    await tester.pump();
    await tester.ensureVisible(find.text('确认动作'));
    await tester.pumpAndSettle();
    await _tap(tester, '确认动作');
    expect(find.text('左右各做三组'), findsOneWidget);
    await _tap(tester, '哑铃卧推');
    await tester.ensureVisible(noteField);
    await tester.enterText(noteField, '');
    await tester.pump();
    await tester.ensureVisible(find.text('确认动作'));
    await tester.pumpAndSettle();
    await _tap(tester, '确认动作');
    expect(find.text('左右各做三组'), findsNothing);
    await _tap(tester, '保存这节课');
    expect(
      (await store.loadCoursePacks()).single.exercises.first.courseNote,
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });
}
