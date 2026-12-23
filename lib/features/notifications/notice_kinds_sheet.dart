import 'package:flutter/material.dart';

import '../../core/l10n/tr.dart';
import '../../core/services/supabase_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_icons.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/owl_loading.dart';
import '../../core/widgets/settings_rows.dart';

/// Which push notices this account wants. The notices themselves stay in the
/// app; only the phone keeps quiet (public.notice_settings).
Future<void> showNoticeKindsSheet(BuildContext context) => showAppSheet<void>(
    context: context, builder: (_) => const NoticeKindsSheet());

class NoticeKindsSheet extends StatefulWidget {
  const NoticeKindsSheet({super.key});
  @override
  State<NoticeKindsSheet> createState() => _NoticeKindsSheetState();
}

class _NoticeKindsSheetState extends State<NoticeKindsSheet> {
  Set<String>? _off; // null until the server has answered
  bool _failed = false, _saving = false;

  /// A row and the server's kinds behind it.
  static List<(IconData, String, List<String>)> get _kinds => [
        (Icons.chat_bubble_outline_rounded, tr('Мессеж'), ['message']),
        (Icons.groups_outlined, tr('Группийн мессеж'), ['group']),
        (AppIcons.like, tr('Лайк'), ['like']),
        (AppIcons.comment, tr('Сэтгэгдэл, дурдалт'), ['comment', 'mention']),
        (
          Icons.person_add_alt_outlined,
          tr('Шинэ дагагч'),
          ['follow', 'follow_request']
        ),
        (Icons.sensors_rounded, tr('Шууд дамжуулалт'), ['live']),
      ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _failed = false);
    try {
      final row = await SupabaseService.client
          .from('notice_settings')
          .select('off')
          .eq('user_id', SupabaseService.currentUser!.id)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));
      if (mounted) {
        setState(() =>
            _off = {...(row?['off'] as List? ?? const []).cast<String>()});
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _set(List<String> kinds, bool on) async {
    if (_saving) return;
    final before = _off!;
    final after =
        on ? before.difference(kinds.toSet()) : before.union(kinds.toSet());
    setState(() {
      _saving = true;
      _failed = false;
      _off = after;
    });
    try {
      await SupabaseService.client.from('notice_settings').upsert({
        'user_id': SupabaseService.currentUser!.id,
        'off': after.toList(),
      }).timeout(const Duration(seconds: 15));
    } catch (_) {
      if (mounted) {
        setState(() {
          _off = before;
          _failed = true;
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final off = _off;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          AppSheetHeader(
              title: tr('Ямар мэдэгдэл авах'),
              subtitle: tr('Унтраасан ч апп дотор харагдсаар байна')),
          if (off == null && !_failed)
            const Padding(
                padding: EdgeInsets.all(AppSpacing.x8),
                child: OwlLoading(size: 40)),
          if (off != null)
            for (final (icon, title, kinds) in _kinds)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x2),
                child: SettingsRow(
                    key: ValueKey('notice-${kinds.first}'),
                    icon: icon,
                    title: title,
                    onTap: () => _set(kinds, off.contains(kinds.first)),
                    trailing: SettingsSwitch(
                        value: !off.contains(kinds.first),
                        onChanged: (on) => _set(kinds, on))),
              ),
          if (_failed)
            off == null
                ? TextButton(onPressed: _load, child: Text(tr('Дахин оролдох')))
                : Padding(
                    padding: const EdgeInsets.all(AppSpacing.x4),
                    child: Text(tr('Тохиргоо хадгалж чадсангүй'),
                        style: AppTextStyles.bodySm
                            .copyWith(color: AppColors.danger))),
          const SizedBox(height: AppSpacing.x4),
        ]),
      ),
    );
  }
}
