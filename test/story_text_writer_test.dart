import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:night_owl_ub/features/feed/widgets/story_overlays.dart';
import 'package:night_owl_ub/features/feed/widgets/story_sticker.dart';
import 'package:night_owl_ub/features/feed/widgets/story_text_writer.dart';

/// The words of a story are written over it, as they will look on it.
void main() {
  setUp(() => GoogleFonts.config.allowRuntimeFetching = false);

  testWidgets('font, colour, side and ground are chosen while writing',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final place = StoryWordsPlace();
    String? written;
    await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
            home: Builder(
                builder: (context) => TextButton(
                    onPressed: () async => written = await writeStoryWords(
                        context,
                        text: 'сайн',
                        place: place),
                    child: const Text('open'))))));
    Future<void> tap(String key) async {
      await tester.tap(find.byKey(ValueKey(key)));
      await tester.pump();
    }

    TextField field() => tester.widget(find.byType(TextField));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(field().controller!.text, 'сайн');
    await tap('story-font-2');
    await tap('story-text-colors');
    await tap('story-color-3');
    expect(field().style!.color, storyTextColors[3]);
    await tap('story-text-ground');
    expect(field().style!.color, Colors.black, reason: 'read on yellow');
    await tap('story-text-side');
    expect(field().textAlign, TextAlign.left);

    // Written over the story: a tap beside the words is "done" too.
    await tester.enterText(find.byType(TextField), 'сайн уу');
    await tester.tapAt(const Offset(200, 120));
    await tester.pumpAndSettle();
    expect(written, 'сайн уу');
    expect(
        (place.font, place.color, place.lines, place.ground), (2, 3, 1, true));
    expect(tester.takeException(), isNull);
  });
}
