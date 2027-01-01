import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;

const kFitRelayCdnBaseUrl = String.fromEnvironment(
  'CDN_BASE_URL',
  defaultValue: 'https://cdn.jaxrene.dev/fitrelay',
);

const _maxDiskCacheBytes = 120 * 1024 * 1024;
const _targetDiskCacheBytes = 90 * 1024 * 1024;
const _pruneEveryWrites = 40;
const _requestTimeout = Duration(seconds: 15);
const _cacheFolderName = 'fitrelay_cdn_cache';

bool isCdnExerciseAsset(String path) =>
    path.startsWith('assets/exercise_covers/') ||
    path.startsWith('assets/exercise_library/');

String resolveCdnAssetUrl(
  String assetPath, {
  String baseUrl = kFitRelayCdnBaseUrl,
}) {
  final cleanBase = baseUrl.endsWith('/')
      ? baseUrl.substring(0, baseUrl.length - 1)
      : baseUrl;
  final cleanPath = assetPath.startsWith('/')
      ? assetPath.substring(1)
      : assetPath;
  return '$cleanBase/$cleanPath';
}

ImageProvider<Object> exerciseImageProvider(String path, {int? cacheWidth}) {
  final ImageProvider<Object> base = isCdnExerciseAsset(path)
      ? CachedCdnImageProvider(resolveCdnAssetUrl(path))
      : AssetImage(path);
  final isAnimated = path.endsWith('_anim.webp') || path.endsWith('.gif');
  if (cacheWidth != null && !isAnimated) {
    return ResizeImage.resizeIfNeeded(cacheWidth, null, base);
  }
  return base;
}

@immutable
class CachedCdnImageProvider extends ImageProvider<CachedCdnImageProvider> {
  const CachedCdnImageProvider(this.url, {this.scale = 1.0});

  final String url;
  final double scale;

  @visibleForTesting
  static http.Client? debugHttpClientOverride;

  @visibleForTesting
  static Directory? debugCacheDirectoryOverride;

  static http.Client? _sharedClient;
  static final Map<String, Future<Uint8List>> _inflight = {};
  static int _writesSincePrune = 0;

  @visibleForTesting
  static void clearMemoryInflightForTest() {
    _inflight.clear();
    _writesSincePrune = 0;
  }

  static http.Client get _client {
    final override = debugHttpClientOverride;
    if (override != null) return override;
    return _sharedClient ??= http.Client();
  }

  static Directory get _cacheDirectory =>
      debugCacheDirectoryOverride ??
      Directory('${Directory.systemTemp.path}/$_cacheFolderName');

  static File _cacheFileForUrl(String url) {
    final hash = sha256.convert(url.codeUnits).toString();
    return File('${_cacheDirectory.path}/$hash.img');
  }

  @override
  Future<CachedCdnImageProvider> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<CachedCdnImageProvider>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    CachedCdnImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: key.scale,
      debugLabel: key.url,
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<CachedCdnImageProvider>('Image key', key),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    CachedCdnImageProvider key,
    ImageDecoderCallback decode,
  ) async {
    try {
      final bytes = await _fetchBytes(key.url);
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      return await decode(buffer);
    } on Object {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  static Future<Uint8List> _fetchBytes(String url) {
    final existing = _inflight[url];
    if (existing != null) return existing;

    final future = _readOrDownload(url).whenComplete(() {
      _inflight.remove(url);
    });
    _inflight[url] = future;
    return future;
  }

  static Future<Uint8List> _readOrDownload(String url) async {
    final file = _cacheFileForUrl(url);
    try {
      if (file.existsSync()) {
        final cached = await file.readAsBytes();
        if (cached.isNotEmpty) {
          return cached;
        }
      }
    } on Object {
      // Fall through to network download on cache read error.
    }

    final uri = Uri.parse(url);
    final response = await _client
        .get(uri, headers: const {'User-Agent': 'FitRelay-Android'})
        .timeout(_requestTimeout);

    if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
      throw NetworkImageLoadException(
        statusCode: response.statusCode,
        uri: uri,
      );
    }

    final bytes = response.bodyBytes;
    unawaited(_writeCacheFile(file, bytes));
    return bytes;
  }

  static Future<void> _writeCacheFile(File file, Uint8List bytes) async {
    try {
      final dir = file.parent;
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final tmp = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);

      _writesSincePrune++;
      if (_writesSincePrune >= _pruneEveryWrites) {
        _writesSincePrune = 0;
        await _pruneCacheIfNeeded(dir);
      }
    } on Object {
      // Best-effort disk cache; ignore read-only or transient FS errors.
    }
  }

  static Future<void> _pruneCacheIfNeeded(Directory dir) async {
    try {
      final entries = <_CacheEntry>[];
      var totalBytes = 0;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.img')) continue;
        final stat = await entity.stat();
        totalBytes += stat.size;
        entries.add(_CacheEntry(entity, stat.size, stat.modified));
      }
      if (totalBytes <= _maxDiskCacheBytes) return;

      entries.sort((a, b) => a.modified.compareTo(b.modified));
      for (final entry in entries) {
        if (totalBytes <= _targetDiskCacheBytes) break;
        try {
          await entry.file.delete();
          totalBytes -= entry.size;
        } on Object {
          // Ignore individual deletion failures.
        }
      }
    } on Object {
      // Best-effort pruning only.
    }
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    return other is CachedCdnImageProvider &&
        other.url == url &&
        other.scale == scale;
  }

  @override
  int get hashCode => Object.hash(url, scale);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'CachedCdnImageProvider')}("$url", scale: $scale)';
}

class _CacheEntry {
  const _CacheEntry(this.file, this.size, this.modified);

  final File file;
  final int size;
  final DateTime modified;
}
