import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/policy_links.dart';
import '../../auth/providers/auth_provider.dart';

/// Only an admin puts a new place on the map; the server refuses the others
/// too. Whoever has a place already goes on editing it.
final canAddPlacesProvider = Provider<bool>((ref) =>
    ref
        .watch(currentProfileProvider)
        .valueOrNull
        ?.canModerate(ref.watch(sessionUserIdProvider)) ??
    false);

/// Said where somebody without that right would have added one.
class PlaceRequestNote extends StatelessWidget {
  const PlaceRequestNote({super.key});

  @override
  Widget build(BuildContext context) =>
      Column(mainAxisSize: MainAxisSize.min, children: [
        Text(
            tr('Газрыг Night Owl-ийн баг нэмдэг. Газраа газрын зураг дээр оруулах бол бидэнд бичээрэй.'),
            textAlign: TextAlign.center,
            style:
                AppTextStyles.bodyMd.copyWith(color: AppColors.textSecondary)),
        const SizedBox(height: AppSpacing.x3),
        OutlineButton(
            key: const ValueKey('place-request'),
            size: GradientButtonSize.md,
            fullWidth: false,
            icon: const Icon(Icons.mail_outline_rounded),
            label: tr('Бидэнд бичих'),
            onPressed: () => openAppPolicy(context, AppPolicy.support)),
      ]);
}
