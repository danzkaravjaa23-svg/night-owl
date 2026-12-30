import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/chat_links.dart';
import '../../../core/widgets/app_sheet.dart';
import '../services/chat_attachments.dart';
import '../services/chat_media.dart';
import '../services/gif_search.dart';
import '../../profile/utils/app_links.dart' show sharedWords;
import 'shared_card.dart';
import '../../../core/l10n/tr.dart';

/// Tapping a message with a link opens it (several links: pick one).
VoidCallback? linkTap(BuildContext context, String text) {
  final links = findLinks(text);
  if (links.isEmpty || gifIn(text) != null) return null;
  return () => _openLinks(context, links);
}

void _openLinks(BuildContext context, List<TextLink> links) {
  if (links.length == 1) {
    _openLink(context, links.first.uri);
    return;
  }
  showAppSheet<void>(
    context: context,
    builder: (sheetCtx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
      AppSheetHeader(title: tr('Холбоос нээх')),
      for (final link in links)
        ListTile(
            leading: Icon(Icons.link_rounded, color: AppColors.textSecondary),
            title: Text(link.text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textPrimary)),
            onTap: () {
              Navigator.pop(sheetCtx);
              _openLink(context, link.uri);
            }),
    ])),
  );
}

/// Night Owl's own profile, post and place links open in the app; any
/// other link opens in the site's app or the browser.
Future<void> _openLink(BuildContext context, Uri uri) async {
  final route = appRouteForLink(uri);
  if (route != null) {
    context.push(route);
    return;
  }
  var opened = false;
  try {
    opened = await openExternalLink(uri);
  } catch (_) {}
  if (opened || !context.mounted) return;
  ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(tr('Холбоосыг нээж чадсангүй'))));
}

/// [body] as it is shown: what the app itself wrote in it ("📷 Зураг", a voice
/// message, a shared post, a point on the map) in the language of the reader.
/// It is sent and kept in Mongolian, whatever the language of the sender.
String shownBody(String body) {
  if (body == chatPhotoLabel ||
      body == chatVideoLabel ||
      body == unsentLabel) {
    return tr(body);
  }
  if (gifIn(body) != null) return 'GIF';
  const voice = '🎤 Дуут мессеж · ';
  if (body.startsWith(voice)) {
    return tr('$voice{0}', [body.substring(voice.length)]);
  }
  // The card in the chat shows what it is; nobody reads its link.
  for (final said in sharedWords) {
    if (!body.startsWith('$said: ') || sharedIn(body) == null) continue;
    final link = findLinks(body).single;
    final typed = (body.substring(said.length + 2, link.start) +
            body.substring(link.end))
        .trim();
    return typed.isEmpty ? tr(said) : '${tr(said)}: $typed';
  }
  const point = '📍 Байршил\n';
  return body.startsWith(point)
      ? '📍 ${tr('Байршил')}\n${body.substring(point.length)}'
      : body;
}

/// The words of a message that can be copied. Empty when its text only says
/// what was sent ("📷 Зураг", a voice message, a file).
String messageWords(Map<String, dynamic> message) {
  final body = (message['body'] as String? ?? '').trim();
  final path = message['media_path'] as String? ?? '';
  if (path.isEmpty) return gifIn(body) == null ? body : '';
  final kind = chatMediaKind(path);
  return kind == ChatMediaKind.voice ||
          kind == ChatMediaKind.file ||
          body == chatPhotoLabel ||
          body == chatVideoLabel
      ? ''
      : body;
}

Future<void> copyMessageWords(BuildContext context, String words) async {
  await Clipboard.setData(ClipboardData(text: words));
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(tr('Хуулагдлаа')), duration: const Duration(seconds: 2)));
}

/// The message text with its links underlined (the whole bubble is the tap
/// target, see [linkTap]).
class MessageText extends StatelessWidget {
  final String text;
  final bool isMe;
  const MessageText(this.text, {super.key, required this.isMe});

  static final _names = RegExp(r'(?<![\w.@])@[a-zA-Z0-9_.]{2,}');

  @override
  Widget build(BuildContext context) {
    // A shared page whose card did not come keeps its link.
    final text = onlyShares(this.text) ? this.text : shownBody(this.text);
    final style = AppTextStyles.bodyMd
        .copyWith(color: isMe ? Colors.white : AppColors.textPrimary);
    final links = findLinks(text);
    if (links.isEmpty && !text.contains('@')) return Text(text, style: style);
    final linkStyle = TextStyle(
        color: isMe ? style.color : AppColors.accentText,
        fontWeight: FontWeight.w600,
        decoration: TextDecoration.underline,
        decorationColor: isMe ? style.color : AppColors.accentText);
    final spans = <InlineSpan>[];
    // A name written with @ stands out from the words around it.
    void words(String part) {
      var from = 0;
      for (final name in _names.allMatches(part)) {
        spans
          ..add(TextSpan(text: part.substring(from, name.start)))
          ..add(TextSpan(
              text: name[0],
              style: TextStyle(
                  color: isMe ? style.color : AppColors.accentText,
                  fontWeight: FontWeight.w700)));
        from = name.end;
      }
      if (from < part.length) spans.add(TextSpan(text: part.substring(from)));
    }

    var at = 0;
    for (final link in links) {
      if (link.start > at) {
        words(text.substring(at, link.start));
      }
      spans.add(TextSpan(text: link.text, style: linkStyle));
      at = link.end;
    }
    if (at < text.length) words(text.substring(at));
    return Text.rich(TextSpan(style: style, children: spans));
  }
}
