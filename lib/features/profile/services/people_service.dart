import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../../../models/user_profile.dart';
import 'block_report_service.dart';
import '../../../core/l10n/tr.dart';

/// A row of `profiles`: id, username, full_name, avatar_url, is_verified.
typedef PersonRow = Map<String, dynamic>;

/// Someone the person may want to follow, and why.
class SuggestedPerson {
  final PersonRow profile;

  /// Follows me already.
  final bool followsMe;

  /// How many of the people I follow also follow them.
  final int shared;
  const SuggestedPerson(this.profile,
      {this.followsMe = false, this.shared = 0});

  String get id => profile['id'] as String;
  String get username =>
      (profile['username'] as String? ?? '').replaceAll('@', '');

  String get shownName =>
      UserProfile.nameToShow(username, profile['full_name'] as String?);

  String get reason => followsMe
      ? tr('Таныг дагадаг')
      : shared > 0
          ? tr('{0} нийтлэг', [shared])
          : tr('Night Owl-д шинэ');
}

/// Orders the people to suggest: first the ones who follow me, then the ones
/// most of my people follow, then [others] in the order given. [skip] (me,
/// the ones I follow or asked to, the ones I blocked) never appears.
List<({String id, bool followsMe, int shared})> rankSuggestions({
  required Iterable<String> followers,
  required Iterable<String> followedByMine,
  required Iterable<String> others,
  required Set<String> skip,
  int limit = 12,
}) {
  final shared = <String, int>{};
  for (final id in followedByMine) {
    shared[id] = (shared[id] ?? 0) + 1;
  }
  final mine = followers.toSet();
  int count(String id) => shared[id] ?? 0;
  final byShared = shared.keys.toList()
    ..sort((a, b) => count(b).compareTo(count(a)));
  final back = mine.toList()..sort((a, b) => count(b).compareTo(count(a)));
  final seen = <String>{...skip};
  return [
    for (final id in [...back, ...byShared, ...others])
      if (seen.add(id))
        (id: id, followsMe: mine.contains(id), shared: count(id))
  ].take(limit).toList();
}

