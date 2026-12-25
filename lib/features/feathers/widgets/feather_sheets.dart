import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feed/widgets/tag_suggestions.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/feather_icon.dart';
import '../../../core/widgets/gradient_button.dart';
import '../services/feather_service.dart';
import '../../../core/l10n/tr.dart';

/// Asks who invited me. True once the server knows.
Future<bool> showInviterSheet(BuildContext context) async =>
    await showAppSheet<bool>(
        context: context, builder: (_) => const _InviterSheet()) ??
    false;

/// Asks for the code on the staff's phone. Feathers may have come however
/// the sheet was closed: count them again.
Future<void> showFeatherCodeSheet(BuildContext context, Feathers feathers) =>
    showAppSheet<void>(
        context: context, builder: (_) => _CodeSheet(feathers.rules));

/// Asks for the name and password of a partner place. The place whose code
/// can be shown now, or null.
Future<String?> showStaffSignInSheet(BuildContext context) =>
    showAppSheet<String>(
        context: context, builder: (_) => const _StaffSignInSheet());

/// How feathers are earned, in plain words.
Future<void> showFeatherRules(BuildContext context, FeatherRules rules) =>
    showAppSheet<void>(context: context, builder: (_) => _RulesSheet(rules));

/// Keeps a sheet with a text field above the keyboard.
class _SheetBody extends StatelessWidget {
  final List<Widget> children;
  const _SheetBody({required this.children});

  @override
  Widget build(BuildContext context) => Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: AppSpacing.x5),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children),
          ),
        ),
      );
}

class _Problem extends StatelessWidget {
  final String text;
  const _Problem(this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: AppSpacing.x2),
        child: Semantics(
          liveRegion: true,
          child: Text(text,
              style: AppTextStyles.bodySm.copyWith(color: AppColors.danger)),
        ),
      );
}

class _InviterSheet extends ConsumerStatefulWidget {
  const _InviterSheet();

  @override
  ConsumerState<_InviterSheet> createState() => _InviterSheetState();
}

class _InviterSheetState extends ConsumerState<_InviterSheet> {
  final _name = TextEditingController();
  bool _busy = false;
  String? _problem;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    if (_name.text.replaceAll('@', '').trim().isEmpty) {
      setState(() => _problem = tr('Урьсан хүнийхээ нэрийг бичээрэй.'));
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    final answer =
        await ref.read(featherServiceProvider).nameInviter(_name.text);
    if (!mounted) return;
    if (answer == InviterAnswer.ok) {
      if (sheetOpen(context)) Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _problem = answer.message;
    });
  }

  @override
  Widget build(BuildContext context) => _SheetBody(children: [
        AppSheetHeader(
            title: tr('Хэн таныг урьсан бэ?'),
            subtitle: tr('Найзынхаа хэрэглэгчийн нэрийг бичнэ үү.')),
        Padding(
          padding: AppSpacing.pageH,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
              key: const ValueKey('inviter-name'),
              controller: _name,
              autofocus: true,
              // Never disabled while sending: the keyboard would close and
              // not come back for the second try.
              autocorrect: false,
              enableSuggestions: false,
              maxLength: 40,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _send(),
              style:
                  AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary),
              decoration: InputDecoration(
                  hintText: tr('@нэр'),
                  counterText: '',
                  prefixIcon: const Icon(Icons.alternate_email_rounded)),
            ),
            TagSuggestions(
                controller: _name,
                nameOnly: true,
                padding: const EdgeInsets.only(top: AppSpacing.x2)),
            if (_problem != null) _Problem(_problem!),
            const SizedBox(height: AppSpacing.x4),
            GradientButton(
                key: const ValueKey('inviter-send'),
                label: tr('Илгээх'),
                busy: _busy,
                onPressed: _send),
          ]),
        ),
      ]);
}

class _StaffSignInSheet extends ConsumerStatefulWidget {
  const _StaffSignInSheet();

  @override
  ConsumerState<_StaffSignInSheet> createState() => _StaffSignInSheetState();
}

