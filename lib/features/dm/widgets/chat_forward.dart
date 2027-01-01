import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/share/share_chats.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/owl_loading.dart';
import '../services/chat_media.dart';
import 'group_avatar.dart';
import 'search_field.dart';

/// Whether [message] can go to another chat: words, a photo, a video, a voice
/// message, a file or a place. A poll belongs to its group.
bool canForward(Map<String, dynamic> message) =>
    message['unsent_at'] == null &&
    message['poll_id'] == null &&
    ((message['body'] as String? ?? '').trim().isNotEmpty ||
        (message['media_path'] as String? ?? '').isNotEmpty);

/// Sends [message] on to chats and groups picked in a sheet, one tap each.
Future<void> showForwardSheet(
        BuildContext context, Map<String, dynamic> message) =>
    showAppSheet<void>(
        context: context, builder: (_) => ForwardSheet(message: message));

class ForwardSheet extends ConsumerStatefulWidget {
  final Map<String, dynamic> message;
  const ForwardSheet({super.key, required this.message});
  @override
  ConsumerState<ForwardSheet> createState() => _ForwardSheetState();
}

class _ForwardSheetState extends ConsumerState<ForwardSheet> {
  final _search = TextEditingController();
  late final Future<List<ShareChat>> _chats =
      ref.read(shareChatsProvider).recent();

  /// null while it is on its way, then whether it was sent.
  final _sent = <String, bool?>{};

  /// One may have arrived: it is not offered again, and that is said.
  bool _unsure = false;

  /// My own copy of the file, made once for all chats: the server lets a
  /// message carry only a file of its sender.
  Future<String>? _copy;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _send(ShareChat chat) async {
    if (_sent.containsKey(chat.id) && _sent[chat.id] != false) return;
    setState(() => _sent[chat.id] = null);
    var ok = false;
    final from = widget.message['media_path'] as String? ?? '';
    String? path;
    try {
      if (from.isNotEmpty) {
        try {
          path = await (_copy ??= ChatMediaPicker.instance
              .copy(from, SupabaseService.currentUser!.id));
        } catch (_) {
          _copy = null; // The next tap tries again.
          rethrow;
        }
      }
      await ref.read(shareChatsProvider).send(
          chat, (widget.message['body'] as String? ?? '').trim(),
          mediaPath: path);
      ok = true;
    } on TimeoutException {
      // The copy alone was late, or the message itself: then not twice.
      ok = from.isEmpty || path != null;
      _unsure = ok;
    } catch (_) {
      // The button says so, and can be tapped again.
    }
    if (mounted) setState(() => _sent[chat.id] = ok);
  }

  Widget _button(ShareChat chat) {
    if (!_sent.containsKey(chat.id)) {
      return FilledButton.tonal(
          key: ValueKey('forward-${chat.id}'),
          style: FilledButton.styleFrom(
              minimumSize: const Size(0, 36),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x4)),
          onPressed: () => _send(chat),
          child: Text(tr('Илгээх')));
    }
    return switch (_sent[chat.id]) {
      null => const Padding(
          padding: EdgeInsets.symmetric(horizontal: AppSpacing.x6),
          child: SizedBox.square(
              dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))),
      true => Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x4),
          child: Text(tr('Илгээсэн'),
              style: AppTextStyles.labelMd
                  .copyWith(color: AppColors.textSecondary))),
      false => TextButton(
          key: ValueKey('forward-${chat.id}'),
          onPressed: () => _send(chat),
          child: Text(tr('Дахин оролдох'),
              style: TextStyle(color: AppColors.danger))),
    };
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * .7,
          child: Column(children: [
            AppSheetHeader(title: tr('Дамжуулах'), showClose: true),
            Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: AppSpacing.page),
                child: SearchField(
                    controller: _search,
                    hint: tr('Нэрээр хайх...'),
                    onChanged: (_) => setState(() {}))),
            if (_unsure)
              Padding(
                  padding: const EdgeInsets.fromLTRB(
                      AppSpacing.page, AppSpacing.x3, AppSpacing.page, 0),
                  child: Text(MaybeSent.text,
                      style: AppTextStyles.bodySm
                          .copyWith(color: AppColors.danger))),
            Expanded(
              child: FutureBuilder<List<ShareChat>>(
                  future: _chats,
                  builder: (_, loaded) {
                    final chats = loaded.data;
                    if (chats == null) {
                      return const Center(child: OwlLoading(size: 40));
                    }
                    final words = _search.text.trim().toLowerCase();
                    final shown = [
                      for (final chat in chats)
                        if (chat.name.toLowerCase().contains(words)) chat
                    ];
                    if (shown.isEmpty) {
                      return Center(
                          child: Text(
                              words.isEmpty
                                  ? tr('Одоогоор чат алга')
                                  : tr('Илэрц олдсонгүй'),
                              style: AppTextStyles.bodyMd
                                  .copyWith(color: AppColors.textSecondary)));
                    }
                    return ListView(
                        padding: EdgeInsets.only(
                            top: AppSpacing.x3,
                            bottom: MediaQuery.paddingOf(context).bottom),
                        children: [
                          for (final chat in shown)
                            ListTile(
                                contentPadding: AppSpacing.pageH,
                                leading: chat.isGroup
                                    ? GroupAvatar(
                                        photo: chat.avatarUrl, size: 42)
                                    : AppAvatar(
                                        imageUrl: chat.avatarUrl,
                                        initial: chat.name.isEmpty
                                            ? '?'
                                            : chat.name[0].toUpperCase(),
                                        size: 42),
                                title: Text(chat.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyles.labelLg),
                                trailing: _button(chat)),
                        ]);
                  }),
            ),
          ]),
        ),
      );
}
