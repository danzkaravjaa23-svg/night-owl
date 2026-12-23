import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/language_provider.dart';
import '../theme/app_colors.dart';

/// "EN" while the app speaks Mongolian, "MN" while it speaks English: on the
/// dark first pages, for somebody who has no Settings yet.
class LanguageButton extends ConsumerWidget {
  const LanguageButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final english = ref.watch(languageProvider) == 'en';
    return Semantics(
      label: english ? 'Монгол' : 'English',
      button: true,
      excludeSemantics: true,
      child: TextButton(
        key: const ValueKey('language-button'),
        onPressed: () => ref
            .read(languageProvider.notifier)
            .choose(english ? 'mn' : 'en')
            .ignore(),
        style: TextButton.styleFrom(
            foregroundColor: AppColors.textPrimaryDark,
            minimumSize: const Size(44, 44)),
        child: Text(english ? 'MN' : 'EN'),
      ),
    );
  }
}
