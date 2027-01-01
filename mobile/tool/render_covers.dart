// Generate the artwork from the same catalog as the app. No network, font,
// or installed device required. Run from mobile/:
//   ./tool/flutterw test tool/render_covers.dart --reporter expanded
// The encoder is the standard cwebp command. Hand-authored demo media and
// generated catalog data are read-only inputs to this contact-sheet layout.
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:suilian_ai/models/exercise_catalog.dart';

const _photos = <String, (String, int)>{
  'ex_cable_lat_pulldown_full_range_of_motion': ('pull', 0),
  'ex_lever_seated_row': ('pull', 1),
  'ex_assisted_pull_up': ('pull', 2),
  'ex_cable_hammer_curl_with_rope': ('pull', 3),
  'ex_dumbbell_bent_over_row': ('pull', 4),
  'ex_dumbbell_hammer_curl': ('pull', 5),
  'ex_cable_straight_arm_pulldown': ('pull_variations', 0),
  'ex_cable_seated_row': ('pull_variations', 1),
  'ex_dumbbell_one_arm_bent_over_row': ('pull_variations', 2),
  'ex_dumbbell_incline_row': ('pull_variations', 3),
  'ex_lever_high_row': ('pull_variations', 4),
  'ex_dumbbell_incline_curl': ('pull_variations', 5),
  'ex_sled_45_leg_press': ('training', 0),
  'machine_chest_press': ('training', 1),
  'ex_lever_seated_leg_curl': ('training', 2),
  'ex_dumbbell_seated_shoulder_press': ('training', 3),
  'ex_walking_on_incline_treadmill': ('training', 4),
  'push_up': ('training', 5),
  'ex_low_glute_bridge_on_floor': ('training', 6),
  'ex_dumbbell_lateral_raise': ('training', 7),
  'ex_dead_bug': ('training', 8),
  'barbell_bench_press': ('strength', 0),
  'incline_dumbbell_press': ('strength', 1),
  'pec_deck_fly': ('strength', 2),
  'ex_dumbbell_goblet_squat': ('strength', 3),
  'ex_barbell_deadlift': ('strength', 4),
  'ex_lever_leg_extension': ('strength', 5),
  'ex_dumbbell_lunge': ('strength', 6),
  'ex_side_bridge_v_2': ('strength', 7),
  'ex_walk_elliptical_cross_trainer': ('strength', 8),
  'machine_incline_chest_press': ('push', 0),
  'dumbbell_bench_press': ('push', 1),
  'dumbbell_fly': ('push', 2),
  'incline_barbell_bench_press': ('push', 3),
  'decline_barbell_bench_press': ('push', 4),
  'incline_push_up': ('push', 5),
  'decline_push_up': ('push', 6),
  'ex_dumbbell_seated_shoulder_press_parallel_grip': ('push', 7),
  'ex_weighted_front_plank': ('push', 8),
};

const _w = 336, _h = 372;
const _frame = ui.Rect.fromLTWH(0, 0, _w + 0.0, _h + 0.0);

int _theme(ExerciseCatalogEntry entry) => switch (entry.equipment) {
  ExerciseEquipment.barbell || ExerciseEquipment.ezBar => 0,
  ExerciseEquipment.dumbbell => 1,
  ExerciseEquipment.cable => 2,
  ExerciseEquipment.cardio => 4,
  ExerciseEquipment.kettlebell => 5,
  ExerciseEquipment.bands => 6,
  ExerciseEquipment.exerciseBall || ExerciseEquipment.medicineBall => 7,
  ExerciseEquipment.machine => 8,
  _ => entry.muscle == '有氧' ? 4 : 3,
};

