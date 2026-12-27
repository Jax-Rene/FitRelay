import 'dart:ui' as ui;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';

/// Decode pixels once, encode a bounded still without EXIF, GPS or file paths.
/// Keep ≤ 4 MB in total even if all four images are selected.
Future<Uint8List> prepareCoursePhoto(XFile file) async {
  if (await file.length() > 32 << 20) {
    throw const FormatException('图片过大，请裁剪至课程区域');
  }
  final Uint8List rgba;
  final int width;
  final int height;
  final buffer = await ui.ImmutableBuffer.fromUint8List(
    await file.readAsBytes(),
  );
  try {
    final info = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (info.width <= 0 || info.height <= 0) {
        throw const FormatException('无法读取这张图片，请换一张截图');
      }
      final longest = math.max(info.width, info.height);
      final scale = math.min(1.0, 2560 / longest);
      final codec = await info.instantiateCodec(
        targetWidth: math.max(1, (info.width * scale).round()),
        targetHeight: math.max(1, (info.height * scale).round()),
      );
      try {
        final frame = await codec.getNextFrame();
        final pixels = frame.image;
        try {
          final data = await pixels.toByteData(
            format: ui.ImageByteFormat.rawStraightRgba,
          );
          if (data == null) throw const FormatException('无法读取这张图片，请换一张截图');
          rgba = data.buffer.asUint8List(
            data.offsetInBytes,
            data.lengthInBytes,
          );
          width = pixels.width;
          height = pixels.height;
        } finally {
          pixels.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      info.dispose();
    }
  } finally {
    buffer.dispose();
  }
  return await compute(_encodePhoto, (rgba, width, height));
}

Uint8List _encodePhoto((Uint8List, int, int) source) {
  final (bytes, width, height) = source;
  final pixelCount = width * height;
  if (bytes.length < pixelCount * 4) {
    throw const FormatException('无法读取这张图片，请换一张截图');
  }
  // Composite straight RGBA onto white in-place and pack to 3-channel RGB.
  for (var src = 0, dst = 0; dst < pixelCount * 3; src += 4, dst += 3) {
    final r = bytes[src];
    final g = bytes[src + 1];
    final b = bytes[src + 2];
    final a = bytes[src + 3];
    if (a == 255) {
      bytes[dst] = r;
      bytes[dst + 1] = g;
      bytes[dst + 2] = b;
    } else if (a == 0) {
      bytes[dst] = 255;
      bytes[dst + 1] = 255;
      bytes[dst + 2] = 255;
    } else {
      final bg = 255 * (255 - a) + 127;
      bytes[dst] = (r * a + bg) ~/ 255;
      bytes[dst + 1] = (g * a + bg) ~/ 255;
      bytes[dst + 2] = (b * a + bg) ~/ 255;
    }
  }
  var photo = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: bytes.buffer,
    bytesOffset: bytes.offsetInBytes,
    numChannels: 3,
    order: img.ChannelOrder.rgb,
  );
  const qualities = [90, 78, 68];
  for (var i = 0; i < qualities.length; i++) {
    final encoded = img.encodeJpg(photo, quality: qualities[i]);
    if (encoded.length <= 1 << 20) return encoded;
    if (i + 1 < qualities.length) {
      photo = img.copyResize(
        photo,
        width: math.max(1, (photo.width * .80).round()),
        interpolation: img.Interpolation.linear,
      );
    }
  }
  throw const FormatException('图片内容过大，建议把课程分成两张截图');
}
