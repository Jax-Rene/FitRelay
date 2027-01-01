import 'dart:async';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:suilian_ai/services/cdn_media.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('fitrelay_cdn_test_');
    CachedCdnImageProvider.debugCacheDirectoryOverride = tempDir;
    CachedCdnImageProvider.clearMemoryInflightForTest();
  });

  tearDown(() {
    CachedCdnImageProvider.debugHttpClientOverride = null;
    CachedCdnImageProvider.debugCacheDirectoryOverride = null;
    CachedCdnImageProvider.clearMemoryInflightForTest();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('identifies CDN exercise assets and resolves canonical URLs', () {
    expect(isCdnExerciseAsset('assets/exercise_covers/0577.webp'), isTrue);
    expect(
      isCdnExerciseAsset('assets/exercise_library/leverage-chest-press_thumb.webp'),
      isTrue,
    );
    expect(isCdnExerciseAsset('assets/today/cover.webp'), isFalse);
    expect(isCdnExerciseAsset('assets/branding/logo.png'), isFalse);
    expect(isCdnExerciseAsset('assets/exercises/leg_press.png'), isFalse);

    expect(
      resolveCdnAssetUrl('assets/exercise_covers/0577.webp'),
      'https://cdn.jaxrene.dev/fitrelay/assets/exercise_covers/0577.webp',
    );
    expect(
      resolveCdnAssetUrl(
        '/assets/exercise_covers/0577.webp',
        baseUrl: 'https://cdn.example.com/fitrelay/',
      ),
      'https://cdn.example.com/fitrelay/assets/exercise_covers/0577.webp',
    );
  });

  test('exerciseImageProvider returns local AssetImage for bundled assets and CDN provider otherwise', () {
    expect(
      exerciseImageProvider('assets/today/cover.webp'),
      isA<AssetImage>(),
    );
    expect(
      exerciseImageProvider('assets/exercise_covers/0577.webp'),
      isA<CachedCdnImageProvider>(),
    );
    expect(
      exerciseImageProvider('assets/exercise_covers/0577.webp', cacheWidth: 132),
      isA<ResizeImage>(),
    );
    expect(
      exerciseImageProvider(
        'assets/exercise_library/0001-3-4-sit-up_anim.webp',
        cacheWidth: 132,
      ),
      isA<CachedCdnImageProvider>(),
    );
  });

  test('pubspec.yaml excludes large CDN exercise asset folders', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, isNot(contains('assets/exercise_covers/')));
    expect(pubspec, isNot(contains('assets/exercise_library/')));
    expect(pubspec, contains('assets/today/cover.webp'));
    expect(pubspec, contains('assets/branding/'));
    expect(pubspec, contains('assets/muscles/'));
  });

  test('CachedCdnImageProvider writes disk cache and serves subsequent reads without HTTP', () async {
    final sampleBytes = File('assets/exercise_covers/0577.webp').readAsBytesSync();
    var hits = 0;
    CachedCdnImageProvider.debugHttpClientOverride = MockClient((req) async {
      hits++;
      return http.Response.bytes(sampleBytes, 200);
    });

    const url = 'https://cdn.jaxrene.dev/fitrelay/assets/exercise_covers/0577.webp';
    final provider1 = const CachedCdnImageProvider(url);
    final stream1 = provider1.resolve(ImageConfiguration.empty);
    final done1 = Completer<void>();
    stream1.addListener(ImageStreamListener(
      (_, _) {
        if (!done1.isCompleted) done1.complete();
      },
      onError: (e, st) {
        if (!done1.isCompleted) done1.completeError(e, st);
      },
    ));
    await done1.future.timeout(const Duration(seconds: 5));
    expect(hits, 1);

    // Wait briefly for fire-and-forget cache write to flush.
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (tempDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.endsWith('.img'))
            .isEmpty &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(
      tempDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.img'))
          .length,
      1,
    );

    // Evict memory image cache so second load must hit disk cache, not network.
    PaintingBinding.instance.imageCache.clear();
    final provider2 = const CachedCdnImageProvider(url);
    final stream2 = provider2.resolve(ImageConfiguration.empty);
    final done2 = Completer<void>();
    stream2.addListener(ImageStreamListener(
      (_, _) {
        if (!done2.isCompleted) done2.complete();
      },
      onError: (e, st) {
        if (!done2.isCompleted) done2.completeError(e, st);
      },
    ));
    await done2.future.timeout(const Duration(seconds: 5));
    expect(hits, 1);
  });

  test('CachedCdnImageProvider deduplicates concurrent in-flight requests', () async {
    final sampleBytes = File('assets/exercise_covers/0577.webp').readAsBytesSync();
    var hits = 0;
    final gate = Completer<http.Response>();
    CachedCdnImageProvider.debugHttpClientOverride = MockClient((req) {
      hits++;
      return gate.future;
    });

    const url = 'https://cdn.jaxrene.dev/fitrelay/assets/exercise_covers/dedup.webp';
    final streamA = const CachedCdnImageProvider(url).resolve(ImageConfiguration.empty);
    final streamB = const CachedCdnImageProvider(url, scale: 2.0).resolve(ImageConfiguration.empty);
    final doneA = Completer<void>();
    final doneB = Completer<void>();
    streamA.addListener(ImageStreamListener(
      (_, _) {
        if (!doneA.isCompleted) doneA.complete();
      },
      onError: (e, st) {
        if (!doneA.isCompleted) doneA.completeError(e, st);
      },
    ));
    streamB.addListener(ImageStreamListener(
      (_, _) {
        if (!doneB.isCompleted) doneB.complete();
      },
      onError: (e, st) {
        if (!doneB.isCompleted) doneB.completeError(e, st);
      },
    ));

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(hits, 1);
    gate.complete(http.Response.bytes(sampleBytes, 200));
    await Future.wait([doneA.future, doneB.future]).timeout(const Duration(seconds: 5));
    expect(hits, 1);
  });

  test('CachedCdnImageProvider surfaces HTTP errors cleanly for fallback', () async {
    CachedCdnImageProvider.debugHttpClientOverride = MockClient((_) async {
      return http.Response('not found', 404);
    });

    const url = 'https://cdn.jaxrene.dev/fitrelay/assets/exercise_covers/missing.webp';
    final stream = const CachedCdnImageProvider(url).resolve(ImageConfiguration.empty);
    final err = Completer<Object>();
    stream.addListener(ImageStreamListener(
      (_, _) {},
      onError: (e, _) {
        if (!err.isCompleted) err.complete(e);
      },
    ));
    final error = await err.future.timeout(const Duration(seconds: 5));
    expect(error, isA<NetworkImageLoadException>());
    expect((error as NetworkImageLoadException).statusCode, 404);
  });
}
