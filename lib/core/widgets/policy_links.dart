import 'package:flutter/material.dart';
import '../theme/app_text_styles.dart';
import '../l10n/tr.dart';
import 'policy_screen.dart';

/// The pages of the site (web/) that the app shows itself.
enum AppPolicy {
  terms('Үйлчилгээний нөхцөл', 'terms.html'),
  privacy('Нууцлалын бодлого', 'privacy.html'),
  support('Тусламж', 'support.html'),
  childSafety('Хүүхдийн аюулгүй байдал', 'child-safety.html'),
  deleteAccount('Бүртгэл устгах', 'delete-account.html');

  final String title;
  final String file;
  const AppPolicy(this.title, this.file);
}

/// Opens a page of the site inside the app.
Future<void> openAppPolicy(BuildContext context, AppPolicy policy,
        {bool english = false}) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
        builder: (_) => PolicyScreen(policy, english: english)));

class PolicyLinks extends StatelessWidget {
  const PolicyLinks({super.key});

  @override
  Widget build(BuildContext context) => Wrap(
        spacing: 8,
        children: [
          for (final policy in [AppPolicy.terms, AppPolicy.privacy])
            TextButton(
                style: TextButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    textStyle: AppTextStyles.btnSm),
                onPressed: () => openAppPolicy(context, policy),
                child: Text(tr(policy.title))),
        ],
      );
}
