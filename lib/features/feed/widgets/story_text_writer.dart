import 'package:flutter/material.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_motion.dart';
import 'story_overlays.dart';
import 'story_sticker.dart';
import 'tag_suggestions.dart';

/// The words of a story are written over the story itself, as they will look
/// on it. Gives the words back; their font, colour, side and ground are kept
/// in [place].
Future<String> writeStoryWords(BuildContext context,
        {required String text, required StoryWordsPlace place}) async =>
    await Navigator.of(context, rootNavigator: true).push(
        PageRouteBuilder<String>(
            opaque: false,
            transitionDuration:
                AppMotion.duration(context, const Duration(milliseconds: 180)),
            pageBuilder: (_, __, ___) =>
                StoryTextWriter(text: text, place: place),
            transitionsBuilder: (_, shown, __, child) =>
                FadeTransition(opacity: shown, child: child))) ??
    text;

class StoryTextWriter extends StatefulWidget {
  final String text;
  final StoryWordsPlace place;
  const StoryTextWriter({super.key, required this.text, required this.place});

  @override
  State<StoryTextWriter> createState() => _StoryTextWriterState();
}

class _StoryTextWriterState extends State<StoryTextWriter> {
  late final _words = TextEditingController(text: widget.text);
  bool _colors = false; // the row shows colours, not fonts

  StoryWordsPlace get _place => widget.place;

  @override
  void dispose() {
    _words.dispose();
    super.dispose();
  }

  void _done() => Navigator.of(context).pop(_words.text);

  Widget _tool(String key, String name, Widget icon, VoidCallback onTap,
          {bool on = false}) =>
      IconButton(
          key: ValueKey('story-text-$key'),
          tooltip: name,
          isSelected: on,
          style: IconButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: on ? Colors.white24 : Colors.transparent,
              shape: RoundedRectangleBorder(borderRadius: AppRadii.smR)),
          onPressed: () => setState(onTap),
          icon: icon);

  Widget _dot(Color color, double size, {bool ring = false}) => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: ring ? 3 : 1.5)));

  Widget _fontChip(int font) {
    final chosen = font == _place.font;
    return Center(
        child: Semantics(
            selected: chosen,
            child: InkWell(
                key: ValueKey('story-font-$font'),
                borderRadius: AppRadii.smR,
                onTap: () => setState(() => _place.font = font),
                child: Ink(
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.x3, vertical: 10),
                    decoration: BoxDecoration(
                        color: chosen ? Colors.white : Colors.transparent,
                        borderRadius: AppRadii.smR),
                    child: Text(tr(storyFonts[font].name),
                        style: storyFonts[font].style(15).copyWith(
                            height: 1.2,
                            color: chosen ? Colors.black : Colors.white))))));
  }

  @override
  Widget build(BuildContext context) {
    final letters = StoryWordsPlace.letters(MediaQuery.sizeOf(context));
    return PopScope(
      canPop: false,
      // Going back keeps what was written, as "Болсон" does.
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _done();
      },
      child: Scaffold(
        backgroundColor: Colors.black.withValues(alpha: .6),
        body: SafeArea(
          child: Column(children: [
            Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                    onPressed: _done,
                    child: Text(tr('Болсон'),
                        style: AppTextStyles.labelLg
                            .copyWith(color: Colors.white)))),
            Expanded(
                child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    excludeFromSemantics: true, // the button says it
                    onTap: _done,
                    child: Center(
                        child: SingleChildScrollView(
                            child: MediaQuery.withNoTextScaling(
                                child: IntrinsicWidth(
                                    child: Container(
                                        // The lines break where they will on
                                        // the story; the caret takes 3.
                                        constraints: BoxConstraints(
                                            maxWidth: StoryWordsPlace.width(
                                                    MediaQuery.sizeOf(
                                                        context)) +
                                                _around(letters).horizontal +
                                                3),
                                        decoration: _place.decoration(letters),
                                        child: ListenableBuilder(
                                            listenable: _words,
                                            builder: (_, __) =>
                                                _field(letters))))))))),
            TagSuggestions(
                controller: _words,
                padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.x4, vertical: AppSpacing.x1)),
            SizedBox(
                height: 48,
                child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.x3),
                    children: [
                      if (_colors)
                        for (var i = 0; i < storyTextColors.length; i++)
                          Semantics(
                              button: true,
                              selected: i == _place.color,
                              child: GestureDetector(
                                  key: ValueKey('story-color-$i'),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => setState(() => _place.color = i),
                                  child: SizedBox(
                                      width: 48,
                                      child: Center(
                                          child: _dot(storyTextColors[i], 30,
                                              ring: i == _place.color)))))
                      else
                        for (var i = 0; i < storyFonts.length; i++)
                          _fontChip(i),
                    ])),
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
              _tool('fonts', tr('Фонт'), const Icon(Icons.text_fields_rounded),
                  () => _colors = false,
                  on: !_colors),
              _tool('colors', tr('Өнгө'),
                  _dot(storyTextColors[_place.color], 22), () => _colors = true,
                  on: _colors),
              _tool(
                  'side',
                  tr('Зэрэгцүүлэх'),
                  Icon(switch (_place.align) {
                    TextAlign.left => Icons.format_align_left_rounded,
                    TextAlign.right => Icons.format_align_right_rounded,
                    _ => Icons.format_align_center_rounded,
                  }),
                  () => _place.lines = (_place.lines + 1) % 3),
              _tool(
                  'ground',
                  tr('Дэвсгэр'),
                  const Icon(Icons.font_download_outlined),
                  () => _place.ground = !_place.ground,
                  on: _place.ground),
            ]),
            const SizedBox(height: AppSpacing.x1),
          ]),
        ),
      ),
    );
  }

  /// The ground, or as much room: a tap beside the letters is still theirs.
  EdgeInsets _around(double letters) => _place.ground
      ? StoryWordsPlace.groundPadding(letters)
      : const EdgeInsets.all(AppSpacing.x4);

  Widget _field(double letters) => TextField(
        controller: _words,
        autofocus: true,
        // Mongolian in Latin letters: "baina" became "Bain's".
        autocorrect: false,
        maxLines: null,
        keyboardAppearance: Brightness.dark,
        textAlign: _place.align,
        cursorColor: _place.style(letters).color,
        style: _place.style(letters),
        decoration: InputDecoration(
            isCollapsed: true,
            contentPadding: _around(letters),
            filled: false,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            // Gone once there are words: it would keep the ground as wide.
            hintText: _words.text.isEmpty ? tr('Текст бичих…') : null,
            hintStyle: _place.style(letters).copyWith(
                color: _place.style(letters).color?.withValues(alpha: .5))),
      );
}
