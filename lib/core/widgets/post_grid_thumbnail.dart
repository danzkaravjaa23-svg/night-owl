import 'package:flutter/material.dart';

import '../l10n/tr.dart';
import '../services/media_access.dart';
import '../theme/app_colors.dart';
import 'authorized_media.dart';
import 'skeleton.dart';

/// Three across and edge to edge: every grid of posts.
SliverGridDelegate postGrid({double shape = 3 / 4}) =>
    SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 1.5,
        mainAxisSpacing: 1.5,
        childAspectRatio: shape);

/// The tiles of such a grid while its posts come.
class PostGridSkeleton extends StatelessWidget {
  final double shape;
  const PostGridSkeleton({super.key, this.shape = 3 / 4});

  @override
  Widget build(BuildContext context) => Semantics(
      label: tr('Постуудыг ачаалж байна'),
      liveRegion: true,
      child: SkeletonPulse(
          child: GridView.builder(
              shrinkWrap: true,
              primary: false,
              padding: EdgeInsets.zero,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: postGrid(shape: shape),
              itemCount: 9,
              itemBuilder: (_, __) =>
                  ColoredBox(color: AppColors.bgSurface))));
}

/// Shows a post's small grid picture (`<media>.thumb.jpg`, about 480px)
/// instead of the full photo or video. Posts made before thumbnails existed,
/// or whose thumbnail could not be made, show [fallback] instead.
class PostGridThumbnail extends StatefulWidget {
  final String? url;
  final Widget fallback;

  /// Draws a small play mark, for grids that do not add their own badge.
  final bool playIcon;
  const PostGridThumbnail(
      {super.key,
      required this.url,
      required this.fallback,
      this.playIcon = false});

  /// Thumbnails that failed in this session; their tiles use the fallback.
  @visibleForTesting
  static final missing = <String>{};

  @override
  State<PostGridThumbnail> createState() => _PostGridThumbnailState();
}

class _PostGridThumbnailState extends State<PostGridThumbnail> {
  void _markMissing(String thumb) {
    if (!PostGridThumbnail.missing.add(thumb)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final thumb = postThumbnailUrl(widget.url);
    if (thumb == null || PostGridThumbnail.missing.contains(thumb)) {
      return widget.fallback;
    }
    final image = AuthorizedImage(
        imageUrl: thumb,
        fit: BoxFit.cover,
        memCacheWidth: 400,
        placeholder: (_, __) => Container(color: AppColors.bgSurface),
        errorWidget: (_, __, ___) {
          _markMissing(thumb);
          return Container(color: AppColors.bgSurface);
        });
    if (!widget.playIcon) return image;
    return Stack(fit: StackFit.expand, children: [
      image,
      const Center(
          child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 34)),
    ]);
  }
}
