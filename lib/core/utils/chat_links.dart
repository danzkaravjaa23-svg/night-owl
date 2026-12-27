import 'package:url_launcher/url_launcher.dart';

import '../constants/app_constants.dart';

/// A web link found inside a message: [text] spans `start..end` of the
/// message, and [uri] is what opens (https is added to a bare `site.mn`).
class TextLink {
  final int start, end;
  final String text;
  final Uri uri;
  const TextLink(this.start, this.end, this.text, this.uri);
}

// Full links (http, https, www.) or a bare domain with a common ending.
// Not inside an e-mail address or another word.
final _link = RegExp(
    r'(?<![@\w.\-/])('
    r'(?:https?://|www\.)[^\s<>"]+'
    r'|[a-z0-9](?:[a-z0-9\-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9\-]*[a-z0-9])?)*'
    r'\.(?:com|net|org|mn|io|app|me|co|dev|gg|tv|info|biz|ly|link|site|online|shop|store)'
    r'(?![\w\-@])(?:[/?#][^\s<>"]*)?'
    r')',
    caseSensitive: false);

// Sentence punctuation right after a link is not part of it.
final _trailing = RegExp(r'''[.,!?:;'"»”’…]+$''');

/// The http(s) links in [text], in order.
List<TextLink> findLinks(String text) {
  if (text.isEmpty) return const [];
  final links = <TextLink>[];
  for (final m in _link.allMatches(text)) {
    var raw = m.group(1)!;
    raw = raw.replaceFirst(_trailing, '');
    // "(see example.com)": drop a closing bracket the link did not open.
    while (raw.endsWith(')') &&
        ')'.allMatches(raw).length > '('.allMatches(raw).length) {
      raw = raw.substring(0, raw.length - 1).replaceFirst(_trailing, '');
    }
    if (raw.isEmpty) continue;
    final withScheme = RegExp(r'^https?://', caseSensitive: false).hasMatch(raw)
        ? raw
        : 'https://$raw';
    final uri = Uri.tryParse(withScheme);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty ||
        !uri.host.contains('.')) {
      continue;
    }
    links.add(TextLink(m.start, m.start + raw.length, raw, uri));
  }
  return links;
}

/// Night Owl's own pages open inside the app: a link to a profile, post or
/// place on the app's web address gives that page's route, anything else
/// null (it opens in the browser or the site's own app).
String? appRouteForLink(Uri uri,
    {String publicAppUrl = AppConstants.publicAppUrl}) {
  final home = Uri.tryParse(publicAppUrl);
  if (home == null || uri.host.toLowerCase() != home.host.toLowerCase()) {
    return null;
  }
  final route = uri.fragment;
  return RegExp(r'^/(creator|post|place)/[^/?#\s]+$').hasMatch(route) &&
          readablePath(route)
      ? route
      : null;
}

/// Not "/post/%FF": no page has such an id, and the router throws on it.
bool readablePath(String path) {
  try {
    Uri.decodeComponent(path);
    return true;
  } catch (_) {
    return false;
  }
}

/// Opens a link outside Night Owl: the site's own app when it has one
/// (Instagram, YouTube...), otherwise the browser. Tests replace it.
Future<bool> Function(Uri uri) openExternalLink =
    (uri) => launchUrl(uri, mode: LaunchMode.externalApplication);
