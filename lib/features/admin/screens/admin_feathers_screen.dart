import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/settings_rows.dart';
import '../../discovery/widgets/venue_picker.dart';
import '../../feathers/screens/feathers_screen.dart' show FeatherEntryRow;
import '../../feathers/services/feather_service.dart';
import '../../feed/widgets/mention_picker.dart';
import '../widgets/admin_gate.dart';
import '../widgets/admin_widgets.dart';
import '../../../core/l10n/tr.dart';

final _adminFeathersProvider = FutureProvider.autoDispose<AdminFeathers>(
    (ref) => ref.watch(featherServiceProvider).admin());

/// Admins: how many feathers went out, the partner places and their staff,
/// the last hundred entries, and the switch for the whole thing.
class AdminFeathersScreen extends StatelessWidget {
  const AdminFeathersScreen({super.key});
  @override
  Widget build(BuildContext context) => const AdminGate(child: _Feathers());
}

class _Feathers extends ConsumerStatefulWidget {
  const _Feathers();
  @override
  ConsumerState<_Feathers> createState() => _FeathersState();
}

class _FeathersState extends ConsumerState<_Feathers> {
  bool _busy = false;

  /// Runs one change and reads everything again.
  Future<void> _change(Future<void> Function(FeatherService service) change,
      {String? done}) async {
    if (_busy) return;
    setState(() => _busy = true);
    var text = done ?? tr('Хадгаллаа');
    try {
      await change(ref.read(featherServiceProvider));
      ref.invalidate(_adminFeathersProvider);
      ref.invalidate(feathersProvider);
    } catch (error) {
      text = error is PostgrestException && error.code == '23505'
          ? tr('Энэ хэрэглэгчийн нэр аль хэдийн ашиглагдаж байна.')
          : tr('Хадгалж чадсангүй. Дахин оролдоно уу.');
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<bool> _sure(String title, String text, String yes) async =>
      await showDialog<bool>(
          context: context,
          builder: (dialog) =>
              AlertDialog(title: Text(title), content: Text(text), actions: [
                TextButton(
                    onPressed: () => Navigator.of(dialog).pop(false),
                    child: Text(tr('Болих'))),
                FilledButton(
                    onPressed: () => Navigator.of(dialog).pop(true),
                    child: Text(yes)),
              ])) ??
      false;

  Future<void> _switch(bool on) async {
    if (!on &&
        !await _sure(tr('Өдийг түр зогсоох уу?'),
            tr('Хэн ч шинэ өд авахгүй. Цуглуулсан өд хэвээр үлдэнэ.'), tr('Зогсоох'))) {
      return;
    }
    await _change((service) => service.setEnabled(on));
  }

  Future<void> _addVenue() async {
    final place = await pickDiscoveryVenue(context,
        title: tr('Түнш газар нэмэх'),
        helperText: tr('Зочид нь тэндээс код авч өд цуглуулна.'));
    if (place == null) return;
    await _change((service) => service.setVenue(place['ref'] as String, true));
  }

  Future<void> _addStaff(AdminFeatherVenue venue) async {
    final person = await pickMention(context,
        tagged: {for (final one in venue.staff) one.id},
        title: tr('Ажилтан нэмэх'),
        subtitle: tr('{0}-ийн кодыг энэ хүн утаснаасаа харна.', [venue.name]));
    if (person == null) return;
    await _change((service) => service.setStaff(venue.ref, person.id, true));
  }

  Future<void> _removeStaff(
      AdminFeatherVenue venue, ({String id, String username}) person) async {
    if (!await _sure(tr('{0} хасах уу?', [person.username]),
        tr('{0}-ийн кодыг цаашид харахгүй.', [venue.name]), tr('Хасах'))) {
      return;
    }
    await _change((service) => service.setStaff(venue.ref, person.id, false));
  }

  /// One login for a place: made, or given a new password.
  Future<void> _login(AdminFeatherVenue venue) async {
    final name = venue.login ??
        await showDialog<String>(
            context: context, builder: (_) => _LoginNameDialog(venue));
    if (name == null || !mounted) return;
    if (venue.login != null &&
        !await _sure(
            tr('Шинэ нууц үг үүсгэх үү?'),
            tr('Хуучин нууц үг ажиллахаа болино. Одоо нэвтэрсэн {0} утас гарна.',
                [venue.onShift]),
            tr('Үүсгэх'))) {
      return;
    }
    ({String name, String password})? made;
    await _change((service) async => made = await service.makeLogin(venue.ref, name));
    if (made case final login? when mounted) {
      await showDialog<void>(
          context: context,
          barrierDismissible: false,
          // Nor does Android's back close it: the password is not seen again.
          builder: (_) => PopScope(
              canPop: false, child: _LoginDialog(venue.name, login)));
    }
  }

  Future<void> _dropLogin(AdminFeatherVenue venue) async {
    if (!await _sure(
        tr('Нэвтрэлтийг хаах уу?'),
        tr('{0}-ийн ажилтнууд "{1}" нэрээр нэвтрэхээ болино.',
            [venue.name, venue.login]),
        tr('Хаах'))) {
      return;
    }
    await _change((service) => service.dropLogin(venue.ref));
  }

  Future<void> _takeBack(AdminFeatherEntry row) async {
    final reason = await showDialog<String>(
        context: context, builder: (_) => _ReasonDialog(row));
    if (reason == null) return;
    await _change((service) => service.takeBack(row.entry.id, reason),
        done: tr('Өдийг цуцаллаа'));
  }

  @override
  Widget build(BuildContext context) {
    final overview = ref.watch(_adminFeathersProvider);
    void refresh() => ref.invalidate(_adminFeathersProvider);
    return AdminScaffold(
      title: tr('Өд'),
      onRefresh: refresh,
      child: overview.when(
        skipLoadingOnRefresh: true,
        loading: () => const AdminLoading(),
        error: (_, __) => AdminMessage(
            icon: Icons.cloud_off,
            title: tr('Ачаалж чадсангүй'),
            message: tr('Сүлжээгээ шалгаад дахин оролдоно уу.'),
            onRetry: refresh),
        data: _page,
      ),
    );
  }

  Widget _page(AdminFeathers data) => ListView(
        padding: const EdgeInsets.all(AppSpacing.page),
        children: [
          if (_busy) const LinearProgressIndicator(),
          SettingsCard(children: [
            SettingsRow(
                icon: Icons.power_settings_new_rounded,
                title: tr('Өд цуглуулах'),
                subtitle: data.enabled ? tr('Ажиллаж байна') : tr('Түр зогссон'),
                onTap: _busy ? null : () => _switch(!data.enabled),
                trailing: SettingsSwitch(
                    value: data.enabled, onChanged: _busy ? null : _switch)),
            const SettingsDivider(),
            SettingsRow(
                icon: Icons.insights_outlined,
                title: tr('{0} өд', [featherCount(data.monthGiven)]),
                subtitle:
                    tr('Энэ сард тараасан. Дээд хязгаар {0}.', [featherCount(data.monthBudget)])),
            const SettingsDivider(),
            SettingsRow(
                icon: Icons.people_outline,
                title: tr('{0} хүн', [data.people]),
                subtitle: tr('Өдтэй хэрэглэгчид')),
          ]),
          const SizedBox(height: AppSpacing.x6),
          SettingsSectionLabel(tr('Түнш газрууд')),
          const SizedBox(height: AppSpacing.x3),
          for (final venue in data.venues) ...[
            _venue(venue),
            const SizedBox(height: AppSpacing.x3),
          ],
          SettingsCard(children: [
            SettingsRow(
                key: const ValueKey('admin-feather-venue-add'),
                icon: Icons.add_location_alt_outlined,
                title: tr('Түнш газар нэмэх'),
                onTap: _busy ? null : _addVenue),
          ]),
          const SizedBox(height: AppSpacing.x6),
          SettingsSectionLabel(tr('Сүүлийн өд')),
          const SizedBox(height: AppSpacing.x3),
          if (data.entries.isEmpty)
            Text(tr('Одоогоор хэн ч өд аваагүй байна.'),
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textSecondary))
          else
            SettingsCard(children: [
              for (final (i, row) in data.entries.indexed) ...[
                if (i > 0) const SettingsDivider(),
                FeatherEntryRow(row.entry,
                    key: ValueKey('admin-feather-${row.entry.id}'),
                    who: row.username,
                    onTap: _busy || row.entry.voided
                        ? null
                        : () => _takeBack(row)),
              ],
            ]),
        ],
      );

  Widget _venue(AdminFeatherVenue venue) => SettingsCard(children: [
        SettingsRow(
            icon: AppIcons.venue,
            title: venue.name,
            subtitle:
                tr('Өнөө шөнө {0}, энэ сард {1} зочин', [venue.tonight, venue.month]),
            onTap: _busy
                ? null
                : () => _change(
                    (service) => service.setVenue(venue.ref, !venue.active)),
            trailing: SettingsSwitch(
                value: venue.active,
                onChanged: _busy
                    ? null
                    : (on) =>
                        _change((service) => service.setVenue(venue.ref, on)))),
        for (final person in venue.staff) ...[
          const SettingsDivider(),
          SettingsRow(
              icon: Icons.badge_outlined,
              title: person.username,
              subtitle: tr('Код үзүүлэх ажилтан'),
              trailing: IconButton(
                  tooltip: tr('Хасах'),
                  icon: const Icon(AppIcons.close),
                  onPressed: _busy ? null : () => _removeStaff(venue, person))),
        ],
        const SettingsDivider(),
        SettingsRow(
            key: ValueKey('admin-feather-login-${venue.ref}'),
            icon: Icons.key_outlined,
            title: venue.login ?? tr('Ажилтны нэвтрэх нэр үүсгэх'),
            subtitle: venue.login == null
                ? tr('Нэг нэр, нууц үгээр бүх ажилтан нэвтэрнэ')
                : tr('Одоо {0} утсанд нэвтэрсэн. Дарж шинэ нууц үг авна.',
                    [venue.onShift]),
            onTap: _busy ? null : () => _login(venue),
            trailing: venue.login == null
                ? null
                : IconButton(
                    tooltip: tr('Нэвтрэлтийг хаах'),
                    icon: const Icon(AppIcons.close),
                    onPressed: _busy ? null : () => _dropLogin(venue))),
        const SettingsDivider(),
        SettingsRow(
            key: ValueKey('admin-feather-staff-${venue.ref}'),
            icon: Icons.person_add_alt_1_outlined,
            title: tr('Ажилтан нэмэх'),
            onTap: _busy ? null : () => _addStaff(venue)),
      ]);
}

class _LoginNameDialog extends StatefulWidget {
  final AdminFeatherVenue venue;
  const _LoginNameDialog(this.venue);
  @override
  State<_LoginNameDialog> createState() => _LoginNameDialogState();
}

class _LoginNameDialogState extends State<_LoginNameDialog> {
  // "Sugar Lounge" → "sugarlounge": something to begin with.
  late final _name = TextEditingController(
      text: widget.venue.name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), ''));

  /// As the server takes it.
  bool get _good =>
      RegExp(r'^[a-z0-9][a-z0-9._-]{2,29}$').hasMatch(_name.text.trim());

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(tr('Ажилтны нэвтрэх нэр')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
              tr('{0}: латин жижиг үсэг, тоо, 3-30 тэмдэгт. Нууц үгийг нь бид үүсгэнэ.',
                  [widget.venue.name]),
              style: AppTextStyles.bodyMd),
          const SizedBox(height: AppSpacing.x3),
          TextField(
              key: const ValueKey('admin-login-name'),
              controller: _name,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              maxLength: 30,
              inputFormatters: [
                TextInputFormatter.withFunction((_, typed) =>
                    typed.copyWith(text: typed.text.toLowerCase()))
              ],
              onChanged: (_) => setState(() {})),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(tr('Болих'))),
          FilledButton(
              onPressed: _good
                  ? () => Navigator.of(context).pop(_name.text.trim())
                  : null,
              child: Text(tr('Үүсгэх'))),
        ],
      );
}