class _StaffSignInSheetState extends ConsumerState<_StaffSignInSheet> {
  final _name = TextEditingController(), _password = TextEditingController();
  bool _busy = false, _visible = false;
  String? _problem;

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    if (_name.text.trim().isEmpty || _password.text.trim().isEmpty) {
      setState(() => _problem = tr('Нэвтрэх нэр, нууц үгээ бичээрэй.'));
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    final answer = await ref
        .read(featherServiceProvider)
        .staffSignIn(_name.text, _password.text);
    if (!mounted) return;
    if (answer.ref case final place?) {
      if (sheetOpen(context)) Navigator.of(context).pop(place);
      return;
    }
    setState(() {
      _busy = false;
      _problem = answer.message;
    });
  }

  @override
  Widget build(BuildContext context) => _SheetBody(children: [
        AppSheetHeader(
            title: tr('Ажилтнаар нэвтрэх'),
            subtitle: tr(
                'Газрынхаа нэр, нууц үгийг менежерээсээ аваарай. 12 цагийн дараа өөрөө гарна.')),
        Padding(
          padding: AppSpacing.pageH,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
              key: const ValueKey('staff-name'),
              controller: _name,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              maxLength: 30,
              textInputAction: TextInputAction.next,
              style:
                  AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary),
              decoration: InputDecoration(
                  hintText: tr('Нэвтрэх нэр'),
                  counterText: '',
                  prefixIcon: const Icon(Icons.storefront_outlined)),
            ),
            const SizedBox(height: AppSpacing.x3),
            TextField(
              key: const ValueKey('staff-password'),
              controller: _password,
              obscureText: !_visible,
              autocorrect: false,
              enableSuggestions: false,
              maxLength: 40,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _send(),
              style:
                  AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary),
              decoration: InputDecoration(
                  hintText: tr('Нууц үг'),
                  counterText: '',
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                  suffixIcon: IconButton(
                      tooltip: _visible
                          ? tr('Нууц үгийг нуух')
                          : tr('Нууц үгийг харуулах'),
                      onPressed: () => setState(() => _visible = !_visible),
                      icon: Icon(_visible
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined))),
            ),
            if (_problem != null) _Problem(_problem!),
            const SizedBox(height: AppSpacing.x4),
            GradientButton(
                key: const ValueKey('staff-send'),
                label: tr('Нэвтрэх'),
                busy: _busy,
                onPressed: _send),
          ]),
        ),
      ]);
}

class _CodeSheet extends ConsumerStatefulWidget {
  final FeatherRules rules;
  const _CodeSheet(this.rules);

  @override
  ConsumerState<_CodeSheet> createState() => _CodeSheetState();
}

class _CodeSheetState extends ConsumerState<_CodeSheet> {
  final _code = TextEditingController();
  bool _busy = false;
  String? _problem;
  FeatherVisit? _visit;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    if (_code.text.length != 6) {
      setState(() => _problem = tr('Код 6 оронтой тоо байна.'));
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    final visit = await ref.read(featherServiceProvider).enterCode(_code.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (visit.ok) {
        _visit = visit;
      } else {
        _problem = visit.message;
        if (visit.status == 'wrong') _code.clear();
      }
    });
    if (visit.ok) {
      FocusScope.of(context).unfocus();
      HapticFeedback.mediumImpact();
    }
  }

  @override
  Widget build(BuildContext context) =>
      _visit == null ? _ask() : _thanks(_visit!);

  Widget _ask() => _SheetBody(children: [
        AppSheetHeader(
            title: tr('Газрын код'),
            subtitle:
                tr('Ажилтнаас кодыг нь асуугаарай. Код минут тутам солигдоно.')),
        Padding(
          padding: AppSpacing.pageH,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
              key: const ValueKey('feather-code'),
              controller: _code,
              autofocus: true,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ],
              textAlign: TextAlign.center,
              onChanged: (text) {
                if (text.length == 6) _send();
              },
              onSubmitted: (_) => _send(),
              style: AppTextStyles.displayMd.copyWith(letterSpacing: 6),
              decoration: InputDecoration(
                  hintText: '000000',
                  hintStyle: AppTextStyles.displayMd.copyWith(
                      letterSpacing: 6, color: AppColors.textTertiary)),
            ),
            if (_problem != null) _Problem(_problem!),
            const SizedBox(height: AppSpacing.x4),
            GradientButton(
                key: const ValueKey('feather-code-send'),
                label: tr('Өд авах'),
                busy: _busy,
                onPressed: _send),
          ]),
        ),
      ]);

  Widget _thanks(FeatherVisit visit) => _SheetBody(children: [
        const SizedBox(height: AppSpacing.x2),
        Center(child: FeatherIcon(size: 64, color: AppColors.accentText)),
        const SizedBox(height: AppSpacing.x3),
        Text(tr('+{0} өд', [featherCount(visit.amount + visit.content)]),
            textAlign: TextAlign.center, style: AppTextStyles.displayMd),
        const SizedBox(height: AppSpacing.x2),
        Padding(
          padding: AppSpacing.pageH,
          child: Text(
              [
                if (visit.venue != null) tr('{0}. Сайхан амраарай!', [visit.venue]),
                if (visit.content > 0)
                  tr('Өнөө шөнийн story, пост тань бас тооцогдлоо.')
                else if (widget.rules.content > 0)
                  tr('Эндээсээ story эсвэл пост оруулбал дахиад +{0} өд.', [featherCount(widget.rules.content)]),
              ].join('\n'),
              textAlign: TextAlign.center,
              style: AppTextStyles.bodyMd
                  .copyWith(color: AppColors.textSecondary)),
        ),
        const SizedBox(height: AppSpacing.x5),
        Padding(
          padding: AppSpacing.pageH,
          child: GradientButton(
              key: const ValueKey('feather-code-done'),
              label: tr('Болсон'),
              onPressed: () => Navigator.of(context).pop()),
        ),
      ]);
}

