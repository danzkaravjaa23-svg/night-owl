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

    // The corner changes the size with one finger, and leaves the place.
    final before = sticker.scale, place = sticker.center;
    await tester.timedDrag(find.byKey(const ValueKey('story-sticker-size')),
        const Offset(-40, -40), const Duration(milliseconds: 300));
    await tester.pump();
    expect(sticker.scale, lessThan(before * 0.85));
    expect(sticker.center, place);

    // The other corner turns it: a quarter around the middle, then a little
    // off, which counts as straight.
    final size = sticker.scale;
    final middle = Offset(place.dx * 360, place.dy * 640);
    Future<void> turn(double by) async {
      final knob = find.byKey(const ValueKey('story-sticker-turn'));
      final from = tester.getCenter(knob) - middle;
      final to = Offset.fromDirection(from.direction + by, from.distance);
      final finger = await tester.startGesture(middle + from);
      await finger.moveBy(const Offset(-20, 0)); // past the first slop
      await finger.moveTo(middle + to);
      await finger.up();
      await tester.pump();
    }

    sticker.angle = 0;
    await tester.pump();
    await turn(0.8);
    expect(sticker.angle, closeTo(0.8, 0.25));
    expect(sticker.scale, size);
    expect(sticker.center, place);
    sticker.angle = 0;
    await tester.pump();
    await turn(0.02);
    expect(sticker.angle, 0);

    await tester.tap(remove);
    await tester.pump();
    expect(removed, isTrue);
    expect(tester.takeException(), isNull);
  });

  test('stickers of a video story are saved and read back; words are not', () {
    final sticker = StorySticker(kOwlStickers.first,
        center: const Offset(0.25, 0.8), scale: 1.5, angle: -0.4);
    final back = StorySticker.listFrom([
      sticker.toJson(),
      StorySticker('❤️').toJson(),
      {'t': 'гадны үг', 'x': 0.5, 'y': 0.5, 's': 1, 'a': 0},
      {'t': '🔥', 'x': 9, 'y': -3, 's': 40, 'a': 0},
      {'t': '🔥', 'x': 0.5},
      'nonsense',
    ]);
    expect(back.map((s) => s.text), [kOwlStickers.first, '❤️', '🔥']);
    expect(back.first.center, const Offset(0.25, 0.8));
    expect(back.first.scale, 1.5);
    expect(back.first.angle, -0.4);
    expect(back.last.center, const Offset(1, 0));
    expect(back.last.scale, StorySticker.maxScale);
    expect(StorySticker.listFrom(null), isEmpty);
  });

  testWidgets('a published video story shows them where they were put',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
                width: 400,
                height: 600,
                child: StoryStickersLayer(stickers: [
                  StorySticker('🔥', center: const Offset(0.25, 0.75))
                ])))));
    expect(tester.getCenter(find.text('🔥')), const Offset(100, 450));
  });

  test('the place of the words travels among the stickers', () {
    final place = StoryWordsPlace(
        center: const Offset(0.2, 0.7),
        scale: 1.8,
        angle: 0.3,
        font: 2,
        color: 4);
    final saved = [StorySticker('🔥').toJson(), place.toJson()];
    final back = StoryWordsPlace.from(saved)!;
    expect(back.center, const Offset(0.2, 0.7));
    expect((back.scale, back.angle, back.font, back.color), (1.8, 0.3, 2, 4));
    expect((back.lines, back.ground), (0, false));
    final boxed = StoryWordsPlace(lines: 2, ground: true);
    final kept = StoryWordsPlace.from([boxed.toJson()])!;
    expect((kept.align, kept.ground), (TextAlign.right, true));
    // A ground needs room around the words.
    const canvas = Size(390, 844);
    expect(boxed.sizeOn(canvas, 'owl').width,
        greaterThan(StoryWordsPlace().sizeOn(canvas, 'owl').width));
    // Builds that know only stickers do not take it for one.
    expect(StorySticker.listFrom(saved).map((s) => s.text), ['🔥']);
    expect(StoryWordsPlace.from([StorySticker('🔥').toJson()]), isNull);
    expect(StoryWordsPlace.from(null), isNull);
    final odd = StoryWordsPlace.from([
      {...place.toJson(), 'x': 7, 's': 90, 'f': 12, 'c': 'red'}
    ])!;
    expect((odd.center.dx, odd.scale, odd.font, odd.color),
        (1, StorySticker.maxScale, 0, 0));
  });

  testWidgets('words are dragged, and pinched to another size', (tester) async {
    final place = StoryWordsPlace();
    var edited = 0;
    await tester.pumpWidget(MaterialApp(
        home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
                width: 400,
                height: 600,
                child: StatefulBuilder(builder: (_, setState) {
                  const canvas = Size(400, 600);
                  return Stack(children: [
                    StoryStickerView(
                        sticker: place,
                        canvas: canvas,
                        enabled: true,
                        selected: true,
                        words: (
                          size: place.sizeOn(canvas, 'Сайн уу'),
                          child: place.picture(canvas, 'Сайн уу'),
                          onTap: () => edited++
                        ),
                        onSelect: () {},
                        onChanged: () => setState(() {}),
                        onRemove: () {})
                  ]);
                })))));
    final words = find.text('Сайн уу', findRichText: true);
    expect(tester.getCenter(words).dx, closeTo(200, 1));
    await tester.tap(words);
    expect(edited, 1);
    await tester.drag(words, const Offset(-60, 120));
    await tester.pump();
    expect(place.center.dy, greaterThan(0.6));
    expect(place.center.dx, lessThan(0.4));
    final small = tester.getRect(find.byType(FittedBox)).width;
    final at = tester.getCenter(words);
    final one = await tester.startGesture(at - const Offset(12, 0));
    final two = await tester.startGesture(at + const Offset(12, 0));
    await one.moveBy(const Offset(-30, 0));
    await two.moveBy(const Offset(30, 0));
    await tester.pump();
    await one.up();
    await two.up();
    expect(place.scale, greaterThan(1.2));
    expect(tester.getRect(find.byType(FittedBox)).width, greaterThan(small));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a published video story shows its words where they were put',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
                width: 400,
                height: 600,
                child: StoryWordsLayer(
                    place: StoryWordsPlace(center: const Offset(0.5, 0.25)),
                    words: 'Сайн уу')))));
    final at = tester.getCenter(find.text('Сайн уу', findRichText: true));
    expect(at.dx, closeTo(200, 1));
    expect(at.dy, closeTo(150, 1));
  });
}
