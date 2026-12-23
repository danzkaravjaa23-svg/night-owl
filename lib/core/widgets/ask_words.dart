import 'package:flutter/material.dart';

import '../l10n/tr.dart';
import '../theme/app_colors.dart';
import '../theme/app_text_styles.dart';

/// A window with a few lines to correct. What was saved, or null when the
/// person backed out.
Future<String?> askWords(BuildContext context,
    {required String title,
    required String initial,
    required int maxLength,
    String? hint}) {
  final words = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (dialog) => AlertDialog(
      backgroundColor: AppColors.bgElevated,
      title: Text(title),
      content: TextField(
        key: const ValueKey('ask-words'),
        controller: words,
        minLines: 1,
        maxLines: 6,
        maxLength: maxLength,
        autofocus: true,
        style: AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary),
        decoration: InputDecoration(hintText: hint),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(dialog).pop(),
            child: Text(tr('Болих'),
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textSecondary))),
        TextButton(
            onPressed: () => Navigator.of(dialog).pop(words.text),
            child: Text(tr('Хадгалах'),
                style: AppTextStyles.bodyMd.copyWith(
                    color: AppColors.accentText, fontWeight: FontWeight.w600))),
      ],
    ),
  );
}
