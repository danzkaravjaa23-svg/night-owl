import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Factor;
import 'package:url_launcher/url_launcher.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/share/app_share.dart' show ShareContent;
import '../../../core/share/qr_sheet.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/settings_rows.dart';
import '../services/second_step.dart';
import '../widgets/auth_ui.dart';
import '../widgets/code_field.dart';

/// Switches the second step of my sign-in on and off, and adds a second phone
/// for the day the first one is lost.
class TwoStepScreen extends ConsumerStatefulWidget {
  const TwoStepScreen({super.key});
  @override
  ConsumerState<TwoStepScreen> createState() => _TwoStepScreenState();
}

class _TwoStepScreenState extends ConsumerState<TwoStepScreen> {
  late final _step = ref.read(secondStepProvider);
  final _code = TextEditingController();
  List<Factor>? _phones;

  /// The authenticator being added.
  ({String id, String secret, String uri, String qr})? _new;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  /// One thing at a time; what went wrong is said on the page.
  Future<void> _do(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action().timeout(const Duration(seconds: 25));
    } catch (error) {
      if (mounted) setState(() => _error = SecondStep.say(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _load() => _do(() async {
        final phones = await _step.phones();
        if (mounted) setState(() => _phones = phones);
      });

  Future<void> _begin() => _do(() async {
        final made = await _step.begin();
        _code.clear();
        if (mounted) setState(() => _new = made);
      });

  Future<void> _confirm() async {
    if (_code.text.length < 6) {
      setState(() => _error = tr('6 оронтой кодоо бүтнээр нь бичнэ үү.'));
      return;
    }
    await _do(() async {
      try {
        await _step.confirm(_new!.id, _code.text);
      } catch (_) {
        _code.clear();
        rethrow;
      }
      final phones = await _step.phones();
      if (!mounted) return;
      setState(() {
        _new = null;
        _phones = phones;
      });
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('2 шатлалт нэвтрэлт асаалттай боллоо.'))));
    });
  }