Future<ui.Image> _decode(String path) async {
  final codec = await ui.instantiateImageCodec(await File(path).readAsBytes());
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

void _cell(
  ui.Canvas canvas,
  ui.Image sheet,
  int rows,
  int index, {
  double zoom = 1,
  double focus = .5,
}) {
  final width = sheet.width / 3;
  final height = sheet.height / rows;
  final h = (height - 14) / zoom;
  final w = h * _w / _h;
  final src = ui.Rect.fromLTWH(
    width * (index % 3) + (width - w) * focus,
    height * (index ~/ 3) + (height - h) * .5,
    w,
    h,
  );
  canvas.drawImageRect(
    sheet,
    src,
    _frame,
    ui.Paint()..filterQuality = ui.FilterQuality.high,
  );
}

/// The anatomical plate has a white page. Find the ink bounds so standing,
/// seated and floor movements can fill the same space without clipping.
Future<(ui.Rect, ui.Path)> _ink(ui.Image image) async {
  final rgba = (await image.toByteData())!.buffer.asUint8List();
  int left = image.width, right = 0, top = image.height, bottom = 0;
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final offset = (y * image.width + x) * 4;
      if (rgba[offset + 1] > 210 || rgba[offset + 3] < 32) continue;
      left = math.min(x, left);
      right = math.max(x, right);
      top = math.min(y, top);
      bottom = math.max(y, bottom);
    }
  }
  if (right <= left || bottom <= top) throw StateError('Empty exercise plate');
  // Trace the outside of the paper, not highlights on the athlete. This
  // lets light areas of the print keep their volume on a dark background.
  final w = image.width, h = image.height;
  final outside = List.filled(w * h, false);
  final pending = <int>[];
  void visit(int at) {
    if (outside[at] || rgba[4 * at + 1] < 225 && rgba[4 * at + 3] > 32) return;
    outside[at] = true;
    pending.add(at);
  }

  for (var x = 0; x < w; x++) {
    visit(x);
    visit((h - 1) * w + x);
  }
  for (var y = 0; y < h; y++) {
    visit(y * w);
    visit(y * w + w - 1);
  }
  while (pending.isNotEmpty) {
    final n = pending.removeLast();
    if (n % w != 0) visit(n - 1);
    if (n % w != w - 1) visit(n + 1);
    if (n >= w) visit(n - w);
    if (n < w * (h - 1)) visit(n + w);
  }
  final plate = ui.Path();
  for (int y = 0; y < h; y++) {
    for (var x = 0; x < w;) {
      if (outside[y * w + x]) {
        x++;
        continue;
      }
      final a = x;
      while (x < w && !outside[y * w + x]) {
        x++;
      }
      plate.addRect(ui.Rect.fromLTWH(a + 0.0, y + 0.0, x - a + 0.0, 1.0));
    }
  }
  return (
    ui.Rect.fromLTRB(left.toDouble(), top.toDouble(), right + 1.0, bottom + 1.0)
        .inflate(2)
        .intersect(
          ui.Rect.fromLTWH(
            0,
            0,
            image.width.toDouble(),
            image.height.toDouble(),
          ),
        ),
    plate,
  );
}

Future<void> _drawPlate(
  ui.Canvas canvas,
  ExerciseCatalogEntry entry,
  ui.Image studio,
) async {
  final id = int.parse(entry.sourceId);
  final x = ((id * 127) % 163) / 163;
  final y = ((id * 41) % 109) / 109;
  final area = ui.Offset(85 + 174 * x, 100 + 90 * y);
  _cell(
    canvas,
    studio,
    3,
    _theme(entry),
    zoom: 1.1 + y * .50,
    focus: .1 + x * .8,
  );
  canvas.drawRect(
    _frame,
    ui.Paint()
      ..shader = ui.Gradient.radial(area, 280, const [
        ui.Color(0xc7131312),
        ui.Color(0xea080809),
      ]),
  );
  // The focus mark is drawn behind the pose. It is never a proxy for it.
  final mark = ui.Paint()..style = ui.PaintingStyle.stroke;
  final radius = 86 + 26 * y;
  final circle = ui.Rect.fromCircle(
    center: ui.Offset(142 + 52 * x, 150),
    radius: radius,
  );
  canvas.drawArc(
    circle,
    -math.pi / 2,
    math.pi * 2,
    false,
    mark
      ..color = const ui.Color(0x55ffffff)
      ..strokeWidth = 1,
  );
  canvas.drawArc(
    circle,
    math.pi * (x + 1.05),
    .33 * math.pi,
    false,
    mark
      ..color = const ui.Color(0xeffe6b26)
      ..strokeWidth = 3.7,
  );
  final pose = await _decode(entry.thumbnailAsset);
  try {
    final (ink, silhouette) = await _ink(pose);
    final scale = math.min(286.0 / ink.width, 247.0 / ink.height);
    final box = ui.Rect.fromCenter(
      center: const ui.Offset(168, 147),
      width: ink.width * scale,
      height: ink.height * scale,
    );
    canvas.save();
    canvas.translate(box.left, box.top);
    canvas.scale(scale);
    canvas.translate(-ink.left, -ink.top);
    canvas.drawPath(
      silhouette,
      ui.Paint()
        ..color = const ui.Color(0xff060605)
        ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 3),
    );
    canvas.drawPath(
      silhouette,
      ui.Paint()
        ..color = const ui.Color(0xffdcdad6)
        ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, .55),
    );
    canvas.restore();
    const inkFilter = ui.ColorFilter.matrix([
      1.5,
      -.64,
      0,
      0,
      9,
      -.25,
      1.13,
      0,
      0,
      5,
      -1.05,
      1.9,
      0,
      0,
      6,
      0,
      -7.5,
      0,
      0,
      1785,
    ]);
    canvas.drawImageRect(
      pose,
      ink,
      box,
      ui.Paint()
        ..filterQuality = ui.FilterQuality.high
        ..colorFilter = inkFilter,
    );
    // The tiny plate code is a static index, independent of localization or
    // the order in the current plan. Avoid font-dependent bitmap generation.
    for (int i = 0; i < 14; i++) {
      final bit = (id >> i) & 1;
      final x = 303.0 - 3 * i;
      canvas.drawLine(
        ui.Offset(x, 34),
        ui.Offset(x, bit == 1 ? 46 : 39),
        ui.Paint()
          ..color = const ui.Color(0x90f5f4f0)
          ..strokeWidth = 1.65,
      );
    }
  } finally {
    pose.dispose();
  }
}

