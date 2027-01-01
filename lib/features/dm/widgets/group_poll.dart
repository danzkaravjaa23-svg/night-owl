import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/services/screen_cache.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/gradient_button.dart';
import '../services/group_polls.dart';
import '../../../core/l10n/tr.dart';

/// A poll in the thread: tap a choice to vote, tap it again to take the
/// vote back. The bars show how the group has voted.
class GroupPollCard extends StatelessWidget {
  final GroupPoll poll;
  final double width;
  final void Function(Set<int> choices)? onVote;
  final VoidCallback? onClose;
  const GroupPollCard(
      {super.key,
      required this.poll,
      required this.width,
      this.onVote,
      this.onClose});

  @override
  Widget build(BuildContext context) => Container(
        key: ValueKey('poll-${poll.id}'),
        width: width,
        padding: const EdgeInsets.all(AppSpacing.x3),
        decoration: BoxDecoration(
            color: AppColors.bgSurface, borderRadius: AppRadii.lgR),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(poll.question,
                  style: AppTextStyles.labelLg
                      .copyWith(color: AppColors.textPrimary)),
              const SizedBox(height: AppSpacing.x1),
              Text(
                  poll.closed
                      ? tr('Санал асуулга хаагдсан')
                      : poll.multiple
                          ? tr('Хэд хэдийг сонгож болно')
                          : tr('Нэгийг сонгоно уу'),
                  style: AppTextStyles.bodyXs
                      .copyWith(color: AppColors.textSecondary)),
              const SizedBox(height: AppSpacing.x2),
              for (var i = 0; i < poll.options.length; i++) _option(i),
              Row(children: [
                Expanded(
                    child: Text(tr('{0} хүн санал өгсөн', [poll.voters]),
                        style: AppTextStyles.bodyXs
                            .copyWith(color: AppColors.textSecondary))),
                if (poll.canClose && !poll.closed && onClose != null)
                  TextButton(
                      key: const ValueKey('poll-close'),
                      onPressed: onClose,
                      child: Text(tr('Хаах'))),
              ]),
            ]),
      );

  Widget _option(int i) {
    final chosen = poll.mine.contains(i);
    final part = poll.voters == 0 ? 0.0 : poll.counts[i] / poll.voters;
    final enabled = !poll.closed && onVote != null;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: chosen,
      label: tr('{0}, {1} санал', [poll.options[i], poll.counts[i]]),
      excludeSemantics: true,
      onTap: enabled ? () => onVote!(poll.choicesAfter(i)) : null,
      child: GestureDetector(
        key: ValueKey('poll-option-$i'),
        behavior: HitTestBehavior.opaque,
        onTap: enabled
            ? () {
                HapticFeedback.selectionClick();
                onVote!(poll.choicesAfter(i));
              }
            : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.x2),
          child: Column(children: [
            Row(children: [
              Icon(
                  chosen
                      ? Icons.check_circle_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 22,
                  color:
                      chosen ? AppColors.accentText : AppColors.textTertiary),
              const SizedBox(width: AppSpacing.x2),
              Expanded(
                  child: Text(poll.options[i],
                      style: AppTextStyles.bodyMd
                          .copyWith(color: AppColors.textPrimary))),
              const SizedBox(width: AppSpacing.x2),
              Text('${poll.counts[i]}',
                  style: AppTextStyles.labelMd
                      .copyWith(color: AppColors.textSecondary)),
            ]),
            const SizedBox(height: AppSpacing.x1),
            ClipRRect(
              borderRadius: AppRadii.pillR,
              child: LinearProgressIndicator(
                  value: part.clamp(0.0, 1.0),
                  minHeight: 5,
                  color: AppColors.accentText,
                  backgroundColor: AppColors.quiet),
            ),
          ]),
        ),
      ),
    );
  }
}

String get pollFailedText => tr('Санал асуулга илгээж чадсангүй. Дахин оролдоно уу.');

/// Polls that were begun and not sent, by group. In memory only, like the words
/// in the field of a chat.
final _begun = ScreenCache<PollDraft>(capacity: 5);

/// Writes a poll for [group]. Null when the person backs out: what was written
/// then stands there the next time. [failed] is one that could not be sent: it
/// opens as it was written.
Future<PollDraft?> showCreatePoll(BuildContext context,
        {required String group, PollDraft? failed}) =>
    showAppSheet<PollDraft>(
        context: context, builder: (_) => _CreatePollSheet(group, failed));