/// Text for a PostgREST `ilike` filter: its wildcards lose their meaning.
String escapeLike(String text) => text
    .trim()
    .replaceAll(RegExp(r'[%*,()"]'), '')
    .replaceAll(r'\', r'\\')
    .replaceAll('_', r'\_');

const _latin = {
  'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'yo', //
  'ж': 'j', 'з': 'z', 'и': 'i', 'й': 'i', 'к': 'k', 'л': 'l', 'м': 'm',
  'н': 'n', 'о': 'o', 'ө': 'u', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't',
  'у': 'u', 'ү': 'u', 'ф': 'f', 'х': 'h', 'ц': 'ts', 'ч': 'ch', 'ш': 'sh',
  'щ': 'sh', 'ъ': '', 'ы': 'y', 'ь': '', 'э': 'e', 'ю': 'yu', 'я': 'ya',
};

// Latin vowels stand for several Cyrillic letters (u: у, ү, ө), so they
// become ilike's "any one letter".
const _cyrillic = {
  'sh': 'ш', 'ch': 'ч', 'ts': 'ц', 'kh': 'х', 'ya': 'я', 'yu': 'ю', //
  'yo': 'ё', 'a': 'а', 'b': 'б', 'v': 'в', 'w': 'в', 'g': 'г', 'd': 'д',
  'j': 'ж', 'z': 'з', 'k': 'к', 'l': 'л', 'm': 'м', 'n': 'н', 'p': 'п',
  'r': 'р', 's': 'с', 't': 'т', 'f': 'ф', 'h': 'х', 'c': 'ц', 'x': 'х',
  'e': '_', 'i': '_', 'o': '_', 'u': '_', 'y': '_',
};

/// The `ilike` patterns that find [query] however the name was written:
/// "Уянга" finds "uyanga", and "bold" finds "Болд".
List<String> nameSearchPatterns(String query) {
  final text = query.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  final plain = escapeLike(text);
  // Only wildcards and signs: that would ask for everybody.
  if (!RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(plain)) return const [];
  final latin = text.split('').map((c) => _latin[c] ?? c).join();
  final cyrillic = StringBuffer();
  for (var i = 0; i < text.length;) {
    final two = i + 2 <= text.length ? text.substring(i, i + 2) : '';
    if (two.length == 2 && _cyrillic.containsKey(two)) {
      cyrillic.write(_cyrillic[two]);
      i += 2;
    } else {
      cyrillic.write(_cyrillic[text[i]] ?? escapeLike(text[i]));
      i++;
    }
  }
  final letters = cyrillic.toString().replaceAll('_', '');
  return {
    '%$plain%',
    if (latin != text) '%${escapeLike(latin)}%',
    // With fewer than two fixed letters it would match nearly everybody.
    if (cyrillic.toString() != text && letters.length >= 2) '%$cyrillic%',
  }.toList();
}

/// The consonants of [query] in order ("uyanga" and "Uyngaa" share them):
/// used only when the exact search finds few. Null when there are too few
/// consonants to mean anything.
String? looseSearchPattern(String query) {
  final latin = query
      .trim()
      .toLowerCase()
      .split('')
      .map((c) => _latin[c] ?? c)
      .join()
      .replaceAll(RegExp(r'[^bcdfghjklmnpqrstvwxz0-9]'), '');
  final once = latin.replaceAllMapped(RegExp(r'(.)\1+'), (m) => m[1]!);
  return once.length < 3 ? null : '%${once.split('').join('%')}%';
}

/// Finds people: the ones I follow, a search by name, and suggestions.
class PeopleService {
  const PeopleService();

  static const _columns = 'id, username, full_name, avatar_url, is_verified';
  static const _timeout = Duration(seconds: 12);

  /// The people [me] follows, newest first.
  Future<List<PersonRow>> following(String me, {int limit = 100}) async {
    final rows = await SupabaseService.client
        .from('follows')
        .select('following_id, created_at, profiles!following_id ($_columns)')
        .eq('follower_id', me)
        .order('created_at', ascending: false)
        .limit(limit)
        .timeout(_timeout);
    return [
      for (final row in rows as List)
        if (row['profiles'] case final Map person)
          Map<String, dynamic>.from(person)
    ];
  }

  /// The people [me] follows who follow [id] too, newest first. Looks among
  /// the hundred [me] followed last.
  Future<List<PersonRow>> followedBy(String id, String me) async {
    final mine = await SupabaseService.client
        .from('follows')
        .select('following_id')
        .eq('follower_id', me)
        .neq('following_id', id)
        .order('created_at', ascending: false)
        .limit(100)
        .timeout(_timeout);
    if ((mine as List).isEmpty) return const [];
    final rows = await SupabaseService.client
        .from('follows')
        .select('created_at, profiles!follower_id ($_columns)')
        .eq('following_id', id)
        .inFilter('follower_id', [for (final row in mine) row['following_id']])
        .order('created_at', ascending: false)
        .timeout(_timeout);
    return [
      for (final row in rows as List)
        if (row['profiles'] case final Map person)
          Map<String, dynamic>.from(person)
    ];
  }

  Future<List<PersonRow>> _matching(
      List<String> patterns, String me, int limit) async {
    final rows = await SupabaseService.client
        .from('profiles')
        .select(_columns)
        .or([
          for (final pattern in patterns) ...[
            'username.ilike.$pattern',
            'full_name.ilike.$pattern',
          ]
        ].join(','))
        .eq('is_banned', false)
        .neq('id', me)
        .limit(limit)
        .timeout(_timeout);
    return (rows as List).cast<PersonRow>();
  }

  /// Everyone whose username or name contains [query], written in Latin or
  /// in Cyrillic, except [me]. Names that begin with it come first. When few
  /// are found, names that only sound alike follow.
  Future<List<PersonRow>> search(String query, String me,
      {int limit = 30}) async {
    final text = query.replaceAll('@', '').trim();
    final patterns = nameSearchPatterns(text);
    if (patterns.isEmpty) return const [];
    final found = await _matching(patterns, me, limit);
    final loose = found.length < 4 ? looseSearchPattern(text) : null;
    final alike = loose == null
        ? const <PersonRow>[]
        : await _matching([loose], me, limit)
            .catchError((_) => const <PersonRow>[]);
    final start = text.toLowerCase();
    bool begins(PersonRow row) => [row['username'], row['full_name']]
        .any((name) => '${name ?? ''}'.toLowerCase().startsWith(start));
    final seen = <Object?>{};
    return [
      for (final row in [
        ...found.where(begins),
        ...found.where((row) => !begins(row)),
        ...alike
      ])
        if (seen.add(row['id'])) row
    ].take(limit).toList();
  }

  /// The person called [username] in an @mention, or null.
  Future<String?> idOf(String username) async {
    final rows = await SupabaseService.client
        .from('profiles')
        .select('id')
        .ilike('username', escapeLike(username))
        .limit(1)
        .timeout(_timeout);
    final found = rows as List;
    return found.isEmpty ? null : found.first['id'] as String?;
  }

  /// The people called [usernames] in @mentions; at most ten are looked up.
  Future<List<PersonRow>> named(Iterable<String> usernames) async {
    final names = {
      for (final username in usernames)
        if (escapeLike(username) case final name when name.isNotEmpty) name
    }.take(10);
    if (names.isEmpty) return const [];
    final rows = await SupabaseService.client
        .from('profiles')
        .select(_columns)
        .or([for (final name in names) 'username.ilike.$name'].join(','))
        .eq('is_banned', false)
        .limit(10)
        .timeout(_timeout);
    return (rows as List).cast<PersonRow>();
  }

  /// People [me] may know and does not follow yet.
  Future<List<SuggestedPerson>> suggestions(String me, {int limit = 12}) async {
    final client = SupabaseService.client;
    List<String> ids(Object? rows, String column) => [
          for (final row in rows as List)
            if (row[column] case final String id) id
        ];
    final first = await Future.wait<dynamic>([
      client
          .from('follows')
          .select('following_id')
          .eq('follower_id', me)
          .limit(1000),
      client
          .from('follows')
          .select('follower_id')
          .eq('following_id', me)
          .order('created_at', ascending: false)
          .limit(200),
      client
          .from('profiles')
          .select('id')
          .neq('id', me)
          .eq('is_banned', false)
          .order('created_at', ascending: false)
          .limit(40),
      BlockReportService.myBlockedIds(),
      // A request that was sent already is not suggested again.
      client
          .from('follow_requests')
          .select('target_id')
          .eq('requester_id', me)
          .then<dynamic>((rows) => rows, onError: (_) => const <dynamic>[]),
    ]).timeout(_timeout);
    final mine = ids(first[0], 'following_id');
    final theirs = mine.isEmpty
        ? const <String>[]
        : ids(
            await client
                .from('follows')
                .select('following_id')
                .inFilter('follower_id', mine.take(100).toList())
                .limit(1000)
                .timeout(_timeout),
            'following_id');
    final ranked = rankSuggestions(
        followers: ids(first[1], 'follower_id'),
        followedByMine: theirs,
        others: ids(first[2], 'id'),
        skip: {
          me,
          ...mine,
          ...first[3] as Set<String>,
          ...ids(first[4], 'target_id'),
        },
        limit: limit);
    if (ranked.isEmpty) return const [];
    final rows = await client
        .from('profiles')
        .select(_columns)
        .inFilter('id', [for (final person in ranked) person.id])
        .eq('is_banned', false)
        .timeout(_timeout);
    final byId = {
      for (final row in (rows as List).cast<PersonRow>()) row['id']: row
    };
    return [
      for (final person in ranked)
        if (byId[person.id] case final PersonRow row)
          if ((row['username'] as String? ?? '').isNotEmpty)
            SuggestedPerson(row,
                followsMe: person.followsMe, shared: person.shared)
    ];
  }
}

/// Replaced in tests.
final peopleServiceProvider =
    Provider<PeopleService>((_) => const PeopleService());
