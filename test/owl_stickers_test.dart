import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/constants/stickers.dart';
import 'package:night_owl_ub/core/widgets/owl_sticker.dart';

Set<String> _webpIn(String folder) => Directory(folder)
    .listSync()
    .map((f) => f.path.replaceAll('\\', '/'))
    .where((path) => path.endsWith('.webp'))
    .toSet();

/// The asset an [Image] shows, whatever size it is decoded at.
String _assetOf(Image image) {
  final provider = image.image;
  final asset = provider is ResizeImage ? provider.imageProvider : provider;
  return (asset as AssetImage).assetName;
}

void main() {
  test('every sticker has its own artwork in the bundle', () {
    // A Windows checkout has CRLF line ends.
    final pubspec =
        File('pubspec.yaml').readAsStringSync().replaceAll('\r\n', '\n');
    expect(pubspec, contains('- assets/stickers/\n'));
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
    expect(_webpIn('assets/stickers'), assets);
  });

  test('every sticker has a moving picture that really is animated', () {
    // A Windows checkout has CRLF line ends.
    final pubspec =
        File('pubspec.yaml').readAsStringSync().replaceAll('\r\n', '\n');
    expect(pubspec, contains('- assets/stickers/animated/\n'));
    final assets = <String>{};
    for (final sticker in kOwlStickers) {
      final asset = owlStickerAnimation(sticker);
      expect(asset, isNotNull, reason: sticker);
      final file = File(asset!);
      expect(file.existsSync(), isTrue, reason: asset);
      // An animated WebP says so in its header (RIFF....WEBPVP8X + ANIM).
      final bytes = file.readAsBytesSync();
      final head = String.fromCharCodes(bytes.take(64));
      expect(head.startsWith('RIFF'), isTrue, reason: asset);
      expect(head.contains('WEBPVP8X'), isTrue, reason: asset);
      expect(head.contains('ANIM'), isTrue, reason: asset);
      // Small enough to ship ten of them.
      expect(bytes.length, lessThan(600 * 1024), reason: asset);
      assets.add(asset);
    }
    expect(assets, hasLength(kOwlStickers.length));
    expect(_webpIn('assets/stickers/animated'), assets);
  });

  test('ordinary text is not a sticker', () {
    expect(owlStickerAsset('ГАЛ ГАЛ'), isNull);
    expect(owlStickerAnimation('ГАЛ ГАЛ'), isNull);
    expect(owlStickerAsset(''), isNull);
    expect(isOwlSticker('🦉'), isFalse);
  });

  testWidgets('a sticker is its picture, read aloud as its text',
      (tester) async {
    final sticker = kOwlStickers.first;
    await tester.pumpWidget(
        MaterialApp(home: Center(child: OwlSticker(sticker, size: 148))));
    final image = tester.widget<Image>(find.byType(Image));
    expect(_assetOf(image), 'assets/stickers/owl_fire.webp');
    expect(image.semanticLabel, sticker);
    expect(tester.getSize(find.byType(Image)), const Size(148, 148));
    expect(find.text(sticker), findsNothing);
  });

  testWidgets('an animated sticker plays its moving picture', (tester) async {
    final sticker = kOwlStickers.first;
    await tester.pumpWidget(MaterialApp(
        home: Center(child: OwlSticker(sticker, size: 148, animated: true))));
    final shown =
        tester.widgetList<Image>(find.byType(Image)).map(_assetOf).toList();
    // The moving picture, with the still one in its place until it loads.
    expect(shown.first, 'assets/stickers/animated/owl_fire.webp');
    expect(shown, contains('assets/stickers/owl_fire.webp'));
    expect(tester.getSize(find.byType(Image).first), const Size(148, 148));
  });

  testWidgets('with less motion asked for, the sticker stays still',
      (tester) async {
    final sticker = kOwlStickers.first;
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Center(
                child: OwlSticker(sticker, size: 148, animated: true)))));
    final image = tester.widget<Image>(find.byType(Image));
    expect(_assetOf(image), 'assets/stickers/owl_fire.webp');
  });

  testWidgets('text without artwork falls back to the pill', (tester) async {
    await tester.pumpWidget(
        const MaterialApp(home: Center(child: OwlSticker('🦉 шинэ'))));
    expect(find.byType(Image), findsNothing);
    expect(find.text('🦉 шинэ'), findsOneWidget);
  });
}
