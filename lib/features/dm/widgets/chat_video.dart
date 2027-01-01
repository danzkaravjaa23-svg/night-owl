import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../../../core/services/media_access.dart';
import '../../../core/services/video_compress.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/photo_viewer.dart';
import '../services/chat_media.dart' show chatPosterSuffix;
import '../../../core/l10n/tr.dart';

/// Where the pictures below are kept on the phone. Tests give none.
BaseCacheManager? Function() chatFrameStore = DefaultCacheManager.new;

/// An early frame of a chat video that came without a poster: Android builds
/// before 23 sent none. Only the part of the video that holds the frame is
/// fetched, once.
class ChatVideoFrame extends StatelessWidget {
  final String videoUrl;
  final Widget blank;
  const ChatVideoFrame(
      {super.key, required this.videoUrl, required this.blank});

  static final _frames = <String, Future<Uint8List?>>{};

  static Future<Uint8List?> _load(String url, String source) {
    final key = 'chat-frame/${protectedStorageObject(url)?.path ?? url}';
    return _frames[key] ??= () async {
      final store = chatFrameStore();
      try {
        final kept = await store?.getFileFromCache(key);
        if (kept != null) return await kept.file.readAsBytes();
      } catch (_) {} // Not kept: it is made again.
      final frame = await videoPosterJpeg(source);
      if (frame == null) {
        _frames.remove(key); // Offline, perhaps: the next look tries again.
        return null;
      }
      try {
        await store?.putFile(source, frame,
            key: key, maxAge: const Duration(days: 30), fileExtension: 'jpg');
      } catch (_) {}
      return frame;
    }();
  }

  @override
  Widget build(BuildContext context) => AuthorizedMedia(
      url: videoUrl,
      placeholder: () => blank,
      error: () => blank,
      builder: (source) => FutureBuilder(
          future: _load(videoUrl, source),
          builder: (_, frame) => frame.data == null
              ? blank
              : Image.memory(frame.data!,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  errorBuilder: (_, __, ___) => blank)));
}

/// A video message in the thread: its small poster with a play mark. The
/// video itself is fetched only when the person opens it.
class ChatVideoTile extends StatelessWidget {
  final String videoUrl;
  final double maxWidth;
  final VoidCallback? onTap;
  const ChatVideoTile(
      {super.key, required this.videoUrl, required this.maxWidth, this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: tr('Бичлэг тоглуулах'),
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
                    imageUrl: '$videoUrl$chatPosterSuffix',
                    fit: BoxFit.cover,
                    memCacheWidth: 720,
                    placeholder: (_, __) => _blank(),
                    errorWidget: (_, __, ___) =>
                        ChatVideoFrame(videoUrl: videoUrl, blank: _blank())),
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
Future<void> showChatVideo(BuildContext context, String url,
        {VoidCallback? onSave}) =>
    Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.black,
      pageBuilder: (_, __, ___) =>
          DarkSystemUi(child: _ChatVideoViewer(url: url, onSave: onSave)),
      transitionsBuilder: (_, a, __, child) =>
          FadeTransition(opacity: a, child: child),
    ));

class _ChatVideoViewer extends StatelessWidget {
  final String url;
  final VoidCallback? onSave;
  const _ChatVideoViewer({required this.url, this.onSave});

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        resizeToAvoidBottomInset: false,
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
                    showControls: true),
              ),
            ),
          ),
          Positioned(
            top: MediaQuery.paddingOf(context).top + 8,
            left: 8,
            child: IconButton(
                tooltip: tr('Хаах'),
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded,
                    color: Colors.white, size: 28)),
          ),
          if (onSave != null) ViewerSaveButton(onSave: onSave!),
        ]),
      );
}
