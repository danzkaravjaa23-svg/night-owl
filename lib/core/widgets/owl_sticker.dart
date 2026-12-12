import 'package:flutter/material.dart';

import '../constants/stickers.dart';
import '../theme/app_colors.dart';
import '../theme/app_radii.dart';
import 'app_motion.dart';

/// One Night Owl sticker, drawn from its artwork. [text] is the sticker's
/// message text (one of [kOwlStickers]) and is what a screen reader says.
/// Without [size] the picture fills the space it is given.
///
/// With [animated] the sticker moves (in a chat, in a story being watched).
/// It stays still where many are shown at once, where it becomes part of a
/// photo, and for people who asked their phone for less motion.
class OwlSticker extends StatelessWidget {
  final String text;
  final double? size;
  final bool animated;
  const OwlSticker(this.text, {super.key, this.size, this.animated = false});

  @override
  Widget build(BuildContext context) {
    final asset = owlStickerAsset(text);
    if (asset == null) return _pill();
    final pixels =
        ((size ?? 128) * MediaQuery.devicePixelRatioOf(context)).ceil();
    Widget picture(String path, {required int most, Widget? until}) =>
        Image.asset(
          path,
          width: size,
          height: size,
          fit: BoxFit.contain,
          // Never decode the artwork larger than it is shown.
          cacheWidth: pixels.clamp(96, most),
          filterQuality: FilterQuality.medium,
          semanticLabel: text,
          gaplessPlayback: true,
          // The still picture holds the place until the first frame is in.
          frameBuilder: until == null
              ? null
              : (_, child, frame, __) => frame == null ? until : child,
          errorBuilder: (_, __, ___) => until ?? _pill(),
        );
    final still = picture(asset, most: 512);
    final moving = animated && !AppMotion.reduced(context)
        ? owlStickerAnimation(text)
        : null;
    return moving == null ? still : picture(moving, most: 384, until: still);
  }

  // What the sticker looked like before it had artwork; also the fallback.
  Widget _pill() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
            gradient: AppColors.accentGradient,
            borderRadius: BorderRadius.circular(AppRadii.lg)),
        child: Text(text,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w800)),
      );
}
