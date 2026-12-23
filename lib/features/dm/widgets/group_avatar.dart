import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../services/chat_media.dart' show chatMediaUrl;

/// The picture of a group, or the common mark of groups without one.
class GroupAvatar extends StatelessWidget {
  /// group_chats.photo_path.
  final String? photo;
  final double size;
  const GroupAvatar({super.key, required this.photo, required this.size});

  @override
  Widget build(BuildContext context) {
    final mark = Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: AppColors.accentGradient,
            boxShadow: AppColors.glowShadow(AppColors.accentStart,
                blur: 12, offset: const Offset(0, 3))),
        child: SculptedIcon(Icons.groups_rounded,
            color: Colors.white, size: size / 2, onDark: true));
    final photo = this.photo;
    return photo == null
        ? mark
        : ClipOval(
            child: SizedBox.square(
                dimension: size,
                child: AuthorizedImage(
                    imageUrl: chatMediaUrl(photo),
                    fit: BoxFit.cover,
                    memCacheWidth: (size * 3).round(),
                    placeholder: (_, __) =>
                        ColoredBox(color: AppColors.bgSurface),
                    errorWidget: (_, __, ___) => mark)));
  }
}
