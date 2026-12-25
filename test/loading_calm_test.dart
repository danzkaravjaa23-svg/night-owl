import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/widgets/app_avatar.dart';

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