/// The only time the password is seen.
class _LoginDialog extends StatelessWidget {
  final String venue;
  final ({String name, String password}) login;
  const _LoginDialog(this.venue, this.login);

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(venue),
        content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('Нэвтрэх нэр'), style: AppTextStyles.bodySm),
              SelectableText(login.name, style: AppTextStyles.h3),
              const SizedBox(height: AppSpacing.x3),
              Text(tr('Нууц үг'), style: AppTextStyles.bodySm),
              SelectableText(login.password,
                  key: const ValueKey('admin-login-password'),
                  style: AppTextStyles.h3),
              const SizedBox(height: AppSpacing.x3),
              Text(
                  tr('Нууц үг дахин харагдахгүй. Одоо хуулж аваад ажилтнууддаа өгөөрэй.'),
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.textSecondary)),
            ]),
        actions: [
          TextButton(
              onPressed: () => Clipboard.setData(ClipboardData(
                  text: '$venue\n${tr('Нэвтрэх нэр')}: ${login.name}\n'
                      '${tr('Нууц үг')}: ${login.password}')),
              child: Text(tr('Хуулах'))),
          FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(tr('Болсон'))),
        ],
      );
}

class _ReasonDialog extends StatefulWidget {
  final AdminFeatherEntry row;
  const _ReasonDialog(this.row);
  @override
  State<_ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<_ReasonDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(tr('Өдийг цуцлах уу?')),
        content: SingleChildScrollView(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    tr('{0}: {1} өд. Үйлдэл, шалтгаан түүхэнд бүртгэгдэнэ.', [widget.row.username, featherCount(widget.row.entry.amount)]),
                    style: AppTextStyles.bodyMd),
                const SizedBox(height: AppSpacing.x3),
                TextField(
                    key: const ValueKey('admin-feather-reason'),
                    controller: _reason,
                    minLines: 2,
                    maxLines: 4,
                    maxLength: 1000,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(hintText: tr('Шалтгаан'))),
              ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(tr('Болих'))),
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: AppColors.dangerFill,
                  foregroundColor: Colors.white),
              onPressed: _reason.text.trim().length < 3
                  ? null
                  : () => Navigator.of(context).pop(_reason.text),
              child: Text(tr('Цуцлах##Take back'))),
        ],
      );
}
