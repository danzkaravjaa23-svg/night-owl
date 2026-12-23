import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart' as cached;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/router/app_router.dart';
import '../../../core/services/media_access.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/utils/image_crop.dart';
import '../../../core/widgets/network_video.dart' show isVideoUrl;
import '../../../models/post.dart';
import '../../../core/l10n/tr.dart';

/// What the story composer opens with when a post is shared to a story.
class StoryShareDraft {
  final Uint8List image;
  final String postId;
  const StoryShareDraft({required this.image, required this.postId});
}

/// The story picture's size: the composer's own 9:16 frame.
const postStoryCardSize = Size(1080, 1920);

/// Draws a post as a story picture (Instagram "Add post to your story"): the
/// author on top, the post's picture, and the start of its caption, as one
/// card on a soft background. [media] null draws a plain card (a video
/// without a still, or a picture that could not be loaded).
Future<Uint8List> renderPostStoryCard(
    {required String username,
    ui.Image? media,
    ui.Image? avatar,
    bool video = false,
    String? caption}) async {
  final recorder = ui.PictureRecorder();
  paintPostStoryCard(Canvas(recorder), postStoryCardSize,
      username: username,
      media: media,
      avatar: avatar,
      video: video,
      caption: caption);
  final picture = recorder.endRecording();
  final image = await picture.toImage(
      postStoryCardSize.width.round(), postStoryCardSize.height.round());
  picture.dispose();
  try {
    return await cropPictureToJpeg(image,
        maxSide: postStoryCardSize.height.round(), quality: 90);
  } finally {
    image.dispose();
  }
}