Future<void> _render(
  ExerciseCatalogEntry entry,
  Map<String, ui.Image> sheets,
  Directory out,
) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const ui.Color(0xff111110), ui.BlendMode.src);
  final photo = _photos[entry.slug];
  if (photo == null) {
    await _drawPlate(canvas, entry, sheets['studio']!);
  } else {
    final (asset, index) = photo;
    _cell(canvas, sheets[asset]!, asset.startsWith('pull') ? 2 : 3, index);
  }
  final picture = recorder.endRecording();
  final image = await picture.toImage(_w, _h);
  picture.dispose();
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final tmp = File('${out.path}/.${entry.sourceId}.png');
  await tmp.writeAsBytes(bytes!.buffer.asUint8List());
  try {
    final encoded = await Process.run('cwebp', [
      '-quiet',
      '-q',
      photo == null ? '74' : '86',
      '-m',
      '4',
      tmp.path,
      '-o',
      '${out.path}/${entry.sourceId}.webp',
    ]);
    if (encoded.exitCode != 0) {
      throw StateError('${entry.slug}: ${encoded.stderr}');
    }
  } finally {
    await tmp.delete();
  }
}

void main() {
  test(
    'render one cover for every catalog movement',
    () async {
      final out = Directory(
        Platform.environment['COVER_OUTPUT'] ?? 'assets/exercise_covers',
      )..createSync(recursive: true);
      final ids = Platform.environment['COVER_IDS']?.split(',').toSet();
      final catalog = exerciseCatalog
          .where(
            (e) =>
                ids == null || ids.contains(e.sourceId) || ids.contains(e.slug),
          )
          .toList();
      expect(catalog, isNotEmpty);
      expect(exerciseCatalog.map((e) => e.slug), containsAll(_photos.keys));
      expect(
        exerciseCatalog.map((e) => e.sourceId).toSet(),
        hasLength(exerciseCatalog.length),
      );
      final sheets = <String, ui.Image>{};
      try {
        for (final asset in [
          'studio',
          'training',
          'strength',
          'push',
          'pull',
          'pull_variations',
        ]) {
          sheets[asset] = await _decode('assets/today/$asset.webp');
        }
        for (int i = 0; i < catalog.length; i += 4) {
          await Future.wait(
            catalog.skip(i).take(4).map((e) => _render(e, sheets, out)),
          );
          if (i % 200 == 0) {
            stdout.writeln(
              'Rendered ${math.min(i + 4, catalog.length)}/${catalog.length}',
            );
          }
        }
        stdout.writeln('Wrote ${catalog.length} covers to ${out.path}.');
      } finally {
        for (final image in sheets.values) {
          image.dispose();
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 20)),
  );
}
