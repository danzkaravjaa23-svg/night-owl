import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/network_video.dart';

/// A video message in the thread: its small poster with a play mark. The
/// video itself is fetched only when the person opens it.
class ChatVideoTile extends StatelessWidget {
  final String posterUrl;
  final double maxWidth;
  final VoidCallback? onTap;
  const ChatVideoTile(
      {super.key, required this.posterUrl, required this.maxWidth, this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: 'Бичлэг тоглуулах',
        child: GestureDetector(
          onTap: onTap,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.md),
            child: Stack(alignment: Alignment.center, children: [
              ConstrainedBox(
                constraints: BoxConstraints(
                    minWidth: 120,
                    minHeight: 120,
                    maxWidth: maxWidth,
                    maxHeight: 320),
                child: AuthorizedImage(
                    imageUrl: posterUrl,
                    fit: BoxFit.cover,
                    memCacheWidth: 720,
                    placeholder: (_, __) => _blank(),
                    errorWidget: (_, __, ___) => _blank()),
              ),
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.black.withValues(alpha: 0.5)),
                child: const Icon(Icons.play_arrow_rounded,
                    color: Colors.white, size: 32),
              ),
            ]),
          ),
        ),
      );

  Widget _blank() =>
      Container(width: 190, height: 250, color: AppColors.bgSurfaceDark);
}

/// Plays a chat video full screen (whole frame, with sound); tap the cross
/// or swipe down to close.
Future<void> showChatVideo(BuildContext context, String url) =>
    Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.black,
      pageBuilder: (_, __, ___) => _ChatVideoViewer(url: url),
      transitionsBuilder: (_, a, __, child) =>
          FadeTransition(opacity: a, child: child),
    ));

class _ChatVideoViewer extends StatelessWidget {
  final String url;
  const _ChatVideoViewer({required this.url});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        body: Stack(children: [
          Positioned.fill(
            child: GestureDetector(
              onVerticalDragEnd: (d) {
                if ((d.primaryVelocity ?? 0) > 300) Navigator.of(context).pop();
              },
              child: SafeArea(
                child: NetworkVideo(
                    key: const ValueKey('chat-video-player'),
                    url: url,
                    autoplay: true,
                    contain: true,
                    showControls: true),
              ),
            ),
          ),
          Positioned(
            top: MediaQuery.paddingOf(context).top + 8,
            left: 8,
            child: IconButton(
                tooltip: 'Хаах',
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded,
                    color: Colors.white, size: 28)),
          ),
        ]),
      );
}
