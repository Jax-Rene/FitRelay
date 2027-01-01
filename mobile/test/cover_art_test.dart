import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:suilian_ai/models/course_pack.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';
import 'package:suilian_ai/services/account_preferences.dart';
import 'package:suilian_ai/services/api_client.dart';
import 'package:suilian_ai/services/cdn_media.dart';
import 'package:suilian_ai/widgets/course_pack_cover.dart';
import 'package:suilian_ai/widgets/exercise_cover.dart';

import '../tool/render_covers.dart' show readPhotos;

const _origin = 'https://api.test';
const _source =
    '10079f799d53ed4fa9ce4f57cee3fe44b2dea901803fb733fc04102eb8289423';
const _token = 'abcdefghijklmnopqrstuvwxyz1234567890';
final _pack = buildStarterCoursePacks().first.copyWith(
  id: 'mine',
  isBuiltIn: false,
);
final _photo = File('assets/exercises/lat_pulldown.jpg').readAsBytesSync();

http.Response _reply([String source = _source]) => http.Response.bytes(
  _photo,
  200,
  headers: {'x-cover-source': source, 'content-type': 'image/jpeg'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'access_token': _token,
      'access_token_origin': _origin,
    });
  });

  test('planning, dislike and previous use resolve exercise aliases once', () {
    const modern = 'ex_cable_lat_pulldown_full_range_of_motion';
    const legacy = 'lat_pulldown';
    List<String> choices({
      Set<String> frequent = const {},
      Set<String> disliked = const {},
    }) => selectCandidateExerciseSlugs(
      avoidedAreas: const {},
      constraints: const {},
      preferences: const [],
      wantedFocus: const ['back'],
      avoidedFocus: const ['cardio'],
      frequentSlugs: frequent,
      dislikedSlugs: disliked,
    );
    final ordinary = choices();
    expect(ordinary, contains(legacy));
    expect(ordinary.map(exerciseSourceId).toSet(), hasLength(ordinary.length));
    final preferred = choices(frequent: {modern});
    expect(preferred.first, modern);
    expect(preferred, isNot(contains(legacy)));
    for (final blocked in [legacy, modern]) {
      final available = choices(
        frequent: {modern, legacy},
        disliked: {blocked},
      );
      expect(
        available.map(exerciseSourceId),
        isNot(contains(exerciseSourceId(legacy))),
      );
    }
  });

  test('each offline cover uses the same stable ID as its CDN source', () {
    final previews = <String>{};
    final paths = <String>{};
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('assets/cover_previews/'),
    );
    for (final entry in exerciseCatalog) {
      final path = ExercisePhoto(entry.coverAsset).previewPath;
      expect(path, 'assets/cover_previews/${entry.sourceId}.webp');
      expect(isCdnExerciseAsset(path), isFalse);
      expect(paths.add(path), isTrue);
      final bytes = File(path).readAsBytesSync();
      final info = img.WebPDecoder(bytes).info;
      expect((info?.width, info?.height), (112, 124), reason: path);
      expect(
        previews.add(sha256.convert(bytes).toString()),
        isTrue,
        reason: path,
      );
    }
    final files = Directory(
      'assets/cover_previews',
    ).listSync().whereType<File>();
    expect(
      files.map((f) => f.path).where((p) => p.endsWith('.webp')).toSet(),
      paths,
    );
  });

  testWidgets(
    'offline and pending requests keep the matching cover across changes',
    (tester) async {
      final dir = Directory.systemTemp.createTempSync('fitrelay_preview_test_');
      final first = Completer<http.Response>();
      final requests = <String>[];
      CachedCdnImageProvider.debugCacheDirectoryOverride = dir;
      CachedCdnImageProvider.debugHttpClientOverride = MockClient((
        request,
      ) async {
        requests.add(request.url.path);
        if (requests.length == 1) return first.future;
        throw const SocketException('offline');
      });
      addTearDown(() {
        CachedCdnImageProvider.debugHttpClientOverride = null;
        CachedCdnImageProvider.debugCacheDirectoryOverride = null;
        CachedCdnImageProvider.clearMemoryInflightForTest();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      Widget tile(String path) => Directionality(
        textDirection: TextDirection.ltr,
        child: ExercisePhoto(path, semanticLabel: '动作封面'),
      );
      Finder preview(String id) => find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image == AssetImage('assets/cover_previews/$id.webp'),
      );
      await tester.pumpWidget(tile('assets/exercise_covers/2330.webp'));
      await tester.pump();
      expect(preview('2330'), findsOneWidget);
      await tester.pumpWidget(tile('assets/exercise_covers/1350.webp'));
      await tester.pumpAndSettle();
      expect(preview('1350'), findsOneWidget);
      first.complete(http.Response('not available', 503));
      await tester.pumpAndSettle();
      expect(preview('1350'), findsOneWidget);
      expect(preview('2330'), findsNothing);
      expect(requests, [
        '/fitrelay/assets/exercise_covers/2330.webp',
        '/fitrelay/assets/exercise_covers/1350.webp',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  test('every catalog entry has its own WebP, including curated movements', () {
    final photos = {for (final photo in readPhotos()) photo.id: photo};
    expect(photos.length, exerciseCatalog.length);
    final paths = <String>{};
    final art = <String>{};
    for (final entry in exerciseCatalog) {
      final path = exerciseCoverAsset(entry.slug);
      expect(path, entry.coverAsset, reason: entry.slug);
      expect(path, isNot(entry.thumbnailAsset));
      expect(paths.add(path!), isTrue, reason: path);
      final bytes = File(path).readAsBytesSync();
      expect(String.fromCharCodes(bytes, 8, 12), 'WEBP', reason: path);
      final digest = sha256.convert(bytes).toString();
      final photo = photos[entry.sourceId];
      expect(photo?.slug, entry.slug, reason: path);
      expect(photo?.digest, digest, reason: path);
      expect(art.add(digest), isTrue, reason: path);
    }
    expect(paths.length, exerciseCatalog.length);
    expect(
      Directory('assets/exercise_covers')
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.webp'))
          .map((f) => f.path)
          .toSet(),
      paths,
    );
    expect(
      exerciseCoverAsset('leg_press'),
      exerciseCoverAsset('ex_sled_45_leg_press'),
    );
    expect(
      exerciseCoverAsset('lat_pulldown'),
      exerciseCoverAsset('ex_cable_lat_pulldown_full_range_of_motion'),
    );
    expect(exerciseCoverAsset('custom_no_photo'), isNull);
  });

  test(
    'home and library share one authenticated image request per movement list',
    () async {
      final requests = <http.Request>[];
      final api = ApiClient(
        baseUrl: _origin,
        client: MockClient((req) async {
          requests.add(req);
          return _reply();
        }),
      );
      expect(ApiClient.coverSource(_pack), _source);
      expect(
        await api.fetchCourseCover(buildStarterCoursePacks().first),
        isNull,
      );
      expect(requests, isEmpty);
      final responses = await Future.wait([
        api.fetchCourseCover(_pack),
        api.fetchCourseCover(_pack.copyWith(name: 'renamed')),
      ]);
      expect(responses, everyElement(orderedEquals(_photo)));
      expect(await api.fetchCourseCover(_pack), orderedEquals(_photo));
      expect(requests.single.method, 'GET');
      expect(requests.single.url.path, '/v1/course-packs/mine/cover');
      expect(requests.single.headers['authorization'], 'Bearer $_token');
      final reordered = _pack.copyWith(
        exercises: _pack.exercises.reversed.toList(),
      );
      expect(await api.fetchCourseCover(reordered), isNull);
      expect(requests, hasLength(2));
    },
  );

  test(
    'a failed download can recover after syncing, and a late result cannot cross accounts',
    () async {
      var count = 0;
      final pending = Completer<http.Response>();
      final requested = Completer<void>();
      final api = ApiClient(
        baseUrl: _origin,
        client: MockClient((req) async {
          count++;
          if (count == 1) return http.Response('', 204);
          if (count == 2) return _reply();
          requested.complete();
          return pending.future;
        }),
      );
      expect(await api.fetchCourseCover(_pack), isNull);
      expect(await api.fetchCourseCover(_pack), orderedEquals(_photo));
      final future = api.fetchCourseCover(_pack.copyWith(id: 'later'));
      await requested.future.timeout(const Duration(seconds: 3));
      final prefs = await SharedPreferences.getInstance();
      await AccountPreferences.activateForLogin(
        prefs,
        origin: _origin,
        apiKey: 'other',
      );
      pending.complete(_reply());
      expect(await future, isNull);
      expect(await api.fetchCourseCover(_pack), isNull);
    },
  );

  testWidgets(
    'an asynchronous photo replaces the fallback without moving the card',
    (t) async {
      final next = Completer<http.Response>();
      final api = ApiClient(
        baseUrl: _origin,
        client: MockClient((_) => next.future),
      );
      Widget page(WorkoutCoursePack pack) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox.square(
              dimension: 88,
              child: CoursePackCover(pack: pack, apiClient: api),
            ),
          ),
        ),
      );
      await t.pumpWidget(page(_pack));
      await t.pump();
      final box = t.getRect(find.byType(CoursePackCover));
      final loaded = find.byKey(const ValueKey('course_photo_mine'));
      expect(loaded, findsNothing);
      next.complete(_reply());
      await t.pumpAndSettle();
      expect(loaded, findsOneWidget);
      expect(t.getRect(loaded), box);
      await t.pumpWidget(
        page(_pack.copyWith(exercises: _pack.exercises.reversed.toList())),
      );
      await t.pumpAndSettle();
      expect(loaded, findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'a successful offline replay refreshes a visible fallback without changing the pack timestamp',
    (t) async {
      var synced = false;
      final api = ApiClient(
        baseUrl: _origin,
        client: MockClient((req) async {
          if (req.method == 'PUT') {
            synced = true;
            return http.Response(
              jsonEncode({'course_pack': _pack.toJson()}),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return synced ? _reply() : http.Response('', 204);
        }),
      );
      Widget page() => MaterialApp(
        home: Scaffold(
          body: SizedBox.square(
            dimension: 80,
            child: CoursePackCover(pack: _pack, apiClient: api),
          ),
        ),
      );
      final loaded = find.byKey(const ValueKey('course_photo_mine'));
      await t.pumpWidget(page());
      await t.pumpAndSettle();
      expect(loaded, findsNothing);
      await api.upsertCoursePack(_pack);
      await t.pumpWidget(page());
      await t.pumpAndSettle();
      expect(loaded, findsOneWidget);
    },
  );
}
