import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:night_owl_ub/core/utils/image_crop.dart';

/// A 4x2 picture: left half red, right half blue.
Future<ui.Image> _redBlue() {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(const ui.Rect.fromLTWH(0, 0, 200, 200),
      ui.Paint()..color = const ui.Color(0xFFFF0000));
  canvas.drawRect(const ui.Rect.fromLTWH(200, 0, 200, 200),
      ui.Paint()..color = const ui.Color(0xFF0000FF));
  return recorder.endRecording().toImage(400, 200);
}

bool _isRed(img.Pixel p) => p.r > 180 && p.b < 90;
bool _isBlue(img.Pixel p) => p.b > 180 && p.r < 90;

void main() {
  testWidgets('the whole picture keeps its size and colours', (tester) async {
    final jpeg = await tester.runAsync(() async {
      final image = await _redBlue();
      return cropPictureToJpeg(image);
    });
    final out = img.decodeJpg(jpeg!)!;
    expect((out.width, out.height), (400, 200));
    expect(_isRed(out.getPixel(50, 100)), isTrue);
    expect(_isBlue(out.getPixel(350, 100)), isTrue);
  });

  testWidgets('a crop keeps only its rectangle', (tester) async {
    final jpeg = await tester.runAsync(() async {
      final image = await _redBlue();
      return cropPictureToJpeg(image,
          crop: const ui.Rect.fromLTWH(200, 0, 200, 200));
    });
    final out = img.decodeJpg(jpeg!)!;
    expect((out.width, out.height), (200, 200));
    expect(_isBlue(out.getPixel(20, 100)), isTrue);
    expect(_isBlue(out.getPixel(180, 100)), isTrue);
  });

  testWidgets('a quarter turn clockwise puts the left side on top',
      (tester) async {
    final jpeg = await tester.runAsync(() async {
      final image = await _redBlue();
      expect(turnedSize(image, 1), const ui.Size(200, 400));
      return cropPictureToJpeg(image, quarterTurns: 1);
    });
    final out = img.decodeJpg(jpeg!)!;
    expect((out.width, out.height), (200, 400));
    expect(_isRed(out.getPixel(100, 50)), isTrue);
    expect(_isBlue(out.getPixel(100, 350)), isTrue);
  });

  testWidgets('a large crop is scaled down to the longest side allowed',
      (tester) async {
    final jpeg = await tester.runAsync(() async {
      final image = await _redBlue();
      return cropPictureToJpeg(image, maxSide: 100);
    });
    final out = img.decodeJpg(jpeg!)!;
    expect((out.width, out.height), (100, 50));
  });

  testWidgets('a crop outside the picture is refused', (tester) async {
    Object? error;
    await tester.runAsync(() async {
      final image = await _redBlue();
      try {
        await cropPictureToJpeg(image,
            crop: const ui.Rect.fromLTWH(900, 900, 50, 50));
      } catch (e) {
        error = e;
      }
    });
    expect(error, isArgumentError);
  });
}
