import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/constants/stickers.dart';
import 'package:night_owl_ub/core/widgets/owl_sticker.dart';

void main() {
  test('every sticker has its own artwork in the bundle', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('- assets/stickers/'));
    final assets = <String>{};
    for (final sticker in kOwlStickers) {
      final asset = owlStickerAsset(sticker);
      expect(asset, isNotNull, reason: sticker);
      expect(File(asset!).existsSync(), isTrue, reason: asset);
      assets.add(asset);
      // Padding around the text does not change which sticker it is.
      expect(owlStickerAsset(' $sticker '), asset);
    }
    expect(assets, hasLength(kOwlStickers.length));
    // Every picture in the folder belongs to a sticker.
    final files = Directory('assets/stickers')
        .listSync()
        .map((f) => f.path.replaceAll('\\', '/'))
        .where((path) => path.endsWith('.webp'))
        .toSet();
    expect(files, assets);
  });

  test('ordinary text is not a sticker', () {
    expect(owlStickerAsset('ГАЛ ГАЛ'), isNull);
    expect(owlStickerAsset(''), isNull);
    expect(isOwlSticker('🦉'), isFalse);
  });

  testWidgets('a sticker is its picture, read aloud as its text',
      (tester) async {
    final sticker = kOwlStickers.first;
    await tester.pumpWidget(
        MaterialApp(home: Center(child: OwlSticker(sticker, size: 148))));
    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as ResizeImage).imageProvider,
        const AssetImage('assets/stickers/owl_fire.webp'));
    expect(image.semanticLabel, sticker);
    expect(tester.getSize(find.byType(Image)), const Size(148, 148));
    expect(find.text(sticker), findsNothing);
  });

  testWidgets('text without artwork falls back to the pill', (tester) async {
    await tester.pumpWidget(
        const MaterialApp(home: Center(child: OwlSticker('🦉 шинэ'))));
    expect(find.byType(Image), findsNothing);
    expect(find.text('🦉 шинэ'), findsOneWidget);
  });
}
