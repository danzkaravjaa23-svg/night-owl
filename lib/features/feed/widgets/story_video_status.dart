import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/l10n/tr.dart';

/// Shared native/web loading and recovery surface. Never exposes backend URLs.
class StoryVideoStatus extends StatelessWidget {
  final bool failed;
  final VoidCallback? onRetry;

  /// Shown behind the spinner while the video loads (a reel's still
  /// picture), in place of a black screen. Never behind the failure notice.
  final Widget? background;
  const StoryVideoStatus(
      {super.key, this.failed = false, this.onRetry, this.background});

  @override
  Widget build(BuildContext context) {
    final status = _status();
    final behind = background;
    if (failed || behind == null) return status;
    return Stack(fit: StackFit.expand, children: [
      const ColoredBox(color: Colors.black),
      behind,
      Center(
          child: SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  semanticsLabel: tr('Видео ачаалж байна'),
                  color: Colors.white70))),
    ]);
  }

  Widget _status() => ColoredBox(
        color: Colors.black,
        child: Center(
            child: failed
                ? Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.videocam_off_outlined,
                        color: Colors.white70, size: 36),
                    const SizedBox(height: 12),
                    Text(tr('Видео ачаалж чадсангүй'),
                        style: const TextStyle(color: Colors.white)),
                    const SizedBox(height: 8),
                    // Үргэлж хар гадаргуу (reels, story) — theme-ийн
                    // accentText нь Day горимд хар дээр бүдэг тул Night-ийнх.
                    TextButton.icon(
                        onPressed: onRetry,
                        style: TextButton.styleFrom(
                            foregroundColor: AppColors.accentTextDark),
                        icon: const Icon(Icons.refresh),
                        label: Text(tr('Дахин оролдох'))),
                  ])
                : CircularProgressIndicator(
                    semanticsLabel: tr('Видео ачаалж байна'),
                    color: Colors.white70)),
      );
}
