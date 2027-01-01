import 'package:flutter/material.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/chat_links.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../services/chat_attachments.dart';
import '../services/chat_media.dart';
import '../services/chat_pages.dart';
import '../services/gif_search.dart';
import 'chat_attachment_tiles.dart';
import 'chat_dates.dart';
import 'chat_video.dart';
import 'message_text.dart';

/// Asks one chat or group for its newest messages that carry a file
/// ([media]), or a link in their words, from before [before].
typedef SharedLoader = Future<List<ChatRow>> Function(
    {required bool media, String? before});

/// The photos and videos of a chat, and its files and links.
Future<void> showChatShared(BuildContext context, SharedLoader load) =>
    Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(builder: (_) => ChatSharedPage(load: load)));

class ChatSharedPage extends StatefulWidget {
  final SharedLoader load;
  const ChatSharedPage({super.key, required this.load});

  /// What one look brings.
  static const size = 90;

  @override
  State<ChatSharedPage> createState() => _ChatSharedPageState();
}

/// One of the two questions, and what came so far.
class _Found {
  final bool media;
  final rows = <ChatRow>[];
  bool more = true, loading = false, failed = false;
  _Found(this.media);
}

class _ChatSharedPageState extends State<ChatSharedPage> {
  final _media = _Found(true), _links = _Found(false);

  @override
  void initState() {
    super.initState();
    _load(_media);
    _load(_links);
  }

  Future<void> _load(_Found found) async {
    if (found.loading || !found.more) return;
    setState(() {
      found.loading = true;
      found.failed = false;
    });
    try {
      final page = await widget.load(
          media: found.media,
          before: found.rows.lastOrNull?['created_at'] as String?);
      if (!mounted) return;
      found.rows.addAll(page);
      found.more = page.length >= ChatSharedPage.size;
    } catch (_) {
      found.failed = true;
    }
    if (mounted) setState(() => found.loading = false);
  }

  static ChatMediaKind _kind(ChatRow row) =>
      chatMediaKind(row['media_path'] as String);

  Widget _state(List<_Found> of, Widget Function() shown, bool empty,
      String nothing, IconData icon) {
    if (!empty) return shown();
    if (of.any((f) => f.failed)) {
      return EmptyState(
          icon: Icons.wifi_off_rounded,
          title: tr('Ачаалж чадсангүй'),
          action: TextButton(
              onPressed: () => of.where((f) => f.failed).forEach(_load),
              child: Text(tr('Дахин оролдох'))));
    }
    if (of.any((f) => f.loading)) {
      return const Center(child: OwlLoading(size: 40));
    }
    return EmptyState(icon: icon, title: nothing);
  }

  /// Asks for more when the end of a list comes near.
  Widget _watched(List<_Found> of, Widget list) =>
      NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n.metrics.extentAfter < 600 && !of.any((f) => f.failed)) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) of.forEach(_load);
              });
            }
            return false;
          },
          child: list);

  Widget _pictures() {
    final rows = [
      for (final row in _media.rows)
        if (_kind(row) case ChatMediaKind.photo || ChatMediaKind.video) row
    ];
    return _state(
        [_media],
        () => _watched(
            [_media],
            GridView.builder(
                padding: EdgeInsets.fromLTRB(
                    2, 2, 2, 2 + MediaQuery.paddingOf(context).bottom),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 140,
                    mainAxisSpacing: 2,
                    crossAxisSpacing: 2),
                itemCount: rows.length,
                itemBuilder: (_, i) {
                  final url = chatMediaUrl(rows[i]['media_path'] as String);
                  return _kind(rows[i]) == ChatMediaKind.video
                      ? FittedBox(
                          fit: BoxFit.cover,
                          clipBehavior: Clip.hardEdge,
                          child: ChatVideoTile(
                              videoUrl: url,
                              maxWidth: 240,
                              onTap: () => showChatVideo(context, url,
                                  onSave: savesMedia
                                      ? () => saveChatMedia(context, url)
                                      : null)))
                      : Semantics(
                          button: true,
                          image: true,
                          label: tr('Зураг томруулж харах'),
                          child: GestureDetector(
                              onTap: () => showChatPhoto(context, url),
                              child: AuthorizedImage(
                                  imageUrl: url,
                                  fit: BoxFit.cover,
                                  memCacheWidth: 420,
                                  errorWidget: (_, __, ___) => ColoredBox(
                                      color: AppColors.bgSurface,
                                      child: Icon(Icons.broken_image_outlined,
                                          color: AppColors.textTertiary)))));
                })),
        rows.isEmpty,
        tr('Зураг, бичлэг алга'),
        Icons.photo_library_outlined);
  }

  Widget _filesAndLinks() {
    final rows = [
      for (final row in _media.rows)
        if (_kind(row) == ChatMediaKind.file) row,
      for (final row in _links.rows)
        if (findLinks(row['body'] as String? ?? '').isNotEmpty &&
            gifIn(row['body'] as String) == null)
          row,
    ]..sort((a, b) => ChatPages.at(b).compareTo(ChatPages.at(a)));
    return _state(
        [_media, _links],
        () => _watched(
            [_media, _links],
            ListView.builder(
                itemCount: rows.length,
                itemBuilder: (context, i) {
                  final row = rows[i];
                  final body = row['body'] as String? ?? '';
                  final path = row['media_path'] as String? ?? '';
                  final day = Text(chatDayLabelOf(row['created_at'] as String?),
                      style: AppTextStyles.caption);
                  if (path.isNotEmpty) {
                    return Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.page,
                            vertical: AppSpacing.x2),
                        child: Row(children: [
                          Expanded(
                              child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: FileMessageTile(
                                      url: chatMediaUrl(path),
                                      name: fileNameIn(body, path),
                                      isMe: false,
                                      decoration: const BoxDecoration(),
                                      maxWidth: double.infinity))),
                          day,
                        ]));
                  }
                  return ListTile(
                      leading: Icon(Icons.link_rounded,
                          color: AppColors.textSecondary),
                      title: Text(findLinks(body).first.text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodyMd
                              .copyWith(color: AppColors.accentText)),
                      trailing: day,
                      onTap: linkTap(context, body));
                })),
        rows.isEmpty,
        tr('Файл, холбоос алга'),
        Icons.folder_open_rounded);
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 2,
        child: Scaffold(
          backgroundColor: AppColors.bgBase,
          body: SafeArea(
              bottom: false,
              child: Column(children: [
                Padding(
                    padding: const EdgeInsets.fromLTRB(AppSpacing.x3,
                        AppSpacing.x2, AppSpacing.page, AppSpacing.x2),
                    child: Row(children: [
                      GlassIconButton(
                          icon: AppIcons.back,
                          iconSize: 24,
                          tooltip: tr('Буцах'),
                          onTap: () => Navigator.pop(context)),
                      const SizedBox(width: AppSpacing.x2),
                      Expanded(
                          child: Text(tr('Хуваалцсан зүйлс'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.h2)),
                    ])),
                TabBar(tabs: [
                  for (final name in [tr('Зураг, бичлэг'), tr('Файл, холбоос')])
                    // Whole also with large text.
                    Tab(
                        child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(name, softWrap: false))),
                ]),
                Expanded(
                    child:
                        TabBarView(children: [_pictures(), _filesAndLinks()])),
              ])),
        ),
      );
}