  Future<void> _remove(Factor phone) async {
    final last = _phones!.length == 1;
    final sure = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: Text(last
                  ? tr('2 шатлалт нэвтрэлтийг унтраах уу?')
                  : tr('Энэ төхөөрөмжийг хасах уу?')),
              content: Text(last
                  ? tr(
                      'Дараа нь зөвхөн нууц үгээр нэвтэрнэ. Нууц үг алдагдвал админы эрх эрсдэнэ.')
                  : tr('Түүний код цаашид хүчингүй болно.')),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: Text(tr('Болих'))),
                FilledButton(
                    key: const ValueKey('two-step-remove-confirm'),
                    onPressed: () => Navigator.pop(dialog, true),
                    style: FilledButton.styleFrom(
                        backgroundColor: AppColors.dangerFill,
                        foregroundColor: Colors.white),
                    child: Text(last ? tr('Унтраах') : tr('Хасах'))),
              ],
            ));
    if (sure != true) return;
    await _do(() async {
      await _step.remove(phone.id);
      final phones = await _step.phones();
      if (mounted) setState(() => _phones = phones);
    });
  }

  @override
  Widget build(BuildContext context) {
    final phones = _phones;
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppHeader.title(title: tr('2 шатлалт нэвтрэлт')),
      body: phones == null && _error == null
          ? Center(child: OwlLoading(message: tr('Шалгаж байна…')))
          : ListView(
              padding: EdgeInsets.fromLTRB(
                  AppSpacing.page,
                  AppSpacing.page,
                  AppSpacing.page,
                  AppSpacing.page + MediaQuery.paddingOf(context).bottom),
              children: [
                if (_error != null) ...[
                  Semantics(liveRegion: true, child: AuthErrorBox(_error!)),
                  const SizedBox(height: AppSpacing.x4),
                ],
                if (phones == null)
                  TextButton(onPressed: _load, child: Text(tr('Дахин оролдох')))
                else if (_new case final made?)
                  ..._adding(made)
                else
                  ..._state(phones),
              ],
            ),
    );
  }

  Widget _words(String text) => Text(text,
      style: AppTextStyles.bodyMd
          .copyWith(color: AppColors.textSecondary, height: 1.45));

  List<Widget> _state(List<Factor> phones) => [
        Icon(
            phones.isEmpty
                ? Icons.gpp_maybe_outlined
                : Icons.verified_user_rounded,
            size: 56,
            color: phones.isEmpty ? AppColors.textTertiary : AppColors.success),
        const SizedBox(height: AppSpacing.x3),
        Text(phones.isEmpty ? tr('Унтраалттай') : tr('Асаалттай'),
            key: const ValueKey('two-step-state'),
            textAlign: TextAlign.center,
            style: AppTextStyles.h2),
        const SizedBox(height: AppSpacing.x3),
        _words(phones.isEmpty
            ? tr(
                'Асаавал нэвтрэх бүрт нууц үгийн дараа утасны тань Authenticator аппын 6 оронтой код асууна. Нууц үг алдагдсан ч хэн ч админ хэсэгт орж чадахгүй.')
            : tr(
                'Нэвтрэх бүрт код асууна. Утсаа гээвэл нэвтэрч чадахгүй болох тул хоёр дахь төхөөрөмж нэмж нөөцлөөрэй.')),
        const SizedBox(height: AppSpacing.x5),
        if (phones.isNotEmpty) ...[
          SettingsCard(children: [
            for (final (i, phone) in phones.indexed) ...[
              if (i > 0) const SettingsDivider(),
              SettingsRow(
                  key: ValueKey('two-step-phone-$i'),
                  icon: Icons.phonelink_lock_outlined,
                  title: tr('Төхөөрөмж {0}', [i + 1]),
                  subtitle: tr('Нэмсэн: {0}',
                      [phone.createdAt.toLocal().toString().substring(0, 16)]),
                  trailing:
                      Icon(Icons.close_rounded, color: AppColors.textSecondary),
                  onTap: _busy ? null : () => _remove(phone)),
            ],
          ]),
          const SizedBox(height: AppSpacing.x5),
        ],
        GradientButton(
            key: const ValueKey('two-step-add'),
            label: phones.isEmpty ? tr('Асаах') : tr('Нөөц төхөөрөмж нэмэх'),
            busy: _busy,
            onPressed: _begin),
      ];

  List<Widget> _adding(
          ({String id, String secret, String uri, String qr}) made) =>
      [
        Text(tr('1. Authenticator-т нэмэх'), style: AppTextStyles.title),
        const SizedBox(height: AppSpacing.x2),
        _words(defaultTargetPlatform == TargetPlatform.android
            ? tr('Google Authenticator апп ашиглана. Товч дарахад апп нээгдэнэ.')
            : tr(
                'iPhone-ийн Passwords, эсвэл Google Authenticator апп ашиглана. Товч дарахад апп нээгдэнэ.')),
        const SizedBox(height: AppSpacing.x3),
        OutlineButton(
            key: const ValueKey('two-step-open'),
            label: tr('Энэ утсанд нэмэх'),
            onPressed: () async {
              var opened = false;
              try {
                opened = await launchUrl(Uri.parse(made.uri),
                    mode: LaunchMode.externalApplication);
              } catch (_) {}
              if (!opened && mounted) {
                setState(() => _error = tr(
                    'Authenticator апп нээгдсэнгүй. Доорх түлхүүрийг хуулж, апп дээрээ гараар нэмээрэй.'));
              }
            }),
        if (canShowQr) ...[
          const SizedBox(height: AppSpacing.x2),
          OutlineButton(
              label: tr('Өөр утсаар уншуулах (QR)'),
              onPressed: () => showQrSheet(
                  context,
                  ShareContent(
                      url: made.uri, title: tr('2 шатлалт нэвтрэлт')))),
        ] else ...[
          // For a second phone. The iPhone draws its own.
          const SizedBox(height: AppSpacing.x3),
          Center(
              child: Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(AppSpacing.x2),
                  child: SvgPicture.string(made.qr,
                      key: const ValueKey('two-step-qr'),
                      width: 200,
                      height: 200,
                      semanticsLabel: tr('QR код')))),
        ],
        const SizedBox(height: AppSpacing.x3),
        Material(
            color: AppColors.bgSurface,
            borderRadius: AppRadii.mdR,
            child: ListTile(
                title: Text(tr('Гараар нэмэх түлхүүр'),
                    style: AppTextStyles.bodyXs
                        .copyWith(color: AppColors.textSecondary)),
                subtitle: Text(made.secret,
                    key: const ValueKey('two-step-secret'),
                    style: AppTextStyles.bodyMd),
                trailing: IconButton(
                    tooltip: tr('Хуулах'),
                    icon: const Icon(Icons.copy_rounded),
                    onPressed: () {
                      unawaited(
                          Clipboard.setData(ClipboardData(text: made.secret)));
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                          content: Text(tr(
                              'Түлхүүр хуулагдлаа. Хэнд ч бүү илгээгээрэй.'))));
                    }))),
        const SizedBox(height: AppSpacing.x6),
        Text(tr('2. Гарч ирсэн кодыг бичих'), style: AppTextStyles.title),
        const SizedBox(height: AppSpacing.x3),
        CodeField(
            key: const ValueKey('two-step-code'),
            controller: _code,
            label: tr('6 оронтой код'),
            enabled: !_busy,
            autofocus: false,
            onDone: _confirm),
        const SizedBox(height: AppSpacing.x5),
        GradientButton(
            key: const ValueKey('two-step-confirm'),
            label: tr('Баталгаажуулах'),
            busy: _busy,
            onPressed: _confirm),
        TextButton(
            onPressed: _busy ? null : () => setState(() => _new = null),
            child: Text(tr('Болих'))),
      ];
}
