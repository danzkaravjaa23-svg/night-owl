import 'package:flutter/material.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/gradient_button.dart';

/// Says that I blocked this person, with the way back: on their profile in
/// place of Follow and Message, in our chat in place of the message field.
class BlockedNotice extends StatelessWidget {
  final bool busy;
  final VoidCallback onUnblock;
  const BlockedNotice({super.key, required this.busy, required this.onUnblock});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          color: AppColors.bgSurface,
          borderRadius: BorderRadius.circular(AppRadii.lg),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.block, color: AppColors.danger, size: 16),
            const SizedBox(width: 8),
            Flexible(
              child: Text(tr('Та энэ хэрэглэгчийг блоклосон'),
                  textAlign: TextAlign.center,
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.textSecondary)),
            ),
          ]),
          const SizedBox(height: 12),
          GradientButton(
            label: tr('Блокоо цуцлах'),
            size: GradientButtonSize.md,
            fullWidth: false,
            busy: busy,
            onPressed: onUnblock,
          ),
        ]),
      );
}
