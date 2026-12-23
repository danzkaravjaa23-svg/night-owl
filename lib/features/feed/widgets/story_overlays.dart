import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import 'tagged_text.dart';
import '../../../core/l10n/tr.dart';

// Shown over a story, not drawn into its picture. The viewer and the editor
// both use these, so the author sees what others will.

/// The words of a video story, small above the bar at the bottom.
class StoryWords extends StatelessWidget {
  final String text;
  final void Function(String location)? onOpen;
  const StoryWords(this.text, {super.key, this.onOpen});

  @override
  Widget build(BuildContext context) => TaggedText(text,
      textAlign: TextAlign.center,
      tagColor: Colors.white,
      onOpen: onOpen,
      style: const TextStyle(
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
