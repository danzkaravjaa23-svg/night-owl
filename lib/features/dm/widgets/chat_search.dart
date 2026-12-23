import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../services/chat_pages.dart';
import 'chat_dates.dart';
import 'message_text.dart';
import 'search_field.dart';

/// Looks for words in one chat or group. Gives back the message that was
/// chosen, or null.
Future<ChatRow?> showChatSearch(BuildContext context,
        {required Future<List<ChatRow>> Function(String words) search,
        required String Function(ChatRow row) nameOf}) =>
    Navigator.of(context, rootNavigator: true).push<ChatRow>(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ChatSearchPage(search: search, nameOf: nameOf)));

/// What is typed, for a `like` question: "_" and "%" are only letters here.
String likeWords(String words) =>
    '%${words.trim().replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}')}%';

class ChatSearchPage extends StatefulWidget {
  final Future<List<ChatRow>> Function(String words) search;
  final String Function(ChatRow row) nameOf;
  const ChatSearchPage({super.key, required this.search, required this.nameOf});

  @override
  State<ChatSearchPage> createState() => _ChatSearchPageState();
}

class _ChatSearchPageState extends State<ChatSearchPage> {
  final _ctrl = TextEditingController();
  Timer? _wait;
  int _asked = 0; // only the answer to the newest words counts
  String _words = '';
  List<ChatRow>? _found; // null: nothing asked, or the answer is on its way
  bool _failed = false;

  void _changed(String text) {
    final asked = ++_asked;
    _wait?.cancel();
    setState(() {
      _words = text.trim();
      _found = null;
      _failed = false;
    });
    if (_words.isEmpty) return;
    _wait = Timer(const Duration(milliseconds: 300), () => _ask(asked));
  }

  Future<void> _ask(int asked) async {
    try {
      final found = await widget.search(_words);
      if (mounted && asked == _asked) setState(() => _found = found);
    } catch (_) {
      if (mounted && asked == _asked) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  /// The words around what was found, which itself stands out.
  TextSpan _excerpt(String body) {
    final text = body.replaceAll('\n', ' ');
    final at = text.toLowerCase().indexOf(_words.toLowerCase());
    // Lower case can be longer than what was written in some alphabets.
    if (at < 0 || at + _words.length > text.length) return TextSpan(text: text);
    final from = at > 24 ? text.lastIndexOf(' ', at - 16) + 1 : 0;
    return TextSpan(children: [
      TextSpan(text: '${from > 0 ? '…' : ''}${text.substring(from, at)}'),
      TextSpan(
          text: text.substring(at, at + _words.length),
          style: TextStyle(
              color: AppColors.accentText, fontWeight: FontWeight.w700)),
      TextSpan(text: text.substring(at + _words.length)),
    ]);
  }

  Widget _body() {
    if (_words.isEmpty) {
      return EmptyState(
          icon: AppIcons.search,
          title: tr('Энэ чатаас хайх'),
          subtitle: tr('Мессеж доторх үгээр хайна.'));
    }
    if (_failed) {
      return EmptyState(
          icon: Icons.wifi_off_rounded,
          title: tr('Хайж чадсангүй'),
          action: TextButton(
              onPressed: () => _changed(_ctrl.text),
              child: Text(tr('Дахин оролдох'))));
    }
    final found = _found;
    if (found == null) return const Center(child: OwlLoading(size: 40));
    if (found.isEmpty) {
      return EmptyState(
          icon: Icons.search_off_rounded, title: tr('Илэрц олдсонгүй'));
    }
    return ListView.builder(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        itemCount: found.length,
        itemBuilder: (context, i) {
          final row = found[i];
          return ListTile(
              key: ValueKey('found-${row['id']}'),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: AppSpacing.page),
              title: Row(children: [
                Expanded(
                    child: Text(widget.nameOf(row),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.labelLg)),
                Text(chatDayLabelOf(row['created_at'] as String?),
                    style: AppTextStyles.caption),
              ]),
              subtitle: Text.rich(_excerpt(shownBody(row['body'] as String? ?? '')),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.textSecondary)),
              onTap: () => Navigator.pop(context, row));
        });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      backgroundColor: AppColors.bgBase,
      body: SafeArea(
          bottom: false,
          child: Column(children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(AppSpacing.x3, AppSpacing.x2,
                    AppSpacing.page, AppSpacing.x2),
                child: Row(children: [
                  GlassIconButton(
                      icon: AppIcons.back,
                      iconSize: 24,
                      tooltip: tr('Буцах'),
                      onTap: () => Navigator.pop(context)),
                  const SizedBox(width: AppSpacing.x2),
                  Expanded(
                      child: SearchField(
                          controller: _ctrl,
                          autofocus: true,
                          onChanged: _changed,
                          hint: tr('Чатаас хайх'))),
                ])),
            Expanded(child: _body()),
          ])));
}

/// At the top of the list while older messages can still come.
class OlderMessagesComing extends StatelessWidget {
  const OlderMessagesComing({super.key});
  @override
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.all(AppSpacing.x4),
      child: Center(
          child: SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(
                  strokeWidth: 2, semanticsLabel: tr('Өмнөх мессежүүд')))));
}
