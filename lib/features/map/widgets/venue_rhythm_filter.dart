import 'package:flutter/material.dart';

import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../models/venue.dart';
import '../../../models/venue_story_activity.dart';
import 'venue_story_badge.dart';
import '../../../core/l10n/tr.dart';

/// How many of [venues] are at each level of the rhythm right now.
Map<VenueStoryLevel, int> countVenueRhythm(
    Iterable<Venue> venues, Map<String, VenueStoryActivity> activities) {
  final counts = {for (final level in VenueStoryLevel.values) level: 0};
  for (final venue in venues) {
    final activity = activities[venue.id];
    if (activity != null) counts[activity.level] = counts[activity.level]! + 1;
  }
  return counts;
}

/// The four levels of a place's rhythm as a row of chips, the liveliest
/// first. Each says how many places are at that level now; a tap keeps only
/// those places, and a tap on the chosen one shows every place again.
class VenueRhythmFilter extends StatelessWidget {
  final Map<VenueStoryLevel, int> counts;
  final VenueStoryLevel? selected;
  final ValueChanged<VenueStoryLevel?> onChanged;

  /// A level that no place has right now was tapped.
  final ValueChanged<VenueStoryLevel> onNone;

  /// Opens the explanation of the four levels.
  final VoidCallback onInfo;

  /// Over the map the chips float on a shadow; in the list they lie flat.
  final bool floating;

  /// Only the chosen level is shown: while a place's card is open over the
  /// map, the whole row would lie on the pin of that place.
  final bool onlyChosen;

  /// Room inside the scrolling row, so a chip's shadow is not cut off.
  final EdgeInsets padding;
  final Color fill, foreground, muted, accent, chosenFill, onChosen;

  const VenueRhythmFilter({
    super.key,
    required this.counts,
    required this.selected,
    required this.onChanged,
    required this.onNone,
    required this.onInfo,
    required this.fill,
    required this.foreground,
    required this.muted,
    required this.accent,
    required this.chosenFill,
    required this.onChosen,
    this.floating = true,
    this.onlyChosen = false,
    this.padding = EdgeInsets.zero,
  });

  static const _height = 44.0;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: padding,
        child: Row(children: [
          if (onlyChosen && selected != null) _chip(selected!),
          if (!onlyChosen) ...[
            for (final level in VenueStoryLevel.values.reversed) ...[
              _chip(level),
              const SizedBox(width: AppSpacing.x2),
            ],
            // Last, so that on a phone the third level shows at the edge and
            // the row is seen to go on.
            _info(),
          ],
        ]),
      );

  Widget _info() => Material(
      color: fill,
      elevation: floating ? 2 : 0,
      borderRadius: AppRadii.pillR,
      child: Tooltip(
          message: tr('Газрын хэмнэлийн 4 түвшин'),
          child: InkWell(
              onTap: onInfo,
              borderRadius: AppRadii.pillR,
              child: SizedBox.square(
                  dimension: _height,
                  child: Icon(Icons.auto_awesome_rounded,
                      size: 18, color: accent)))));

  Widget _chip(VenueStoryLevel level) {
    final count = counts[level] ?? 0;
    final chosen = selected == level;
    final text = chosen ? onChosen : foreground;
    // A screen reader hears which level is on, not only its name.
    return Semantics(
        button: true,
        selected: chosen,
        child: Material(
            key: ValueKey('rhythm-${level.name}'),
            color: chosen ? chosenFill : fill,
            elevation: floating ? 2 : 0,
            borderRadius: AppRadii.pillR,
            child: InkWell(
                borderRadius: AppRadii.pillR,
                onTap: () => chosen
                    ? onChanged(null)
                    : count == 0
                        ? onNone(level)
                        : onChanged(level),
                child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: _height),
                    child: Padding(
                        padding: const EdgeInsets.only(
                            left: AppSpacing.x2, right: AppSpacing.x3),
                        // A level no place has now is quieter, but the chip
                        // itself stays solid: the map must not show through.
                        child: Opacity(
                            opacity: count == 0 && !chosen ? .55 : 1,
                            child:
                                Row(mainAxisSize: MainAxisSize.min, children: [
                              VenueStoryBadge(level: level, size: 26),
                              const SizedBox(width: AppSpacing.x2),
                              Text(level.label,
                                  style: AppTextStyles.labelMd.copyWith(
                                      color: text,
                                      fontWeight: FontWeight.w700)),
                              const SizedBox(width: AppSpacing.x1),
                              Text('$count',
                                  style: AppTextStyles.labelMd.copyWith(
                                      color: chosen
                                          ? text.withValues(alpha: .82)
                                          : muted,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures()
                                      ])),
                              if (chosen) ...[
                                const SizedBox(width: AppSpacing.x1),
                                Icon(AppIcons.close, size: 16, color: text),
                              ],
                            ])))))));
  }
}
