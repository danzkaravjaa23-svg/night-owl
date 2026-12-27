import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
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

    // Right beside the letters a tap places the caret.
    final letters = tester.getRect(find.byType(EditableText));
    await tester.tapAt(letters.centerLeft - const Offset(6, 0));
    await tester.pumpAndSettle();
    expect(written, isNull);
    expect(field().controller!.selection.baseOffset, 0);

    // Written over the story: a tap beside the words is "done" too.
    await tester.enterText(find.byType(TextField), 'сайн уу');
    await tester.tapAt(const Offset(200, 120));
    await tester.pumpAndSettle();
    expect(written, 'сайн уу');
    expect(
        (place.font, place.color, place.lines, place.ground), (2, 3, 1, true));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the words stand on the story as they were written',
      (tester) async {
    const screen = Size(390, 844);
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> show(Widget child) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
              // The app's own theme lends texts a height and fields a frame.
              theme: AppTheme.dark,
              home: child)));
      await tester.pump();
    }

    for (final words in ['сайн', 'өнөө орой Sugar дээр уулзъя, бүгд ирээрэй']) {
      for (final ground in [false, true]) {
        for (var font = 0; font < storyFonts.length; font++) {
          final place = StoryWordsPlace(font: font, ground: ground);
          await show(StoryTextWriter(text: words, place: place));
          final written = tester.getSize(find.byType(EditableText));
          await show(Scaffold(
              body: Center(
                  child: SizedBox.fromSize(
                      size: place.sizeOn(screen, words),
                      child: place.picture(screen, words)))));
          final drawn = tester.getSize(find.byType(StoryWords));
          final what = '$words, font $font, ground $ground';
          expect(written.height, closeTo(drawn.height, .5), reason: what);
          expect(tester.getRect(find.byType(StoryWords)).size.height,
              closeTo(drawn.height, .5),
              reason: 'not made smaller: $what');
        }
      }
    }
  });
}