@visibleForTesting
void paintPostStoryCard(Canvas canvas, Size size,
    {required String username,
    ui.Image? media,
    ui.Image? avatar,
    bool video = false,
    String? caption}) {
  final unit = size.width / postStoryCardSize.width;
  final full = Offset.zero & size;
  canvas.drawRect(
      full,
      Paint()
        ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF2C1758), Color(0xFF120F1F), Color(0xFF3A1240)],
            stops: [0, .55, 1]).createShader(full));
  canvas.drawCircle(Offset(size.width * .9, size.height * .12),
      size.width * .45, Paint()..color = const Color(0x267B5BFF));
  canvas.drawCircle(Offset(size.width * .05, size.height * .9), size.width * .5,
      Paint()..color = const Color(0x1FE94BD8));

  final cardWidth = 840 * unit;
  final left = (size.width - cardWidth) / 2;
  final header = 124 * unit;
  final radius = Radius.circular(40 * unit);

  // The picture keeps its shape between 4:5 and 1.91:1, like the feed.
  final aspect = media == null
      ? 1.0
      : (media.width / media.height).clamp(.8, 1.91).toDouble();
  final mediaHeight = cardWidth / aspect;

  final text = (caption ?? '').trim();
  TextPainter? captionPainter;
  if (text.isNotEmpty) {
    captionPainter = TextPainter(
        text: TextSpan(
            text: text.replaceAll(RegExp(r'\s+'), ' '),
            style: TextStyle(
                color: Colors.white.withValues(alpha: .82),
                fontSize: 32 * unit,
                height: 1.3)),
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '…')
      ..layout(maxWidth: cardWidth - 56 * unit);
  }
  final footer =
      captionPainter == null ? 0.0 : captionPainter.height + 52 * unit;
  final cardHeight = header + mediaHeight + footer;
  // A little above the middle leaves room for the story's own text below.
  final top = (size.height - cardHeight) / 2 * .85;
  final card = RRect.fromRectAndRadius(
      Rect.fromLTWH(left, top, cardWidth, cardHeight), radius);

  canvas.drawRRect(
      card.shift(Offset(0, 18 * unit)),
      Paint()
        ..color = Colors.black.withValues(alpha: .45)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 36 * unit));
  canvas.drawRRect(card, Paint()..color = const Color(0xFF1B1A26));

  // Author.
  final avatarSize = 76 * unit;
  final avatarRect = Rect.fromLTWH(left + 28 * unit,
      top + (header - avatarSize) / 2, avatarSize, avatarSize);
  canvas.save();
  canvas.clipPath(Path()..addOval(avatarRect));
  if (avatar != null) {
    _drawCover(canvas, avatar, avatarRect);
  } else {
    canvas.drawRect(
        avatarRect,
        Paint()
          ..shader = const LinearGradient(
                  colors: [Color(0xFF7B5BFF), Color(0xFFE94BD8)])
              .createShader(avatarRect));
    final initial = TextPainter(
        text: TextSpan(
            text: username.isEmpty ? '?' : username[0].toUpperCase(),
            style: TextStyle(
                color: Colors.white,
                fontSize: 36 * unit,
                fontWeight: FontWeight.w700)),
        textDirection: TextDirection.ltr)
      ..layout();
    initial.paint(canvas,
        avatarRect.center - Offset(initial.width / 2, initial.height / 2));
    initial.dispose();
  }
  canvas.restore();
  final name = TextPainter(
      text: TextSpan(
          text: username.isEmpty ? 'Night Owl' : username,
          style: TextStyle(
              color: Colors.white,
              fontSize: 38 * unit,
              fontWeight: FontWeight.w700)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…')
    ..layout(maxWidth: cardWidth - avatarSize - 84 * unit);
  name.paint(canvas,
      Offset(avatarRect.right + 22 * unit, top + (header - name.height) / 2));
  name.dispose();

  // Picture.
  final mediaRect = Rect.fromLTWH(left, top + header, cardWidth, mediaHeight);
  canvas.save();
  canvas.clipRRect(captionPainter == null
      ? RRect.fromRectAndCorners(mediaRect,
          bottomLeft: radius, bottomRight: radius)
      : RRect.fromRectAndRadius(mediaRect, Radius.zero));
  if (media != null) {
    _drawCover(canvas, media, mediaRect);
  } else {
    canvas.drawRect(mediaRect, Paint()..color = const Color(0xFF262436));
  }
  canvas.restore();
  if (video || media == null) {
    final center = mediaRect.center;
    canvas.drawCircle(center, 64 * unit,
        Paint()..color = Colors.black.withValues(alpha: .45));
    if (video) {
      final s = 26 * unit;
      canvas.drawPath(
          Path()
            ..moveTo(center.dx - s * .7, center.dy - s)
            ..lineTo(center.dx + s, center.dy)
            ..lineTo(center.dx - s * .7, center.dy + s)
            ..close(),
          Paint()..color = Colors.white);
    } else {
      canvas.drawCircle(center, 18 * unit, Paint()..color = Colors.white70);
    }
  }

  captionPainter?.paint(
      canvas, Offset(left + 28 * unit, mediaRect.bottom + 26 * unit));
  captionPainter?.dispose();
}

void _drawCover(Canvas canvas, ui.Image image, Rect dest) {
  final w = image.width.toDouble(), h = image.height.toDouble();
  final scale =
      (dest.width / w) > (dest.height / h) ? dest.width / w : dest.height / h;
  final srcW = dest.width / scale, srcH = dest.height / scale;
  final src = Rect.fromLTWH((w - srcW) / 2, (h - srcH) / 2, srcW, srcH);
  canvas.drawImageRect(
      image, src, dest, Paint()..filterQuality = FilterQuality.high);
}

/// Checks, draws and opens a post in the story composer.
class PostStoryShare {
  final Future<bool> Function(String postId) canShare;
  final Future<ui.Image?> Function(String url) loadImage;
  PostStoryShare(
      {Future<bool> Function(String postId)? canShare,
      Future<ui.Image?> Function(String url)? loadImage})
      : canShare = canShare ?? _canShare,
        loadImage = loadImage ?? _loadImage;

  static Future<bool> _canShare(String postId) async {
    final allowed = await SupabaseService.client.rpc('can_share_post_to_story',
        params: {'p_post': postId}).timeout(const Duration(seconds: 10));
    return allowed == true;
  }

  static Future<ui.Image?> _loadImage(String url) async {
    try {
      final object = protectedStorageObject(url);
      final source = object == null
          ? url
          : await authorizedMediaUrl(url).timeout(const Duration(seconds: 12));
      final provider = cached.CachedNetworkImageProvider(source,
          cacheKey: object == null ? null : '${object.bucket}/${object.path}');
      return await resolveImage(provider).timeout(const Duration(seconds: 15));
    } catch (_) {
      return null;
    }
  }

  /// The story picture for [post]; null when it may not be shared.
  Future<Uint8List?> prepare(Post post) async {
    if (!await canShare(post.id)) return null;
    final first =
        post.mediaUrls.isNotEmpty ? post.mediaUrls.first : post.mediaUrl;
    final video = isVideoUrl(first?.split('?').first);
    final still = video ? postThumbnailUrl(first) : first;
    final avatarUrl = post.author?.avatarUrl;
    final images = await Future.wait([
      still == null ? Future<ui.Image?>.value() : loadImage(still),
      avatarUrl == null || avatarUrl.isEmpty
          ? Future<ui.Image?>.value()
          : loadImage(avatarUrl),
    ]);
    try {
      return await renderPostStoryCard(
          username: post.author?.username ?? '',
          media: images[0],
          avatar: images[1],
          video: video,
          caption: post.caption);
    } finally {
      for (final image in images) {
        image?.dispose();
      }
    }
  }
}

final postStoryShareProvider =
    Provider<PostStoryShare>((_) => PostStoryShare());

/// Resolves [provider] to its first frame. The caller disposes the image.
Future<ui.Image> resolveImage(ImageProvider provider) {
  final done = Completer<ui.Image>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener((info, _) {
    if (done.isCompleted) {
      info.dispose();
    } else {
      done.complete(info.image);
    }
    stream.removeListener(listener);
  }, onError: (error, stack) {
    if (!done.isCompleted) done.completeError(error, stack);
    stream.removeListener(listener);
  });
  stream.addListener(listener);
  return done.future;
}

bool _sharing = false;

/// "Story-доо нэмэх": checks the post may be shared, draws it, and opens the
/// story composer with it. The composer publishes as usual. Completes when
/// the composer closes, so a caller can keep its video paused until then.
Future<void> sharePostToStory(
    BuildContext context, WidgetRef ref, Post post) async {
  if (_sharing) return;
  _sharing = true;
  final messenger = ScaffoldMessenger.of(context);
  final router = GoRouter.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(
      content: Text(tr('Story бэлдэж байна…')), duration: const Duration(seconds: 20)));
  Uint8List? image;
  try {
    image = await ref.read(postStoryShareProvider).prepare(post);
    messenger.hideCurrentSnackBar();
    if (image == null) {
      messenger.showSnackBar(SnackBar(
          content: Text(
              tr('Энэ нийтлэлийг story-д хуваалцах боломжгүй. Хаалттай бүртгэлийн нийтлэлийг хуваалцахгүй.'))));
      return;
    }
  } catch (_) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
        content: Text(tr('Story бэлдэж чадсангүй. Дахин оролдоно уу.'))));
    return;
  } finally {
    // Only the drawing is guarded: a composer that is left some other way
    // (not popped) must not block the next share.
    _sharing = false;
  }
  await router.push(AppRoutes.createStory,
      extra: StoryShareDraft(image: image, postId: post.id));
}
