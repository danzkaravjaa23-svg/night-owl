import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import 'tagged_text.dart';
import '../../../core/l10n/tr.dart';

// Shown over a story, not drawn into its picture. The viewer and the editor
// both use these, so the author sees what others will.

const storyTextColors = [
  Colors.white,
  Colors.black,
  Color(0xFFFF3B7B),
  Color(0xFFFFD60A),
  Color(0xFF32D6FF),
  Color(0xFF7CFF6B),
];

/// The fonts for the words of a story. A story keeps the number: add at the
/// end only, and only a font that has Ө and Ү.
final storyFonts = <({String name, TextStyle Function(double size) style})>[
  (
    name: 'Энгийн',
    style: (size) =>
        GoogleFonts.manrope(fontSize: size, fontWeight: FontWeight.w800)
  ),
  (
    name: 'Сонгодог',
    style: (size) =>
        GoogleFonts.playfairDisplay(fontSize: size, fontWeight: FontWeight.w700)
  ),
  (name: 'Бийр', style: (size) => GoogleFonts.pacifico(fontSize: size * 0.92)),
  (
    name: 'Бичгийн машин',
    style: (size) => GoogleFonts.jetBrainsMono(fontSize: size * 0.92)
  ),
  (
    name: 'Зурагт хуудас',
    style: (size) => TextStyle(fontFamily: 'Lobster', fontSize: size * 1.05)
  ),
  // One file has every weight: a fontWeight would only smear it bolder.
  (
    name: 'Гар бичмэл',
    style: (size) => TextStyle(
        fontFamily: 'Caveat',
        fontSize: size * 1.2,
        fontVariations: const [FontVariation.weight(700)])
  ),
  (
    name: 'Дугуй',
    style: (size) => TextStyle(
        fontFamily: 'Comfortaa',
        fontSize: size * 0.95,
        fontVariations: const [FontVariation.weight(700)])
  ),
  (
    name: 'Өндөр',
    style: (size) => TextStyle(
        fontFamily: 'Oswald',
        fontSize: size * 1.05,
        fontVariations: const [FontVariation.weight(600)])
  ),
];

/// The words on a story in one of the [storyFonts] and six colours. On a
/// [ground] of that colour they are black or white, whichever is read.
TextStyle storyTextStyle(int font, int color, double size,
    {bool ground = false}) {
  final chosen = storyTextColors[color];
  return storyFonts[font].style(size).copyWith(
      color: !ground
          ? chosen
          : chosen.computeLuminance() > .4
              ? Colors.black
              : Colors.white,
      shadows: ground
          ? null
          : const [Shadow(blurRadius: 12, color: Colors.black54)]);
}

/// Done once the fonts asked for with [storyTextStyle] have come: words are
/// measured, and drawn into a photo, only then as they will look.
Future<void> storyFontsReady() => GoogleFonts.pendingFonts();

/// The words of a video story: where the author put them ([style]), or small
/// above the bar at the bottom, as builds before 34 published them.
class StoryWords extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final TextAlign align;
  final void Function(String location)? onOpen;
  const StoryWords(this.text,
      {super.key, this.onOpen, this.style, this.align = TextAlign.center});

  @override
  Widget build(BuildContext context) => TaggedText(text,
      textAlign: align,
      tagColor: style?.color ?? Colors.white,
      onOpen: onOpen,
      style: style ??
          const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.w500,
              height: 1.4,
              shadows: [Shadow(blurRadius: 8, color: Colors.black54)]));
}

/// The track of a photo story, under the author at the top left. A child of
/// the [Stack] that covers the whole screen.
class StoryMusicLabel extends StatelessWidget {
  final String? title, artist;
  final VoidCallback? onTap;
  const StoryMusicLabel(
      {super.key, required this.title, required this.artist, this.onTap});

  @override
  Widget build(BuildContext context) => Positioned(
        // Under the name and the time: 35 high, and higher in larger text.
        top: MediaQuery.of(context).padding.top +
            31 +
            MediaQuery.textScalerOf(context).scale(10) * 3.5,
        left: 12,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(5, 5, 14, 5),
            decoration: BoxDecoration(
                color: AppColors.bgElevatedDark.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(AppRadii.pill),
                boxShadow: AppColors.shadowCard),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              // Градиент нот диск — аудио мөрийн дохио
              Container(
                  width: 22,
                  height: 22,
                  decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: AppColors.accentGradient),
                  alignment: Alignment.center,
                  child: const Icon(Icons.music_note_rounded,
                      color: Colors.white, size: 13)),
              const SizedBox(width: 7),
              ConstrainedBox(
                  constraints: BoxConstraints(
                      maxWidth: MediaQuery.of(context).size.width * 0.6),
                  child: Text(
                      [if (title != null) tr(title!), if (artist != null) artist!]
                          .where((e) => e.isNotEmpty)
                          .join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600))),
            ]),
          ),
        ),
      );
}
