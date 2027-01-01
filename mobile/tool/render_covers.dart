// Import original AI photography, one 3 × 3 sheet at a time.
// From mobile/: dart run tool/render_covers.dart /path/to/art sheet-001 ...
// Originals stay on the CDN. Rebuild all offline previews with --previews.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const photoManifest = 'tool/cover_photos.tsv';
const _header = 'sheet\ttile\tsource_id\tslug\tsha256';

// A few source sheets have non-uniform rows. These are reviewed PNG
// boundaries in pixels, before the inset for each individual cover.
const _rowEdges = <String, List<int>>{
  'sheet-069': [0, 393, 811, 1254],
};

class CoverPhoto {
  CoverPhoto(this.sheet, this.tile, this.id, this.slug, this.digest);
  final String sheet;
  final int tile;
  final String id;
  final String slug;
  String digest;

  String get path => 'assets/exercise_covers/$id.webp';
  String get row => '$sheet\t$tile\t$id\t$slug\t$digest';
}

/// Exercise IDs are stable across catalog rebuilds. A new exercise must have
/// an explicit photo assignment, never the next tile in a sorted list.
List<CoverPhoto> readPhotos() {
  final lines = File(photoManifest).readAsLinesSync();
  if (lines.first != _header) throw FormatException(photoManifest);
  final ids = <String>{};
  final tiles = <(String, int)>{};
  final photos = <CoverPhoto>[];
  for (final line in lines.skip(1)) {
    final [sheet, index, id, slug, digest] = line.split('\t');
    final tile = int.parse(index);
    if (!RegExp(r'^[a-z0-9_-]+$').hasMatch(sheet) ||
        !RegExp(r'^[0-9]+$').hasMatch(id) ||
        tile < 0 ||
        tile > 8 ||
        !ids.add(id) ||
        !tiles.add((sheet, tile))) {
      throw FormatException('Invalid or duplicate source: $line');
    }
    photos.add(CoverPhoto(sheet, tile, id, slug, digest));
  }
  return photos;
}

void renderPreviews(Iterable<CoverPhoto> photos) {
  final out = Directory('assets/cover_previews')..createSync(recursive: true);
  final temp = out.createTempSync('.render-');
  final pending = <File>[];
  try {
    for (final photo in photos) {
      final source = File(photo.path);
      if (sha256.convert(source.readAsBytesSync()).toString() != photo.digest) {
        throw StateError('Unexpected source photo: ${photo.path}');
      }
      final file = File('${temp.path}/${photo.id}.webp');
      final result = Process.runSync('cwebp', [
        '-quiet',
        '-resize',
        '112',
        '124',
        '-q',
        '32',
        '-m',
        '5',
        source.path,
        '-o',
        file.path,
      ]);
      if (result.exitCode != 0) {
        throw ProcessException('cwebp', [
          source.path,
        ], result.stderr.toString());
      }
      pending.add(file);
    }
    for (final file in pending) {
      file.renameSync('${out.path}/${file.uri.pathSegments.last}');
    }
    stdout.writeln('Rendered ${pending.length} offline previews.');
  } finally {
    temp.deleteSync(recursive: true);
  }
}

void main(List<String> args) {
  if (args.length == 1 && args.single == '--previews') {
    renderPreviews(readPhotos());
    return;
  }
  if (args.length < 2) {
    stderr.writeln(
      'Usage: dart run tool/render_covers.dart --previews\n'
      '   or: dart run tool/render_covers.dart <source-dir> sheet-001 [sheet-002 ...]',
    );
    exitCode = 64;
    return;
  }
  final photos = readPhotos();
  final names = args.skip(1).toSet();
  final missing = names.difference(photos.map((p) => p.sheet).toSet());
  if (missing.isNotEmpty) throw ArgumentError('Unknown sheets: $missing');
  final out = Directory('assets/exercise_covers')..createSync(recursive: true);
  final temp = out.createTempSync('.import-');
  final pending = <CoverPhoto, File>{};
  try {
    for (final name in names) {
      final src = File('${args.first}/$name.png');
      final file = src.openSync();
      final Uint8List header;
      try {
        header = file.readSync(24);
      } finally {
        file.closeSync();
      }
      if (header.length != 24) {
        throw FormatException('Truncated image: ${src.path}');
      }
      final data = ByteData.sublistView(header);
      final width = data.getUint32(16);
      final height = data.getUint32(20);
      if (data.getUint32(0) != 0x89504e47 || width != height || width < 1152) {
        throw FormatException('Expected a square 3 × 3 PNG: ${src.path}');
      }
      // Leave room for the slight alignment differences between source
      // frames. Centre a 28:31 portrait inside each square without stretching.
      final rows =
          _rowEdges[name] ??
          [for (var i = 0; i <= 3; i++) (i * height / 3).round()];
      if (rows.last != height) {
        throw FormatException('Check row bounds for $name');
      }
      for (final p in photos.where((p) => p.sheet == name)) {
        final row = p.tile ~/ 3;
        final start = rows[row];
        final end = rows[row + 1];
        final h = math.min(height ~/ 3, end - start) - 16;
        final w = (h * 28 / 31).round();
        final x = ((p.tile % 3 + .5) * width / 3 - w / 2).round();
        final y = ((start + end - h) / 2).round();
        final output = File('${temp.path}/${p.id}.webp');
        final result = Process.runSync('cwebp', [
          '-quiet',
          '-q',
          '82',
          '-m',
          '5',
          '-crop',
          '$x',
          '$y',
          '$w',
          '$h',
          '-resize',
          '336',
          '372',
          src.path,
          '-o',
          output.path,
        ]);
        if (result.exitCode != 0) {
          throw ProcessException('cwebp', [src.path], result.stderr.toString());
        }
        p.digest = sha256.convert(output.readAsBytesSync()).toString();
        pending[p] = output;
      }
    }
    final digests = <String>{};
    for (final photo in photos) {
      if (photo.digest != '-' && !digests.add(photo.digest)) {
        throw StateError('Repeated photograph for ${photo.id}');
      }
    }
    for (final entry in pending.entries) {
      entry.value.renameSync(entry.key.path);
    }
    File(
      photoManifest,
    ).writeAsStringSync('$_header\n${photos.map((p) => p.row).join('\n')}\n');
    renderPreviews(pending.keys);
    stdout.writeln('Imported ${pending.length} exercise photographs.');
  } finally {
    temp.deleteSync(recursive: true);
  }
}
