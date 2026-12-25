import 'package:flutter/material.dart';
import 'authorized_media.dart';
import '../constants/avatar_presets.dart';
import '../theme/app_colors.dart';

/// Uploaded photos and built-in owl portraits share one renderer everywhere.
class AppAvatar extends StatelessWidget {
  final String? imageUrl;
  // Retained for existing call sites; photo-less users now receive an owl.
  final String? initial;
  final double size;
  final bool showRing; // gradient ring
  final bool showOnlineDot;

  /// Үргэлж харанхуй гадаргуу (story, reels, live) дээр — гэрэл горимд ч
  /// цагирагны завсар болон хүрээ харанхуй палитраар зурагдана.
  final bool onDark;

  const AppAvatar({
    super.key,
    this.imageUrl,
    this.initial,
    this.size = 40,
    this.showRing = false,
    this.showOnlineDot = false,
    this.onDark = false,
  });

  @override
  Widget build(BuildContext context) {
    // Ring горимд: 2px sweep ring + 1.5px суурь өнгийн завсар (люкс төрх)
    final avatarSize = showRing ? size - 7 : size;

    Widget avatar;
    final preset = NightOwlAvatars.fromValue(imageUrl);
    if (preset != null) {
      avatar = _presetAvatar(avatarSize, preset);
    } else if (NightOwlAvatars.isNetworkPhoto(imageUrl)) {
      avatar = ClipOval(
        child: AuthorizedImage(
          imageUrl: imageUrl!.trim(),
          width: avatarSize,
          height: avatarSize,
          fit: BoxFit.cover,
          memCacheWidth: decodeWidth(avatarSize),
          fadeInDuration: const Duration(milliseconds: 120),
          // Not an owl: it looked like another person for a moment.
          placeholder: (_, __) => ColoredBox(
              color: onDark ? AppColors.bgSurfaceDark : AppColors.bgSurface),
          errorWidget: (_, __, ___) => _placeholder(avatarSize),
        ),
      );
    } else {
      avatar = _placeholder(avatarSize);
    }

    if (showRing) {
      // Story ring — magenta → pink → cyan sweep + суурь өнгийн нарийн завсар
      avatar = Container(
        width: size,
        height: size,
        decoration: const BoxDecoration(
          shape: BoxShape.circle,
          gradient: AppColors.storyRingGradient,
        ),
        padding: const EdgeInsets.all(2),
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: onDark ? AppColors.bgBaseDark : AppColors.bgBase,
          ),
          padding: const EdgeInsets.all(1.5),
          child: avatar,
        ),
      );
    }

    if (showOnlineDot) {
      avatar = Stack(
        children: [
          avatar,
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: size * 0.27,
              height: size * 0.27,
              decoration: BoxDecoration(
                color: AppColors.success,
                shape: BoxShape.circle,
                // Хүрээ нь идэвхтэй theme-ийн суурьтай нийлнэ (light дээр цайвар)
                border: Border.all(
                    color: onDark ? AppColors.bgBaseDark : AppColors.bgBase,
                    width: 1.5),
                // Online — lime неон гэрэлтэлт
                boxShadow: [
                  BoxShadow(
                      color: AppColors.success.withValues(alpha: 0.55),
                      blurRadius: 8,
                      spreadRadius: 0.5),
                ],
              ),
            ),
          ),
        ],
      );
    }

    return SizedBox(width: size, height: size, child: avatar);
  }

  /// How wide a picture is decoded. All small ones share one size, so a face
  /// seen in one list is there at once in the next.
  static int decodeWidth(double size) =>
      size <= 64 ? 192 : (size * 3).round().clamp(1, 512);

  /// The owls drawn for people without a photo, ready before the first list.
  static void warmOwls(BuildContext context) {
    for (final owl in NightOwlAvatars.all) {
      for (final size in const [64.0, 96.0]) {
        precacheImage(
            ResizeImage(AssetImage(owl.assetPath), width: decodeWidth(size)),
            context,
            onError: (_, __) {});
      }
    }
  }

  Widget _placeholder(double sz) {
    return _presetAvatar(sz, NightOwlAvatars.defaultPreset);
  }

  Widget _presetAvatar(double sz, NightOwlAvatarPreset preset) => ClipOval(
        child: Image.asset(preset.assetPath,
            width: sz,
            height: sz,
            fit: BoxFit.cover,
            cacheWidth: decodeWidth(sz),
            excludeFromSemantics: true,
            errorBuilder: (_, __, ___) => Image.asset(
                'assets/icons/night_owl_mark.png',
                width: sz,
                height: sz,
                fit: BoxFit.contain,
                excludeFromSemantics: true)),
      );
}
