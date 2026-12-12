import 'package:flutter/material.dart';

import '../constants/stickers.dart';
import '../theme/app_colors.dart';

/// One Night Owl sticker, drawn from its artwork. [text] is the sticker's
/// message text (one of [kOwlStickers]) and is what a screen reader says.
/// Without [size] the picture fills the space it is given.
class OwlSticker extends StatelessWidget {
  final String text;
  final double? size;
  const OwlSticker(this.text, {super.key, this.size});

  @override
  Widget build(BuildContext context) {
    final asset = owlStickerAsset(text);
    if (asset == null) return _pill();
    final pixels =
        ((size ?? 128) * MediaQuery.devicePixelRatioOf(context)).ceil();
    return Image.asset(
      asset,
      width: size,
      height: size,
      fit: BoxFit.contain,
      // The artwork is 512 px: never decode it larger than it is shown.
      cacheWidth: pixels.clamp(96, 512),
      filterQuality: FilterQuality.medium,
      semanticLabel: text,
      errorBuilder: (_, __, ___) => _pill(),
    );
  }

  // What the sticker looked like before it had artwork; also the fallback.
  Widget _pill() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
            gradient: AppColors.accentGradient,
            borderRadius: BorderRadius.circular(20)),
        child: Text(text,
            style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w800)),
      );
}
