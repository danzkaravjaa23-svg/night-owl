import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:night_owl_ub/features/post/widgets/text_post_card.dart';

void main() {
  testWidgets('a words-only post is drawn as a 4:5 picture', (tester) async {
    const text = 'Өнөө орой Sugar Lounge-д уулзъя! 🎉 Зураггүй пост.';
    final jpeg = await tester.runAsync(() => renderTextCardJpeg(text, 0));
    final out = img.decodeJpg(jpeg!)!;
    expect((out.width, out.height), (1080, 1350));
    // The background starts with the first colour of the chosen gradient.
    final corner = out.getPixel(4, 4);
    expect(corner.r, closeTo(0x7B, 28));
    expect(corner.b, closeTo(0xFF, 28));
    // The words are drawn in white around the middle of the card.
    var white = 0;
    for (var y = 400; y < 950; y += 3) {
      for (var x = 120; x < 960; x += 3) {
        final p = out.getPixel(x, y);
        if (p.r > 240 && p.g > 240 && p.b > 240) white++;
      }
    }
    expect(white, greaterThan(400));
    // Small enough to upload quickly.
    expect(jpeg.length, lessThan(600 * 1024));
    final keep = Platform.environment['TEXT_CARD_OUT'];
    if (keep != null) File(keep).writeAsBytesSync(jpeg);
  });

  testWidgets('every background draws, and long text still fits',
      (tester) async {
    final long = List.filled(30, 'урт бичвэр').join(' ');
    expect(long.length, lessThanOrEqualTo(textCardMaxLength + 30));
    for (var style = 0; style < textCardBackgrounds.length; style++) {
      await tester.pumpWidget(MaterialApp(
          home: Center(
              child: SizedBox(
                  width: 224, child: TextPostCard(text: long, style: style)))));
      expect(tester.takeException(), isNull);
      expect(find.byType(TextPostCard), findsOneWidget);
    }
  });
}
