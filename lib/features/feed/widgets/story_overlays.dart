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

/// The words on a story in one of the four fonts and six colours.
TextStyle storyTextStyle(int font, int color, double size) {
  final c = storyTextColors[color];
  return switch (font) {
    1 => GoogleFonts.playfairDisplay(
        fontSize: size, color: c, fontWeight: FontWeight.w700),
    2 => GoogleFonts.pacifico(fontSize: size * 0.92, color: c),
    3 => GoogleFonts.jetBrainsMono(fontSize: size * 0.92, color: c),
    _ => GoogleFonts.manrope(
        fontSize: size, color: c, fontWeight: FontWeight.w800),
  }
      .copyWith(shadows: const [Shadow(blurRadius: 12, color: Colors.black54)]);
}

/// Done once the fonts asked for with [storyTextStyle] have come: words are
/// measured, and drawn into a photo, only then as they will look.
Future<void> storyFontsReady() => GoogleFonts.pendingFonts();

/// The words of a video story: where the author put them ([style]), or small
/// above the bar at the bottom, as builds before 34 published them.
class StoryWords extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final void Function(String location)? onOpen;
  const StoryWords(this.text, {super.key, this.onOpen, this.style});

  @override
  Widget build(BuildContext context) => TaggedText(text,
      textAlign: TextAlign.center,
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
        top: MediaQuery.of(context).padding.top + 66,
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
