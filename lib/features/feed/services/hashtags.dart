import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../profile/services/people_service.dart' show escapeLike;

/// `#hashtag` (any alphabet) or `@username` inside a caption or a comment.
/// Not inside a word, so an e-mail address is no mention; a username may
/// have dots in it but does not end with one.
final tagPattern = RegExp(
    r'(?<![\p{L}\p{N}_])(?:#[\p{L}\p{N}_]+|@[\p{L}\p{N}_](?:[\p{L}\p{N}_.]*[\p{L}\p{N}_])?)',
    unicode: true);

/// The hashtags of [text] without '#', in lower case, each once.
List<String> hashtagsIn(String text) => {
      for (final match in tagPattern.allMatches(text))
        if (match[0]!.startsWith('#')) match[0]!.substring(1).toLowerCase()
    }.toList();

/// The people named with an @ in [text], without the '@', each once.
List<String> mentionsIn(String text) => {
      for (final match in tagPattern.allMatches(text))
        if (match[0]!.startsWith('@')) match[0]!.substring(1).toLowerCase()
    }.toList();

/// The #tag or @name being typed at the cursor, or null.
({int start, bool mention, String query})? tagBeingTyped(
    TextEditingValue value) {
  final caret = value.selection;
  if (!caret.isValid || !caret.isCollapsed) return null;
  final before = value.text.substring(0, caret.baseOffset);
  final match =
      RegExp(r'(?:^|[^\p{L}\p{N}_])([#@][\p{L}\p{N}_.]*)$', unicode: true)
          .firstMatch(before);
  if (match == null) return null;
  final tag = match[1]!;
  final mention = tag.startsWith('@');
  if (!mention && tag.contains('.')) return null;
  return (
    start: before.length - tag.length,
    mention: mention,
    query: tag.substring(1)
  );
}

/// [value] with the tag being typed replaced by [tag] and a space after it.
TextEditingValue completeTag(TextEditingValue value, String tag) {
  final typed = tagBeingTyped(value);
  if (typed == null) return value;
  final rest = value.text.substring(value.selection.baseOffset);
  final head = '${value.text.substring(0, typed.start)}$tag ';
  return TextEditingValue(
      text: '$head${rest.trimLeft()}',
      selection: TextSelection.collapsed(offset: head.length));
}

typedef TagCount = ({String tag, int posts});

/// Counts the hashtags of [captions]: most used first, then by name.
List<TagCount> countHashtags(Iterable<String> captions) {
  final counts = <String, int>{};
  for (final caption in captions) {
    for (final tag in hashtagsIn(caption)) {
      counts[tag] = (counts[tag] ?? 0) + 1;
    }
  }
  return [
    for (final entry in counts.entries) (tag: entry.key, posts: entry.value)
  ]..sort((a, b) =>
      a.posts == b.posts ? a.tag.compareTo(b.tag) : b.posts - a.posts);
}

/// Hashtags live in the captions themselves; nothing else is stored.
class HashtagService {
  HashtagService();
  static const _timeout = Duration(seconds: 12);
  static const pageSize = 60;

  Future<List<TagCount>>? _recent;
  DateTime? _recentAt;

  /// The hashtags of recent posts that start with [prefix].
  Future<List<TagCount>> popular({String prefix = '', int limit = 12}) async {
    final now = DateTime.now();
    final at = _recentAt;
    if (_recent == null ||
        at == null ||
        now.difference(at) > const Duration(minutes: 2)) {
      _recentAt = now;
      _recent = _load();
    }
    final List<TagCount> all;
    try {
      all = await _recent!;
    } catch (_) {
      _recent = null; // asked again next time
      rethrow;
    }
    final start = prefix.toLowerCase();
    return all
        .where((entry) => entry.tag.startsWith(start))
        .take(limit)
        .toList();
  }

  Future<List<TagCount>> _load() async {
    final rows = await SupabaseService.client
        .from('posts')
        .select('caption')
        .ilike('caption', '%#%')
        .order('created_at', ascending: false)
        .limit(300)
        .timeout(_timeout);
    return countHashtags([
      for (final row in rows as List) row['caption'] as String? ?? '',
    ]);
  }

  /// Posts with #[tag], newest first; [before] continues an earlier page.
  Future<({List<Map<String, dynamic>> posts, String? next})> posts(String tag,
      {String? before}) async {
    var query = SupabaseService.client
        .from('posts')
        .select('id, media_url, likes_count, caption, created_at')
        .ilike('caption', '%#${escapeLike(tag)}%');
    if (before != null) query = query.lt('created_at', before);
    final rows = ((await query
            .order('created_at', ascending: false)
            .limit(pageSize)
            .timeout(_timeout)) as List)
        .cast<Map<String, dynamic>>();
    final wanted = tag.toLowerCase();
    return (
      // '#party' also finds '#partytime' in the database; here it does not.
      posts: [
        for (final row in rows)
          if (hashtagsIn(row['caption'] as String? ?? '').contains(wanted)) row
      ],
      next: rows.length < pageSize ? null : rows.last['created_at'] as String?
    );
  }
}

/// One per account: what it counted depends on the posts they may see.
final hashtagServiceProvider = Provider<HashtagService>((ref) {
  ref.watch(sessionUserIdProvider);
  return HashtagService();
});
