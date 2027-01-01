import 'package:flutter/material.dart';

import '../constants/photo_filters.dart';
import '../theme/app_colors.dart';
import '../theme/app_radii.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';
import '../l10n/tr.dart';

/// [child] with the colours of photo filter [index]; 0 changes nothing.
class FilteredColours extends StatelessWidget {
  final int index;
  final Widget child;
  const FilteredColours({super.key, required this.index, required this.child});

  @override
  Widget build(BuildContext context) {
    final matrix = kPhotoFilters[index].matrix;
    // Always the same widgets, so choosing a filter never restarts a video.
    return ColorFiltered(
        colorFilter: matrix == null
            ? const ColorFilter.mode(Colors.transparent, BlendMode.dst)
            : ColorFilter.matrix(matrix),
        child: child);
  }
}

/// The photo filters to choose from for a video. Every choice shows the same
/// evening sky through its filter, and the video itself changes at once.
class VideoFilterStrip extends StatelessWidget {
  final int selected;
  final ValueChanged<int>? onSelected;

  /// White names, for a strip that lies on the video.
  final bool onDark;
  const VideoFilterStrip(
      {super.key,
      required this.selected,
      this.onSelected,
      this.onDark = false});

  static const _sky = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        Color(0xFF3B4FA0),
        Color(0xFFB55A8E),
        Color(0xFFF2A65A),
        Color(0xFF2F5D50),
      ],
      stops: [
        0,
        .45,
        .7,
        1
      ]);

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 92,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: kPhotoFilters.length,
          separatorBuilder: (_, __) => const SizedBox(width: AppSpacing.x2),
          itemBuilder: (_, i) {
            final chosen = i == selected;
            final ink = onDark ? Colors.white : AppColors.textPrimary;
            return Semantics(
              button: true,
              selected: chosen,
              label: 'Filter ${kPhotoFilters[i].name}',
              excludeSemantics: true,
              onTap: onSelected == null ? null : () => onSelected!(i),
              child: GestureDetector(
                key: ValueKey('video-filter-$i'),
                behavior: HitTestBehavior.opaque,
                onTap: onSelected == null ? null : () => onSelected!(i),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    width: 56,
                    height: 64,
                    padding: EdgeInsets.all(chosen ? 3 : 0),
                    decoration: BoxDecoration(
                        color: chosen ? AppColors.accentStart : null,
                        borderRadius: AppRadii.smR),
                    child: ClipRRect(
                      borderRadius: AppRadii.smR,
                      child: FilteredColours(
                          index: i,
                          child: const DecoratedBox(
                              decoration: BoxDecoration(gradient: _sky),
                              child: SizedBox.expand())),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.x1),
                  Text(i == 0 ? tr('Эх') : kPhotoFilters[i].name,
                      textScaler: MediaQuery.textScalerOf(context)
                          .clamp(maxScaleFactor: 1.3),
                      style: AppTextStyles.labelSm.copyWith(
                          color: chosen ? ink : ink.withValues(alpha: .7))),
                ]),
              ),
            );
          },
        ),
      );
}
