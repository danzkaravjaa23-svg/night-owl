import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'speed_pill.dart';
import 'authorized_media.dart';
import 'video_view_stub.dart'
    if (dart.library.io) 'video_view_io.dart'
    if (dart.library.html) 'video_view_web.dart';

/// URL видео мөн эсэхийг өргөтгөлөөр шалгах
bool isVideoUrl(String? url) {
  if (url == null) return false;
  final u = (Uri.tryParse(url)?.path ?? url).toLowerCase();
  // The last four from older phones, which the picker hands over too.
  return const [
    '.mp4', '.mov', '.webm', '.m4v', '.avi', '.mkv', //
    '.3gp', '.3gpp', '.3g2', '.qt'
  ].any(u.endsWith);
}

/// Сүлжээний видео.
/// posterOnly=true (grid): эхний кадр + play icon, tap эцэг рүү дамжина.
/// posterOnly=false (feed/detail): native контролтой, тоглуулна.
class NetworkVideo extends StatefulWidget {
  final String url;
  final bool posterOnly;
  final double? height;
  final bool autoplay;
  final bool showPosterIcon;

  /// Идэвхтэй (харагдаж буй) reel эсэх — зөвхөн идэвхтэй нь дуутай тоглоно.
  final bool active;

  /// Тоглуулах явц (0..1) — autoplay reel дээр доод progress bar-т хэрэглэнэ.
  final ValueNotifier<double>? progress;

  /// 4:5 feed хайрцгийг дүүргэж тайрна (хар зурвасгүй). Without it the whole
  /// video is shown, whatever its frame.
  final bool cover;

  /// Keep a keyboard-accessible play/pause control visible during playback.
  final bool showControls;

  /// Play without sound even while active (feed autoplay; tap unmutes).
  final bool muted;

  /// Draw the round play badge while paused. Off in the feed (Instagram).
  final bool showPlayBadge;

  /// Reports the picture's size once it is known (see [learnShape]).
  final ValueChanged<Size>? onSize;

  /// Drawn until the video itself can be.
  final Widget? placeholder;

  /// It fills the screen (phones): the seek line stands clear of Android's
  /// buttons, and a tap stops the video or goes on.
  final bool fullPage;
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
    this.onSize,
    this.placeholder,
    this.fullPage = false,
  });

  @override
  State<NetworkVideo> createState() => _NetworkVideoState();
}

class _NetworkVideoState extends State<NetworkVideo> {
  /// 2 while a press is held on the video (Instagram: hold to play fast).
  final _speed = ValueNotifier<double>(1);

  @override
  void dispose() {
    _speed.dispose();
    super.dispose();
  }

  void _hold(bool fast) {
    final speed = fast ? 2.0 : 1.0;
    if (_speed.value == speed) return;
    if (fast) HapticFeedback.selectionClick();
    setState(() => _speed.value = speed);
  }

  @override
  Widget build(BuildContext context) {
    final video = AuthorizedMedia(
        url: widget.url,
        builder: (source) => VideoView(
            url: source,
            posterOnly: widget.posterOnly,
            height: widget.height,
            autoplay: widget.autoplay,
            showPosterIcon: widget.showPosterIcon,
            active: widget.active,
            progress: widget.progress,
            cover: widget.cover,
            showControls: widget.showControls,
            muted: widget.muted,
            showPlayBadge: widget.showPlayBadge,
            onSize: widget.onSize,
            placeholder: widget.placeholder,
            speed: _speed,
            fullPage: widget.fullPage));
    if (widget.posterOnly) return video;
    // A tap still goes to the post (open, like); only a held press is ours.
    return GestureDetector(
      onLongPressStart: (_) => _hold(true),
      onLongPressEnd: (_) => _hold(false),
      onLongPressCancel: () => _hold(false),
      child: Stack(fit: StackFit.passthrough, children: [
        video,
        if (_speed.value > 1)
          const Positioned(
              top: 14, left: 0, right: 0, child: Center(child: SpeedPill())),
      ]),
    );
  }
}
