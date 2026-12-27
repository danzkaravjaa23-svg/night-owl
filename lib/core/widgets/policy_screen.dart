import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../l10n/tr.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';
import '../utils/chat_links.dart' show openExternalLink;
import 'app_header.dart';
import 'app_motion.dart';
import 'policy_links.dart';

/// A heading ('h1', 'h2'), a paragraph ('p') or a row of a list ('li', with
/// its [mark]). Its [text] may have strong, a and code in it.
typedef PolicyLine = ({String tag, String mark, String text});

/// The lines of a page of the site (web/*.html), in their order. The pages
/// are simple on purpose: test/policy_links_test.dart reads them all and
/// fails on a tag that would be lost here.
List<PolicyLine> readPolicy(String html) {
  final lines = <PolicyLine>[];
  int? row; // the last one of a numbered list
  final article = html.substring(
      html.indexOf('<article>'), html.indexOf('</article>'));
  for (final m in RegExp(r'<(ul|ol)>|<(h1|h2|p|li)>(.*?)</\2>', dotAll: true)
      .allMatches(article)) {
    if (m[1] != null) {
      row = m[1] == 'ol' ? 0 : null;
      continue;
    }
    if (m[2] == 'li' && row != null) row++;
    lines.add((
      tag: m[2]!,
      mark: row == null ? '•' : '$row.',
      text: m[3]!.replaceAll(RegExp(r'\s+'), ' ').trim()
    ));
  }
  return lines;
}

/// The terms, the privacy policy and the other pages of the site, read inside
/// the app and in its own look. The files of the site are packed with the app,
/// so the words are the same; a change reaches the app with its next build.
class PolicyScreen extends StatefulWidget {
  final AppPolicy policy;

  /// Opens at the English part, where there is one.
  final bool english;
  const PolicyScreen(this.policy, {super.key, this.english = false});

  @override
  State<PolicyScreen> createState() => _PolicyScreenState();
}

class _PolicyScreenState extends State<PolicyScreen> {
  final _english = GlobalKey();
  final _taps = <String, TapGestureRecognizer>{};
  List<PolicyLine> _lines = const [];

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void dispose() {
    for (final tap in _taps.values) {
      tap.dispose();
    }
    super.dispose();
  }

  Future<void> _read() async {
    final html = await rootBundle.loadString('web/${widget.policy.file}',
        cache: false);
    if (!mounted) return;
    setState(() => _lines = readPolicy(html));
    if (widget.english || appLanguage == 'en') {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _toEnglish(Duration.zero));
    }
  }

  void _toEnglish(Duration duration) {
    final place = _english.currentContext;
    if (place != null) Scrollable.ensureVisible(place, duration: duration);
  }

  Future<void> _open(String link) async {
    if (link == '#en') {
      return _toEnglish(AppMotion.duration(context, AppMotion.enter));
    }
    for (final page in AppPolicy.values) {
      if (link.startsWith(page.file)) {
        return openAppPolicy(context, page, english: link.endsWith('#en'));
      }
    }
    // "./#/settings/delete-account": a page of the app itself.
    if (link.startsWith('./#')) {
      context.push(link.substring(3)).ignore();
      return;
    }
    var opened = false;
    try {
      opened = await openExternalLink(Uri.parse(link)); // mail, phone, a site
    } catch (_) {}
    if (opened || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Холбоосыг нээж чадсангүй'))));
  }

  static final _part = RegExp(r'<(/?)(\w+)(?: href="([^"]*)")?>|[^<]+');

  Widget _words(String text, TextStyle style) {
    final parts = <TextSpan>[];
    var strong = false;
    String? link;
    for (final m in _part.allMatches(text)) {
      switch (m[2]) {
        case 'strong':
          strong = m[1]!.isEmpty;
        case 'a':
          link = m[3];
        case null:
          final to = link;
          parts.add(TextSpan(
              text: m[0],
              recognizer: to == null
                  ? null
                  : _taps[to] ??= (TapGestureRecognizer()
                    ..onTap = () => _open(to)),
              style: to != null
                  ? TextStyle(
                      color: AppColors.accentText,
                      fontWeight: FontWeight.w600,
                      decoration: TextDecoration.underline,
                      decorationColor: AppColors.accentText)
                  : strong
                      ? TextStyle(
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w700)
                      : null));
      }
    }
    return Text.rich(TextSpan(style: style, children: parts));
  }

  Widget _line(PolicyLine line, {required bool english}) {
    final body = AppTextStyles.bodyMd
        .copyWith(color: AppColors.textSecondary, height: 1.6);
    return switch (line.tag) {
      'h1' || 'h2' => Padding(
          key: english ? _english : null,
          padding: EdgeInsets.only(
              top: line.tag == 'h1' ? AppSpacing.x4 : AppSpacing.x5,
              bottom: AppSpacing.x2),
          child: Semantics(
              header: true,
              child: _words(line.text,
                  line.tag == 'h1' ? AppTextStyles.h1 : AppTextStyles.h2))),
      'li' => Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.x2),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ConstrainedBox(
                constraints: const BoxConstraints(minWidth: AppSpacing.x5),
                child: Text('${line.mark} ', style: body)),
            Expanded(child: _words(line.text, body)),
          ])),
      _ => Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.x3),
          child: _words(line.text, body)),
    };
  }

  @override
  Widget build(BuildContext context) {
    // The second title is the one of the English part.
    final english = _lines.lastIndexWhere((line) => line.tag == 'h1');
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppHeader.title(title: tr(widget.policy.title), compact: true),
      body: SelectionArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page,
              AppSpacing.x8 + MediaQuery.paddingOf(context).bottom),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (i, line) in _lines.indexed)
                      _line(line, english: i > 0 && i == english),
                  ]),
            ),
          ),
        ),
      ),
    );
  }
}
