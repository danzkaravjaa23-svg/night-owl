import 'dart:convert';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/widgets/app_avatar.dart';
import 'package:night_owl_ub/core/widgets/authorized_media.dart';

/// What made the app look restless while it loaded (seen frame by frame).
void main() {
  testWidgets('a photo of a person never shows as an owl first',
      (tester) async {
    await tester.pumpWidget(const ProviderScope(
        child: MaterialApp(
            home:
                AppAvatar(imageUrl: 'https://example.test/me.jpg', size: 44))));
    bool asset(ImageProvider image) =>
        image is AssetImage ||
        image is ResizeImage && asset(image.imageProvider);
    expect(
        find.byWidgetPredicate(
            (widget) => widget is Image && asset(widget.image)),
        findsNothing);
    final photo =
        tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage));
    // The package lets the grey over a picture stay for a whole second.
    expect(photo.fadeOutDuration, photo.fadeInDuration);
    expect(photo.fadeOutDuration!.inMilliseconds, lessThan(200));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a photo already in memory may change the height of its page',
      (tester) async {
    // One white dot.
    final photo = MemoryImage(base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII='));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
        () => precacheImage(photo, tester.element(find.byType(SizedBox))));
    double? shape;
    await tester.pumpWidget(MaterialApp(
        home: StatefulBuilder(
            builder: (_, rebuild) => Column(children: [
                  Text('$shape'),
                  Builder(
                      builder: (_) => SizeReportingImage(
                          provider: photo,
                          onSize: (size) => rebuild(
                              () => shape = size.width / size.height))),
                ]))));
    expect(tester.takeException(), isNull);
    await tester.pump();
    expect(find.text('1.0'), findsOneWidget);
  });

  test('small pictures of a person share one decoded size', () {
    expect({
      for (final size in const [26.0, 44.0, 56.0, 64.0])
        AppAvatar.decodeWidth(size)
    }, {
      192
    });
    expect(AppAvatar.decodeWidth(96), 288);
  });
}
