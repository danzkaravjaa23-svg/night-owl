import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../profile/services/people_service.dart';
import '../services/hashtags.dart';
import '../../../core/l10n/tr.dart';

/// Opens what was tapped in a text: the posts of a #hashtag, or the profile
/// behind an @username. [open] replaces the plain push, for a page that has
/// something to pause first.
Future<void> openTag(BuildContext context, String tag,
    {void Function(String location)? open}) async {
  final go = open ?? (String location) => context.push(location);
  if (tag.startsWith('#')) {
    go('/tag/${Uri.encodeComponent(tag.substring(1))}');
    return;
  }
  final people = ProviderScope.containerOf(context, listen: false)
      .read(peopleServiceProvider);
  String? id;
  var failed = false;
  try {
    id = await people.idOf(tag.substring(1));
  } catch (_) {
    failed = true;
  }
  if (!context.mounted) return;
  if (id != null) {
    go('/creator/$id');
    return;
  }
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(failed
          ? tr('Профайлыг нээж чадсангүй. Дахин оролдоно уу.')
          : tr('{0} нэртэй хүн олдсонгүй.', [tag]))));
}

/// The tappable tags of one text. Whoever makes one disposes it.
class TagLinks {
  final void Function(String tag) onTap;
  TagLinks(this.onTap);

  final _recognizers = <String, TapGestureRecognizer>{};

  /// [text] with its tags in [color], each opening on a tap.
  List<InlineSpan> spans(String text, TextStyle base, {Color? color}) {
    final out = <InlineSpan>[];
    var from = 0;
    for (final match in tagPattern.allMatches(text)) {
      final tag = match[0]!;
      if (match.start > from) {
        out.add(TextSpan(text: text.substring(from, match.start)));
      }
      out.add(TextSpan(
          text: tag,
          recognizer: _recognizers.putIfAbsent(
              tag, () => TapGestureRecognizer()..onTap = () => onTap(tag)),
          style: base.copyWith(
              color: color ?? AppColors.silver, fontWeight: FontWeight.w600)));
      from = match.end;
    }
    if (from < text.length) out.add(TextSpan(text: text.substring(from)));
    return out;
  }

  void dispose() {
    for (final recognizer in _recognizers.values) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }
}

/// A caption or a comment whose #hashtags and @names can be tapped.
class TaggedText extends StatefulWidget {
  final String text;
  final TextStyle style;

  /// Before the text, for example the author's name.
  final List<InlineSpan> prefix;
  final Color? tagColor;
  final int? maxLines;
  final TextOverflow? overflow;
  final TextAlign? textAlign;
  final void Function(String location)? onOpen;
  const TaggedText(this.text,
      {super.key,
      required this.style,
      this.prefix = const [],
      this.tagColor,
      this.maxLines,
      this.overflow,
      this.textAlign,
      this.onOpen});

  @override
  State<TaggedText> createState() => _TaggedTextState();
}

class _TaggedTextState extends State<TaggedText> {
  late final _links =
      TagLinks((tag) => openTag(context, tag, open: widget.onOpen));

  @override
  void dispose() {
    _links.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text.rich(
      TextSpan(style: widget.style, children: [
        ...widget.prefix,
        ..._links.spans(widget.text, widget.style, color: widget.tagColor),
      ]),
      textAlign: widget.textAlign,
      maxLines: widget.maxLines,
      overflow: widget.overflow);
}