class _CreatePollSheet extends StatefulWidget {
  final String group;
  final PollDraft? failed;
  const _CreatePollSheet(this.group, this.failed);
  @override
  State<_CreatePollSheet> createState() => _CreatePollSheetState();
}

class _CreatePollSheetState extends State<_CreatePollSheet> {
  static const _most = 10;
  final _me = SupabaseService.currentUser?.id;
  late final _key = ScreenCache.key(_me, widget.group);
  late final _from = widget.failed ?? _begun.get(_key);
  late final _question = TextEditingController(text: _from?.question);
  late final _options = [
    // Two empty lines for a new poll, one more for a written one.
    for (final option in [
      ...?_from?.options,
      if (_from?.options.isEmpty ?? true) '',
      ''
    ].take(_most))
      TextEditingController(text: option)
  ];
  late bool _multiple = _from?.multiple ?? false;
  bool _sent = false;

  @override
  void initState() {
    super.initState();
    _question.addListener(_changed);
    for (final option in _options) {
      option.addListener(_changed);
    }
  }

  /// A new empty line appears once the last one is written.
  void _changed() => setState(() {
        if (_options.length < _most && _options.last.text.trim().isNotEmpty) {
          _options.add(TextEditingController()..addListener(_changed));
        }
      });

  List<String> get _written => [
        for (final o in _options)
          if (o.text.trim().isNotEmpty) o.text.trim()
      ];

  bool get _repeated =>
      {for (final o in _written) o.toLowerCase()}.length != _written.length;

  bool get _ready =>
      _question.text.trim().isNotEmpty && _written.length >= 2 && !_repeated;

  @override
  void dispose() {
    // Back, a pull and a tap beside the sheet all close it.
    final draft = PollDraft(_question.text.trim(), _written, _multiple);
    if (_sent || (draft.question.isEmpty && draft.options.isEmpty)) {
      _begun.remove(_key);
    } else if (_me == SupabaseService.currentUser?.id) {
      _begun.put(_key, draft);
    }
    _question.dispose();
    for (final option in _options) {
      option.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          top: false,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AppSheetHeader(title: tr('Санал асуулга')),
            Flexible(
              child: SingleChildScrollView(
                padding: AppSpacing.pageH,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                          key: const ValueKey('poll-question'),
                          controller: _question,
                          autofocus: true,
                          maxLength: 200,
                          minLines: 1,
                          maxLines: 3,
                          textInputAction: TextInputAction.next,
                          decoration: InputDecoration(
                              counterText: '',
                              hintText:
                                  tr('Юу асуух вэ? Жишээ нь: Хаана уулзах вэ?'))),
                      const SizedBox(height: AppSpacing.x4),
                      for (var i = 0; i < _options.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: AppSpacing.x2),
                          child: TextField(
                              key: ValueKey('poll-choice-$i'),
                              controller: _options[i],
                              maxLength: 80,
                              textInputAction: TextInputAction.next,
                              decoration: InputDecoration(
                                  counterText: '',
                                  hintText: tr('Хариулт {0}', [i + 1]))),
                        ),
                      if (_repeated)
                        Text(tr('Ижил хариулт байна.'),
                            style: AppTextStyles.bodySm
                                .copyWith(color: AppColors.danger)),
                      SwitchListTile.adaptive(
                          key: const ValueKey('poll-multiple'),
                          contentPadding: EdgeInsets.zero,
                          value: _multiple,
                          onChanged: (v) => setState(() => _multiple = v),
                          title: Text(tr('Хэд хэдэн хариулт сонгож болно'),
                              style: AppTextStyles.bodyMd
                                  .copyWith(color: AppColors.textPrimary))),
                    ]),
              ),
            ),
            if (widget.failed != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                    AppSpacing.page, AppSpacing.x2, AppSpacing.page, 0),
                child: Semantics(
                  liveRegion: true,
                  child: Text(pollFailedText,
                      textAlign: TextAlign.center,
                      style: AppTextStyles.bodySm
                          .copyWith(color: AppColors.danger)),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.x2,
                  AppSpacing.page, AppSpacing.x4),
              child: GradientButton(
                  key: const ValueKey('poll-send'),
                  label: tr('Группт илгээх'),
                  onPressed: _ready
                      ? () {
                          _sent = true;
                          Navigator.of(context).pop(PollDraft(
                              _question.text.trim(), _written, _multiple));
                        }
                      : null),
            ),
          ]),
        ),
      );
}
