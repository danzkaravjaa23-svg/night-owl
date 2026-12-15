import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/constants/stickers.dart';
import 'package:night_owl_ub/features/feed/widgets/story_sticker.dart';

void main() {
  testWidgets('a sticker is moved, made larger with two fingers and removed',
      (tester) async {
    const canvas = Size(360, 640);
    final sticker = StorySticker(kOwlStickers.first);
    var selected = false, removed = false;
    await tester.pumpWidget(MaterialApp(
        home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox.fromSize(
                size: canvas,
                child: StatefulBuilder(
                    builder: (context, setState) => Stack(children: [
                          if (!removed)
                            StoryStickerView(
                                sticker: sticker,
                                canvas: canvas,
                                enabled: true,
                                selected: selected,
                                onSelect: () => setState(() => selected = true),
                                onChanged: () => setState(() {}),
                                onRemove: () => setState(() => removed = true)),
                        ]))))));
    final remove = find.byKey(const ValueKey('story-sticker-remove'));
    expect(remove, findsNothing);
    final at = Offset(canvas.width * 0.5, canvas.height * 0.35);
    await tester.timedDragFrom(
        at, const Offset(90, 128), const Duration(milliseconds: 300));
    await tester.pump();
    expect(sticker.center.dx, closeTo(0.75, 0.06));
    expect(sticker.center.dy, closeTo(0.55, 0.06));
    expect(remove, findsOneWidget);

    final center = Offset(sticker.center.dx * 360, sticker.center.dy * 640);
    final one = await tester.startGesture(center - const Offset(20, 0));
    final two = await tester.startGesture(center + const Offset(20, 0));
    for (var i = 0; i < 6; i++) {
      await one.moveBy(const Offset(-8, 0));
      await two.moveBy(const Offset(8, 0));
      await tester.pump();
    }
    await one.up();
    await two.up();
    await tester.pump();
    expect(sticker.scale, greaterThan(1.3));
    expect(sticker.scale, lessThanOrEqualTo(2.4));

    await tester.tap(remove);
    await tester.pump();
    expect(removed, isTrue);
    expect(tester.takeException(), isNull);
  });
}
