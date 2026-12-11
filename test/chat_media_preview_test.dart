import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image/image.dart' as img;
import 'package:night_owl_ub/features/dm/services/chat_media.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_media_preview.dart';

/// A 400x200 PNG: left half red, right half blue.
Uint8List _redBlue() {
  final picture = img.Image(width: 400, height: 200);
  img.fillRect(picture,
      x1: 0, y1: 0, x2: 199, y2: 199, color: img.ColorRgb8(255, 0, 0));
  img.fillRect(picture,
      x1: 200, y1: 0, x2: 399, y2: 199, color: img.ColorRgb8(0, 0, 255));
  return img.encodePng(picture);
}

void main() {
  setUp(() => GoogleFonts.config.allowRuntimeFetching = false);

  /// Opens the preview; the returned function gives `(closed, draft)`.
  Future<(bool, ChatMediaDraft?) Function()> open(
      WidgetTester tester, Uint8List photo) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ChatMediaDraft? result;
    var done = false;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Center(
                child: ElevatedButton(
                    onPressed: () async {
                      result = await showChatMediaPreview(
                          context, ChatMediaPick.photo(photo),
                          recipient: 'peer');
                      done = true;
                    },
                    child: const Text('open'))))));
    await tester.tap(find.text('open'));
    await tester.pump();
    // Decoding the picture runs off the test clock.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const ValueKey('chat-preview-rotate')), findsOneWidget);
    return () => (done, result);
  }

  Future<void> send(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('chat-preview-send')));
    await tester.pump();
    // Cropping and encoding also run off the test clock.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 600)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('an untouched photo is sent exactly as it was picked',
      (tester) async {
    final photo = _redBlue();
    final result = await open(tester, photo);
    await tester.enterText(
        find.byKey(const ValueKey('chat-preview-caption')), '  hello  ');
    await send(tester);
    final (closed, draft0) = result();
    expect(closed, isTrue);
    final draft = draft0!;
    expect(draft.photo, same(photo));
    expect(draft.caption, 'hello');
    expect(draft.video, isNull);
  });

  testWidgets('a turn and a square crop change the picture that is sent',
      (tester) async {
    final photo = _redBlue();
    final result = await open(tester, photo);
    await tester.tap(find.byKey(const ValueKey('chat-preview-rotate')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('chat-preview-shape-1:1')));
    await tester.pump();
    await send(tester);
    final (closed, draft0) = result();
    expect(closed, isTrue);
    final draft = draft0!;
    expect(draft.photo, isNot(same(photo)));
    final out = img.decodeJpg(draft.photo!)!;
    // Turned: 200 wide, 400 tall; the square keeps its middle 200x200.
    expect((out.width, out.height), (200, 200));
    // After a clockwise turn red is on top and blue below.
    expect(out.getPixel(100, 20).r, greaterThan(180));
    expect(out.getPixel(100, 180).b, greaterThan(180));
  });

  testWidgets('the keyboard lifts the caption but leaves the crop alone',
      (tester) async {
    final result = await open(tester, _redBlue());
    await tester.tap(find.byKey(const ValueKey('chat-preview-rotate')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('chat-preview-shape-1:1')));
    await tester.pump();
    final frame = find.byType(InteractiveViewer);
    final before = tester.getRect(frame);
    final caption = find.byKey(const ValueKey('chat-preview-caption'));
    final captionBefore = tester.getRect(caption);

    // The keyboard opens for the caption.
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    // Same frame, same place: the crop in progress is not started over.
    expect(tester.getRect(frame), before);
    // The caption row rode up above the keyboard.
    expect(tester.getRect(caption).bottom, lessThanOrEqualTo(844 - 320));
    expect(tester.getRect(caption).top, lessThan(captionBefore.top));

    tester.view.resetViewInsets();
    await tester.pump();
    await send(tester);
    final (closed, draft) = result();
    expect(closed, isTrue);
    final out = img.decodeJpg(draft!.photo!)!;
    expect((out.width, out.height), (200, 200));
  });

  testWidgets('closing the preview returns nothing', (tester) async {
    final result = await open(tester, _redBlue());
    await tester.tap(find.byTooltip('Болих'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(result(), (true, null));
    expect(find.byType(ChatMediaPreview), findsNothing);
  });
}
