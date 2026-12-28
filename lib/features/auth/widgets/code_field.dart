import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';

/// A code of digits, large and in the middle. The phone offers the one that
/// has just come in.
class CodeField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final bool enabled, autofocus;
  final int longest;
  final VoidCallback onDone;
  const CodeField(
      {super.key,
      required this.controller,
      required this.label,
      required this.onDone,
      this.enabled = true,
      this.autofocus = true,
      this.longest = 6});

  @override
  Widget build(BuildContext context) => Semantics(
        label: label,
        child: TextField(
          controller: controller,
          autofocus: autofocus,
          enabled: enabled,
          keyboardType: TextInputType.number,
          autofillHints: const [AutofillHints.oneTimeCode],
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(longest),
          ],
          textAlign: TextAlign.center,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => onDone(),
          style: AppTextStyles.displayMd.copyWith(letterSpacing: 6),
          decoration: InputDecoration(
              hintText: '000000',
              hintStyle: AppTextStyles.displayMd
                  .copyWith(letterSpacing: 6, color: AppColors.textTertiary)),
        ),
      );
}