/// The lines of the rules; the numbers come from the server.
List<(String, String)> featherRuleLines(FeatherRules r) => [
      (
        tr('Өд гэж юу вэ?'),
        tr('Night Owl-ийн урамшууллын оноо. Одоо туршилтын үе: өд мөнгө биш, зарах, бусдад шилжүүлэх боломжгүй. Туршилт дуусахад бүгд тэглэгдэнэ. Дараа нь юунд хэрэглэхийг аппаар зарлана.')
      ),
      (
        tr('Найзаа урих: +{0}', [featherCount(r.invite)]),
        tr('Найз тань бүртгүүлснээсээ хойш {0} хоногийн дотор таны @нэрийг бичиж, {1} хоногийн дотор {2} өөр өдөр аппаа нээвэл танд өд орно. Сард {3} хүртэл найз. Зөвхөн урьсан хүнд өгнө.', [r.claimDays, r.friendWindow, r.friendDays, r.invitesPerMonth])
      ),
      (
        tr('Түнш газарт очих: +{0}', [featherCount(r.visit)]),
        tr('Ажилтны утсан дээрх 6 оронтой кодыг оруулна. Нэг шөнө нэг удаа. Шөнө өглөөний 6 цагт дуусна. Юм худалдаж авах шаардлагагүй.')
      ),
      (
        tr('Story, пост: +{0}', [featherCount(r.content)]),
        tr('Тэр шөнөө кодоо оруулсан газраа байршлаар нь сонгоод зураг, бичлэг оруулбал өгнө. Нэг шөнө нэг удаа. Story-гоо 24 цаг болохоос, постоо {0} хоногоос өмнө устгавал өд буцна.', [r.holdDays])
      ),
      (
        tr('Баталгаажих'),
        tr('Шинэ өд {0} хоног хүлээгдээд баталгаажна. Хуурамч бүртгэл, код дамжуулах зэргээр цуглуулсан өдийг цуцална. Сард нийт тараах өд хязгаартай.', [r.holdDays])
      ),
      (
        'Apple, Google',
        tr('Apple болон Google энэ урамшуулалд оролцоогүй, ивээн тэтгээгүй.')
      ),
    ];

class _RulesSheet extends StatelessWidget {
  final FeatherRules rules;
  const _RulesSheet(this.rules);

  @override
  Widget build(BuildContext context) => _SheetBody(children: [
        AppSheetHeader(title: tr('Өдийн дүрэм')),
        for (final (title, text) in featherRuleLines(rules))
          Padding(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.page, AppSpacing.x2, AppSpacing.page, AppSpacing.x2),
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: AppTextStyles.labelLg),
              const SizedBox(height: AppSpacing.x1),
              Text(text,
                  style: AppTextStyles.bodyMd
                      .copyWith(color: AppColors.textSecondary, height: 1.45)),
            ]),
          ),
      ]);
}
