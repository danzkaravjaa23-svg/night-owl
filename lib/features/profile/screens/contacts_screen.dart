import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../dm/widgets/search_field.dart';
import '../services/phone_contacts.dart';

/// The people in the phone's contacts, to invite one by one with [words].
class ContactsScreen extends StatefulWidget {
  final String words;
  const ContactsScreen({super.key, required this.words});
  @override
  State<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends State<ContactsScreen> {
  final _search = TextEditingController();
  late Future<List<PhoneContact>?> _people = PhoneContacts.all();

  /// The numbers a message was opened for.
  final _invited = <String>{};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _invite(PhoneContact person) async {
    var opened = false;
    try {
      opened =
          await launchUrl(PhoneContacts.message(person.phone, widget.words));
    } catch (_) {}
    if (!mounted) return;
    if (opened) {
      setState(() => _invited.add(person.phone));
    } else {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr('Мессеж нээгдсэнгүй.'))));
    }
  }

  Widget _message(String title, String detail, Widget action) => Center(
      child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.x6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const OwlEmotion(mood: OwlMood.patient, size: 72),
            const SizedBox(height: AppSpacing.x4),
            Text(title,
                textAlign: TextAlign.center, style: AppTextStyles.title),
            const SizedBox(height: AppSpacing.x2),
            Text(detail,
                textAlign: TextAlign.center,
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textSecondary)),
            action,
          ])));

  @override
  Widget build(BuildContext context) => Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppHeader.title(title: tr('Утасны харилцагчид')),
      body: FutureBuilder(
          future: _people,
          builder: (context, answer) {
            if (answer.connectionState != ConnectionState.done) {
              return Center(
                  child: OwlLoading(message: tr('Харилцагчдыг уншиж байна…')));
            }
            if (answer.hasError) {
              return _message(
                  tr('Харилцагчдыг уншиж чадсангүй'),
                  '',
                  TextButton(
                      onPressed: () =>
                          setState(() => _people = PhoneContacts.all()),
                      child: Text(tr('Дахин оролдох'))));
            }
            final people = answer.data;
            if (people == null) {
              return _message(
                  tr('Харилцагчдын зөвшөөрөл хаалттай байна'),
                  tr('Утасны тохиргооноос зөвшөөрвөл найзуудаа эндээс урина. Нэр, дугаар нь утаснаас тань гарахгүй.'),
                  PhoneSettingsButton(color: AppColors.accentText));
            }
            final words = _search.text.trim().toLowerCase();
            final digits = words.replaceAll(RegExp(r'[^0-9]'), '');
            final shown = [
              for (final person in people)
                if (words.isEmpty ||
                    person.name.toLowerCase().contains(words) ||
                    (digits.isNotEmpty &&
                        person.phone
                            .replaceAll(RegExp(r'[^0-9]'), '')
                            .contains(digits)))
                  person
            ];
            return Column(children: [
              Padding(
                  padding: const EdgeInsets.fromLTRB(
                      AppSpacing.page, AppSpacing.x2, AppSpacing.page, 0),
                  child: SearchField(
                      controller: _search,
                      hint: tr('Нэр эсвэл дугаар'),
                      onChanged: (_) => setState(() {}))),
              Padding(
                  padding: const EdgeInsets.fromLTRB(
                      AppSpacing.page, AppSpacing.x3, AppSpacing.page, 0),
                  child: Text(
                      tr(
                          '«Урих» дарахад мессеж нээгдэнэ, та өөрөө илгээнэ. Харилцагчид тань утаснаас гарахгүй.'),
                      style: AppTextStyles.bodyXs
                          .copyWith(color: AppColors.textSecondary))),
              Expanded(
                  child: shown.isEmpty
                      ? Center(
                          child: Text(tr('Хүн олдсонгүй'),
                              style: AppTextStyles.bodyMd
                                  .copyWith(color: AppColors.textSecondary)))
                      : ListView.builder(
                          padding: EdgeInsets.fromLTRB(
                              0,
                              AppSpacing.x2,
                              0,
                              AppSpacing.x4 +
                                  MediaQuery.paddingOf(context).bottom),
                          itemCount: shown.length,
                          itemBuilder: (_, i) {
                            final person = shown[i];
                            final name = person.name.isEmpty
                                ? person.phone
                                : person.name;
                            final invited = _invited.contains(person.phone);
                            return ListTile(
                                contentPadding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.page),
                                leading: AppAvatar(
                                    imageUrl: null,
                                    initial:
                                        name.characters.first.toUpperCase(),
                                    size: 44),
                                title: Text(name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyles.labelLg),
                                subtitle: Text(person.phone,
                                    style: AppTextStyles.bodyXs.copyWith(
                                        color: AppColors.textSecondary)),
                                trailing: FilledButton.tonal(
                                    key: ValueKey('contact-${person.phone}'),
                                    style: FilledButton.styleFrom(
                                        backgroundColor: AppColors.control,
                                        foregroundColor: AppColors.accentText),
                                    onPressed: () => _invite(person),
                                    child: Text(invited
                                        ? tr('Дахин урих')
                                        : tr('Урих'))));
                          })),
            ]);
          }));
}
