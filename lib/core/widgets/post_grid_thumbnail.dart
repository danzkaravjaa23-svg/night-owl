import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart'
    show HttpExceptionWithStatus;
import 'package:supabase_flutter/supabase_flutter.dart' show StorageException;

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

  /// [BoxFit.contain] where it stands in for a video that is shown whole.
  final BoxFit fit;

  /// Reports its size once it is known: the shape of the photo or video.
  final ValueChanged<Size>? onSize;
  const PostGridThumbnail(
      {super.key,
      required this.url,
      required this.fallback,
      this.playIcon = false,
      this.fit = BoxFit.cover,
      this.onSize});

  /// Thumbnails that do not exist; their tiles use the fallback.
  @visibleForTesting
  static final missing = <String>{};

  @override
  State<PostGridThumbnail> createState() => _PostGridThumbnailState();
}

/// Whether the server said that there is no such picture. One that failed with
/// the connection is asked for again the next time; a browser does not say why
/// a picture failed.
bool _saysMissing(Object error) =>
    kIsWeb ||
    error is StateError || // the signer: gone, or not mine to see
    error is StorageException && error.statusCode == '404' ||
    error is HttpExceptionWithStatus &&
        const {400, 404}.contains(error.statusCode);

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
    Widget ground() => widget.fit == BoxFit.cover
        ? Container(color: AppColors.bgSurface)
        : const SizedBox.shrink();
    final image = AuthorizedImage(
        imageUrl: thumb,
        fit: widget.fit,
        memCacheWidth: 400,
        onSize: widget.onSize,
        placeholder: (_, __) => ground(),
        errorWidget: (_, __, error) {
          if (_saysMissing(error)) _markMissing(thumb);
          return ground();
        });
    if (!widget.playIcon) return image;
    return Stack(fit: StackFit.expand, children: [
      image,
      const Center(
          child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 34)),
    ]);
  }
}
