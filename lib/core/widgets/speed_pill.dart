import 'package:flutter/material.dart';
import '../theme/app_radii.dart';
import '../l10n/tr.dart';

/// "2x ⏩" shown at the top of a video while a held press plays it fast
/// (Instagram Reels). Always dark: it sits on the video itself.
class SpeedPill extends StatelessWidget {
  final double speed;
  const SpeedPill({super.key, this.speed = 2});

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: Semantics(
          liveRegion: true,
          label: tr('{0} хурдтай тоглуулж байна', [_label(speed)]),
          excludeSemantics: true,
          child: Container(
            key: const ValueKey('video-speed-pill'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(AppRadii.lg)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(_label(speed),
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w700)),
              const SizedBox(width: 4),
              const Icon(Icons.fast_forward_rounded,
                  color: Colors.white, size: 16),
            ]),
          ),
        ),
      );

  static String _label(double speed) =>
      speed == speed.roundToDouble() ? '${speed.round()}x' : '${speed}x';
}
