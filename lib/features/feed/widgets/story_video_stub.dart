import 'dart:typed_data';
import 'package:flutter/material.dart';

/// Веб бус — blob URL үүсгэх боломжгүй.
String? createBlobUrl(Uint8List bytes, String mime) => null;

/// Веб бус — no-op.
void revokeBlobUrl(String url) {}

/// Веб бус — хугацаа хэмжих боломжгүй.
Future<double?> videoDurationOf(Uint8List bytes, String mime) async => null;
Future<double?> videoFileDuration(String path) async => null;

/// Веб бус платформын fallback (апп зөвхөн веб дээр ажилладаг).
class StoryVideoView extends StatelessWidget {
  final String url;
  final double? height;
  final bool loop;
  final bool active;
  final ValueNotifier<bool>? paused;
  final ValueNotifier<bool>? muted;
  final ValueNotifier<double>? progress;
  final ValueNotifier<double?>? seek;
  final ValueChanged<double>? onDuration;
  final VoidCallback? onEnded;
  final VoidCallback? onFailed;
  final VoidCallback? onRetry;

  /// Drawn while the video is loading, instead of black.
  final Widget? placeholder;

  /// Playback speed (1 = normal); a press held on a reel sets it to 2.
  final ValueNotifier<double>? speed;
  const StoryVideoView({
    super.key,
    required this.url,
    this.height,
    this.loop = false,
    this.active = true,
    this.paused,
    this.muted,
    this.progress,
    this.seek,
    this.onDuration,
    this.onEnded,
    this.onFailed,
    this.onRetry,
    this.placeholder,
    this.speed,
  });

  @override
  Widget build(BuildContext context) => Container(
        height: height,
        color: Colors.black,
        alignment: Alignment.center,
        child: const Icon(Icons.play_circle_fill_rounded,
            color: Colors.white54, size: 40),
      );
}
