import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:night_owl_ub/core/utils/image_compress.dart';
import 'package:night_owl_ub/core/utils/image_crop.dart';
import 'package:night_owl_ub/core/utils/photo_info.dart';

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
  test('a photo leaves the phone without the place it was taken', () async {
    final taken = img.Image(width: 40, height: 20);
    taken.exif.imageIfd
      ..orientation = 6
      ..['Model'] = 'Phone';
    taken.exif.gpsIfd.setGpsLocation(latitude: 47.9188, longitude: 106.9176);
    final photo = img.encodeJpg(taken);
    expect(img.decodeJpgExif(photo)!.gpsIfd.gpsLatitude, isNotNull,
        reason: 'the photo to start with knows its place');

    final clean = withoutCameraInfo(photo);
    final left = img.decodeJpgExif(clean)!;
    expect(left.gpsIfd.isEmpty, isTrue);
    expect(left.imageIfd.keys.toList(), [0x0112], reason: 'only the way up');
    expect(left.imageIfd.orientation, 6);
    expect(img.decodeJpg(clean)!.width, img.decodeJpg(photo)!.width);
    expect(withoutCameraInfo(clean), clean);

    final small = await compressToJpeg(photo);
    expect(img.decodeJpgExif(small)?.gpsIfd.isEmpty ?? true, isTrue);
    expect(img.decodeJpg(small)!.width, 20, reason: 'turned the right way up');
    final other = Uint8List.fromList([1, 2, 3, 4, 5]);
    expect(withoutCameraInfo(other), same(other));
  });

  test('a smaller photo is mixed from all of its pixels', () async {
    // Lines one pixel wide, white and black: half as large they are grey.
    final lines = img.Image(width: 64, height: 64);
    for (final pixel in lines) {
      final light = pixel.x.isEven ? 255 : 0;
      pixel.setRgb(light, light, light);
    }
    final small = img.decodeJpg(
        await compressToJpeg(img.encodePng(lines), maxDim: 32))!;
    expect(small.width, 32);
    expect(small.getPixel(16, 16).r, inInclusiveRange(100, 155));
  });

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
