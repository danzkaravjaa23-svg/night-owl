import 'package:flutter/material.dart';
import 'authorized_media.dart';
import 'video_view_stub.dart'
    if (dart.library.io) 'video_view_io.dart'
    if (dart.library.html) 'video_view_web.dart';

/// URL видео мөн эсэхийг өргөтгөлөөр шалгах
bool isVideoUrl(String? url) {
  if (url == null) return false;
  final u = (Uri.tryParse(url)?.path ?? url).toLowerCase();
  return u.endsWith('.mp4') ||
      u.endsWith('.mov') ||
      u.endsWith('.webm') ||
      u.endsWith('.m4v') ||
      u.endsWith('.avi') ||
      u.endsWith('.mkv');
}

/// Сүлжээний видео.
/// posterOnly=true (grid): эхний кадр + play icon, tap эцэг рүү дамжина.
/// posterOnly=false (feed/detail): native контролтой, тоглуулна.
class NetworkVideo extends StatelessWidget {
  final String url;
  final bool posterOnly;
  final double? height;
  final bool autoplay;
  final bool showPosterIcon;

  /// Идэвхтэй (харагдаж буй) reel эсэх — зөвхөн идэвхтэй нь дуутай тоглоно.
  final bool active;

  /// Тоглуулах явц (0..1) — autoplay reel дээр доод progress bar-т хэрэглэнэ.
  final ValueNotifier<double>? progress;

  /// 4:5 feed хайрцгийг дүүргэж тайрна (хар зурвасгүй).
  final bool cover;

  /// Keep a keyboard-accessible play/pause control visible during playback.
  final bool showControls;

  /// Play without sound even while active (feed autoplay; tap unmutes).
  final bool muted;

  /// Draw the round play badge while paused. Off in the feed (Instagram).
  final bool showPlayBadge;

  /// Autoplay without cropping (see [VideoView.contain]).
  final bool contain;
  const NetworkVideo({
    super.key,
    required this.url,
    this.posterOnly = false,
    this.height,
    this.autoplay = false,
    this.showPosterIcon = true,
    this.active = true,
    this.progress,
    this.cover = false,
    this.showControls = true,
    this.muted = false,
    this.showPlayBadge = true,
    this.contain = false,
  });

  @override
  Widget build(BuildContext context) => AuthorizedMedia(
      url: url,
      builder: (source) => VideoView(
          url: source,
          posterOnly: posterOnly,
          height: height,
          autoplay: autoplay,
          showPosterIcon: showPosterIcon,
          active: active,
          progress: progress,
          cover: cover,
          showControls: showControls,
          muted: muted,
          showPlayBadge: showPlayBadge,
          contain: contain));
}
