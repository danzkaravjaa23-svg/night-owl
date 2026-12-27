import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

/// What a person did with a short video. When several were done, the later in
/// this list counts. [weight] says how much it tells about its author.
enum ReelMark {
  skipped(-1), // left within three seconds
  part(0),
  through(1.5),
  shared(3), // opened the ways to share it
  refused(-4); // "Сонирхолгүй"

  const ReelMark(this.weight);
  final double weight;
}

typedef ReelWatch = ({String author, ReelMark mark, DateTime at});

/// Which short videos were watched, and how. It never leaves the phone.
/// shortcut: the newest 300, on this phone; a table once the videos are too
/// many for the phone to choose from (see [rankReels]).
abstract final class ReelHistory {
  static String _key(String userId) => 'reel_history.$userId';

  static Future<Map<String, ReelWatch>> of(String userId) async =>
      _read(await SharedPreferences.getInstance(), userId);

  static Map<String, ReelWatch> _read(SharedPreferences prefs, String userId) =>
      (jsonDecode(prefs.getString(_key(userId)) ?? '{}') as Map)
          .map((id, w) => MapEntry(id as String, (
                author: w['a'] as String,
                mark: ReelMark.values.byName(w['m'] as String),
                at: DateTime.fromMillisecondsSinceEpoch(w['t'] as int),
              )));

  static Future<void> add(
      String userId, String reelId, String author, ReelMark mark) async {
    final prefs = await SharedPreferences.getInstance();
    // No wait from here to the write: two marks at once must both stay.
    final all = _read(prefs, userId);
    final before = all.remove(reelId)?.mark ?? mark;
    all[reelId] = (
      author: author,
      mark: before.index > mark.index ? before : mark,
      at: DateTime.now(),
    );
    await _write(prefs, userId, all);
  }

  static Future<void> remove(String userId, String reelId) async {
    final prefs = await SharedPreferences.getInstance();
    await _write(prefs, userId, _read(prefs, userId)..remove(reelId));
  }

  static Future<void> _write(
          SharedPreferences prefs, String userId, Map<String, ReelWatch> all) =>
      prefs.setString(
          _key(userId),
          jsonEncode({
            // The newest are last.
            for (final e in all.entries.skip(math.max(0, all.length - 300)))
              e.key: {
                'a': e.value.author,
                'm': e.value.mark.name,
                't': e.value.at.millisecondsSinceEpoch,
              }
          }));
}

/// What a person's own likes, saves, comments, follows and interests say.
class ReelTaste {
  final Map<String, double> authors, places;
  final Set<String> following, muted, interests;
  const ReelTaste(
      {this.authors = const {},
      this.places = const {},
      this.following = const {},
      this.muted = const {},
      this.interests = const {}});

  /// One row of `profiles` with everything of [columns] in it.
  factory ReelTaste.fromJson(Map<String, dynamic> row) {
    final authors = <String, double>{}, places = <String, double>{};
    void count(String table, double weight) {
      for (final done in row[table] as List? ?? const []) {
        final post = done['posts'] as Map?;
        if (post == null) continue; // a post I may not see any more
        for (final (map, key) in [
          (authors, post['user_id']),
          (places, post['venue_ref'])
        ]) {
          if (key is String) map[key] = (map[key] ?? 0) + weight;
        }
      }
    }

    count('likes', 1);
    count('comments', 2);
    count('saved_posts', 2);
    return ReelTaste(authors: authors, places: places, following: {
      for (final f in row['follows'] as List? ?? const [])
        f['following_id'] as String
    }, muted: {
      for (final m in row['user_mutes'] as List? ?? const [])
        if (m['mute_posts'] == true) m['muted_id'] as String
    }, interests: {
      ...?(row['interests'] as List?)?.whereType<String>()
    });
  }

  static const columns = 'interests, likes(posts(user_id, venue_ref)), '
      'comments!user_id(posts(user_id, venue_ref)), '
      'saved_posts(posts(user_id, venue_ref)), '
      'follows!follower_id(following_id), '
      'user_mutes!user_id(muted_id, mute_posts)';
}

/// The order of "Танд", after what Instagram says of its own
/// (about.instagram.com, "Instagram Ranking Explained"): what I do, what I had
/// to do with the author, the video, the author. New videos come first, best
/// first and never two of one person in a row when it can be helped; then the
/// ones already watched, the longest ago first; then my own.
/// shortcut: it chooses among what the phone was given (the newest 100); on
/// the server, with how long everybody watched, once there are many more.
List<Map<String, dynamic>> rankReels(List<Map<String, dynamic>> reels,
    {required String me,
    ReelTaste taste = const ReelTaste(),
    Map<String, ReelWatch> watched = const {},
    required DateTime now}) {
  final marks = <String, double>{};
  for (final w in watched.values) {
    marks[w.author] = (marks[w.author] ?? 0) + w.mark.weight;
  }
  // -1..1: every next like of the same person tells less than the one before.
  double much(double n) => n < 0 ? math.max(n, -4) / 4 : n / (n + 3);
  DateTime? posted(Map<String, dynamic> r) =>
      DateTime.tryParse('${r['created_at']}');
  double liked(Map<String, dynamic> r) => math.log(1 +
      (r['likes_count'] as int? ?? 0) +
      2 * (r['comments_count'] as int? ?? 0));
  final most = reels.map(liked).fold(1.0, math.max);

  double score(Map<String, dynamic> r) {
    final author = r['user_id'] as String;
    final about = (r['profiles'] as Map?)?['interests'] as List? ?? const [];
    final at = posted(r);
    return 2 * much((taste.authors[author] ?? 0) + (marks[author] ?? 0)) +
        (taste.following.contains(author) ? .7 : 0) +
        .5 * much(taste.places[r['venue_ref']] ?? 0) +
        .2 * math.min(2, about.where(taste.interests.contains).length) +
        liked(r) / most +
        // Half as much with every week.
        (at == null ? 0 : math.pow(.5, now.difference(at).inHours / 168));
  }

  final posts = <Map<String, dynamic>>[], mine = <Map<String, dynamic>>[];
  final fresh = <(double, Map<String, dynamic>)>[];
  final seen = <(DateTime, Map<String, dynamic>)>[];
  for (final r in reels) {
    if (r['user_id'] == me) {
      // Just posted: it opens with it, as its author expects.
      final at = posted(r);
      at != null && now.difference(at).inMinutes < 60
          ? posts.add(r)
          : mine.add(r);
    } else if (taste.muted.contains(r['user_id'])) {
      continue;
    } else if (watched[r['id']] case final w?) {
      seen.add((w.at, r));
    } else {
      fresh.add((score(r), r));
    }
  }
  fresh.sort((a, b) => b.$1.compareTo(a.$1));
  seen.sort((a, b) => a.$1.compareTo(b.$1));
  final rest = [for (final (_, r) in fresh) r];
  while (rest.isNotEmpty) {
    final other = posts.isEmpty
        ? 0
        : rest.indexWhere((r) => r['user_id'] != posts.last['user_id']);
    posts.add(rest.removeAt(math.max(0, other)));
  }
  return [...posts, for (final (_, r) in seen) r, ...mine];
}
