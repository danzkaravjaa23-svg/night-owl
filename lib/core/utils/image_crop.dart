import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Decodes [bytes] for on-screen editing (EXIF orientation applied).
Future<ui.Image> decodePicture(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

/// The size of [image] after [quarterTurns] clockwise quarter turns.
ui.Size turnedSize(ui.Image image, int quarterTurns) => quarterTurns.isOdd
    ? ui.Size(image.height.toDouble(), image.width.toDouble())
    : ui.Size(image.width.toDouble(), image.height.toDouble());

/// JPEG bytes of [image] turned clockwise by [quarterTurns] and cut to
/// [crop] (a rectangle in the turned picture's pixels; the whole picture
/// when null). The long side of the result is at most [maxSide]. [filter] is
/// a colour matrix for the picture; [draw] paints on top of it, in the
/// picture's own (not turned) pixels.
Future<Uint8List> cropPictureToJpeg(ui.Image image,
    {int quarterTurns = 0,
    ui.Rect? crop,
    List<double>? filter,
    void Function(ui.Canvas canvas)? draw,
    int maxSide = 1600,
    int quality = 86}) async {
  final turns = quarterTurns % 4;
  final full = ui.Offset.zero & turnedSize(image, turns);
  final area = (crop ?? full).intersect(full);
  if (area.width < 1 || area.height < 1) {
    throw ArgumentError('The crop is outside the picture');
  }
  final scale = math.min(1.0, maxSide / math.max(area.width, area.height));
  final width = math.max(1, (area.width * scale).round());
  final height = math.max(1, (area.height * scale).round());
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  // JPEG has no transparency: transparent pixels become white, not black.
  canvas.drawRect(ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF));
  canvas.scale(scale);
  canvas.translate(-area.left, -area.top);
  final w = image.width.toDouble(), h = image.height.toDouble();
  switch (turns) {
    case 1:
      canvas.translate(h, 0);
      canvas.rotate(math.pi / 2);
    case 2:
      canvas.translate(w, h);
      canvas.rotate(math.pi);
    case 3:
      canvas.translate(0, w);
      canvas.rotate(-math.pi / 2);
  }
  final paint = ui.Paint()..filterQuality = ui.FilterQuality.high;
  if (filter != null) paint.colorFilter = ui.ColorFilter.matrix(filter);
  canvas.drawImage(image, ui.Offset.zero, paint);
  draw?.call(canvas);
  final picture = recorder.endRecording();
  final cut = await picture.toImage(width, height);
  picture.dispose();
  try {
    final data = await cut.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (data == null) throw StateError('The picture could not be read');
    return compute(_encodeJpeg, (
      rgba: Uint8List.fromList(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes)),
      width: width,
      height: height,
      quality: quality
    ));
  } finally {
    cut.dispose();
  }
}

Uint8List _encodeJpeg(
        ({Uint8List rgba, int width, int height, int quality}) job) =>
    img.encodeJpg(
        img.Image.fromBytes(
            width: job.width,
            height: job.height,
            bytes: job.rgba.buffer,
            bytesOffset: job.rgba.offsetInBytes,
            numChannels: 4,
            order: img.ChannelOrder.rgba),
        quality: job.quality);
