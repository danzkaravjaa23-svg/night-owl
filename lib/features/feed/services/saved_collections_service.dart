import 'package:flutter/widgets.dart' show Characters;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../../core/l10n/tr.dart';

// Private saved-post collections. `saved_posts` stays the single source of
// truth for "Бүх хадгалсан"; a collection is a named subset of the posts the
// owner has saved (supabase/migrations/202611290001_saved_collections.sql).

/// Mongolian copy used by the UI when the backend is missing.
String get savedCollectionsUnavailableText => tr('Шинэ боломжийн серверийн шинэчлэлт хийгдээгүй байна.');
const int savedCollectionNameMax = 40;
const int savedCollectionsMax = 100;

/// The database limit: code points after btrim (looser than the client's
/// grapheme limit so combined emoji are not rejected).
const _serverNameMax = 120;

class SavedCollection {
  final String id;
  final String name;
  final int postCount;
  final DateTime updatedAt;

  /// Newest first, at most 4 post ids, for covers (the UI loads media itself).
  final List<String> coverPostIds;

  const SavedCollection({
    required this.id,
    required this.name,
    required this.postCount,
    required this.updatedAt,
    this.coverPostIds = const [],
  });

  SavedCollection copyWith({
    String? name,
    int? postCount,
    DateTime? updatedAt,
    List<String>? coverPostIds,
  }) =>
      SavedCollection(
        id: id,
        name: name ?? this.name,
        postCount: postCount ?? this.postCount,
        updatedAt: updatedAt ?? this.updatedAt,
        coverPostIds: coverPostIds ?? this.coverPostIds,
      );
}

/// The SQL migration has not been applied yet (missing table/column/relationship).
class SavedCollectionsUnavailable implements Exception {
  const SavedCollectionsUnavailable();

  @override
  String toString() => savedCollectionsUnavailableText;
}

class SavedCollectionsFailure implements Exception {
  /// 'duplicate' | 'limit' | 'invalid' | 'forbidden' | 'not_found' |
  /// 'signed_out' | 'network'
  final String code;

  const SavedCollectionsFailure(this.code);

  String get message => switch (code) {
        'duplicate' => tr('Ийм нэртэй цуглуулга аль хэдийн байна'),
        'limit' => tr('Цуглуулга 100-аас олон байж болохгүй'),
        'invalid' => tr('Нэр 1-40 тэмдэгт байна'),
        'forbidden' => tr('Энэ үйлдлийг хийх эрх алга'),
        'not_found' => tr('Цуглуулга олдсонгүй'),
        'signed_out' => tr('Нэвтэрнэ үү'),
        _ => tr('Холбогдож чадсангүй. Дахин оролдоорой.'),
      };

  @override
  String toString() => message;
}

/// Trims and validates; returns null when valid, else a Mongolian error.
///
/// Counts user-perceived characters, like `TextField.maxLength`.
String? validateCollectionName(String raw) {
  final name = raw.trim();
  if (name.isEmpty) return tr('Нэр оруулна уу');
  if (Characters(name).length > savedCollectionNameMax ||
      name.runes.length > _serverNameMax) {
    return tr('Нэр 40 тэмдэгтээс ихгүй байна');
  }
  return null;
}

typedef _Member = ({String postId, DateTime at});

class SavedCollectionsService {
  SavedCollectionsService({SupabaseClient? client}) : _client = client;

  final SupabaseClient? _client;

  static const _timeout = Duration(seconds: 15);
  static const _coverCount = 4;
  static const _millisecond = Duration(milliseconds: 1);
  static const _listColumns = 'id,name,updated_at,'
      'items:saved_collection_posts(count),'
      'latest:saved_collection_posts(post_id,created_at)';
  static final _subMillisecond = RegExp(r'(\.\d{3})\d+');

  // Resolved per call so the service never outlives a replaced client.
  SupabaseClient get _db => _client ?? SupabaseService.client;
  String? get _me => _client == null
      ? SupabaseService.currentUser?.id
      : _client.auth.currentUser?.id;

  /// The current user's collections, ordered updated_at desc, id desc.
  /// Empty when signed out.
  Future<List<SavedCollection>> list() async {
    final me = _me;
    if (me == null) return [];
    final rows = await _guard(() => _db
        .from('saved_collections')
        .select(_listColumns)
        .eq('user_id', me)
        .order('updated_at', ascending: false)
        .order('id', ascending: false)
        .order('created_at', ascending: false, referencedTable: 'latest')
        .order('post_id', ascending: false, referencedTable: 'latest')
        .limit(_coverCount, referencedTable: 'latest'));
    return rows.map(_collection).nonNulls.toList();
  }

  /// Validates and inserts. The case-insensitive duplicate pre-check against
  /// [list] is the caller's job; the exact-name unique index maps to
  /// 'duplicate'.
  Future<SavedCollection> create(String name) async {
    final me = _requireMe();
    final valid = _validName(name);
    final row = await _guard(() => _db
        .from('saved_collections')
        .insert({'user_id': me, 'name': valid})
        .select('id,name,updated_at')
        .single());
    return _collection(row) ?? (throw const SavedCollectionsFailure('network'));
  }

  /// RLS turns a foreign or missing id into 0 rows, reported as 'not_found'.
  Future<void> rename(String id, String name) async {
    final me = _requireMe();
    final valid = _validName(name);
    final rows = await _guard(() => _db
        .from('saved_collections')
        .update({'name': valid})
        .eq('id', id)
        .eq('user_id', me)
        .select('id'));
    if (rows.isEmpty) throw const SavedCollectionsFailure('not_found');
  }

  /// Deletes the collection and its memberships; the posts stay saved.
  Future<void> delete(String id) async {
    final me = _requireMe();
    final rows = await _guard(() => _db
        .from('saved_collections')
        .delete()
        .eq('id', id)
        .eq('user_id', me)
        .select('id'));
    if (rows.isEmpty) throw const SavedCollectionsFailure('not_found');
  }

  /// Ids of the current user's collections that contain [postId].
  Future<Set<String>> collectionIdsForPost(String postId) async {
    final me = _me;
    if (me == null) return {};
    final rows = await _guard(() => _db
        .from('saved_collection_posts')
        .select('collection_id')
        .eq('user_id', me)
        .eq('post_id', postId));
    return {
      for (final row in rows)
        if (row['collection_id'] case final String id) id,
    };
  }

  /// Saves the post (if it is not saved yet), then adds it to the collection.
  /// Both writes are idempotent. The post can stay saved when the second
  /// write fails, so callers should refresh saved state either way.
  Future<void> addPost(String collectionId, String postId) async {
    final me = _requireMe();
    // A membership must reference the owner's own saved_posts row (composite
    // foreign key), so the save has to exist first. Never merge: saved_posts
    // has no update policy.
    await _guard(() => _db.from('saved_posts').upsert(
          {'user_id': me, 'post_id': postId},
          onConflict: 'user_id,post_id',
          ignoreDuplicates: true,
        ));
    await _guard(() => _db.from('saved_collection_posts').upsert(
          {'collection_id': collectionId, 'user_id': me, 'post_id': postId},
          onConflict: 'collection_id,post_id',
          ignoreDuplicates: true,
        ));
  }

  /// Removes the post from the collection only; it stays saved. Idempotent.
  Future<void> removePost(String collectionId, String postId) async {
    final me = _requireMe();
    await _guard(() => _db
        .from('saved_collection_posts')
        .delete()
        .eq('collection_id', collectionId)
        .eq('post_id', postId)
        .eq('user_id', me));
  }

  /// Page of post ids in a collection, newest first (membership created_at,
  /// then post_id). Pass the returned `nextBefore` back as [before] for the
  /// next page; null means there are no more items.
  ///
  /// The cursor is an exclusive created_at bound in whole milliseconds (web
  /// DateTime has no microseconds). A page never ends inside one millisecond,
  /// so no row is skipped or repeated across pages; a page can therefore be
  /// slightly shorter than [limit] while `nextBefore` is still non-null.
  Future<({List<String> postIds, DateTime? nextBefore})> postIds(
    String collectionId, {
    DateTime? before,
    int limit = 30,
  }) async {
    RangeError.checkValueInInterval(limit, 1, 100, 'limit');
    final me = _me;
    if (me == null) return (postIds: <String>[], nextBefore: null);
    final rows = _members(await _guard(() {
      var query = _db
          .from('saved_collection_posts')
          .select('post_id,created_at')
          .eq('collection_id', collectionId)
          .eq('user_id', me);
      if (before != null) query = query.lt('created_at', _iso(before));
      return query
          .order('created_at', ascending: false)
          .order('post_id', ascending: false)
          .limit(limit + 1);
    }));
    if (rows.length <= limit) {
      return (postIds: _ids(rows), nextBefore: null);
    }
    final page = rows.sublist(0, limit);
    final edge = page.last.at;
    if (rows[limit].at != edge) {
      return (postIds: _ids(page), nextBefore: edge);
    }
    // The next row shares the page's last millisecond: end this page before
    // that millisecond so the next one returns all of it.
    final newer = [
      for (final row in page)
        if (row.at != edge) row,
    ];
    if (newer.isNotEmpty) {
      return (postIds: _ids(newer), nextBefore: edge.add(_millisecond));
    }
    // More than a page inside one millisecond (only bulk-inserted rows):
    // return that millisecond whole.
    final bucket = _members(await _guard(() {
      var query = _db
          .from('saved_collection_posts')
          .select('post_id,created_at')
          .eq('collection_id', collectionId)
          .eq('user_id', me)
          .gte('created_at', _iso(edge))
          .lt('created_at', _iso(edge.add(_millisecond)));
      if (before != null) query = query.lt('created_at', _iso(before));
      return query
          .order('created_at', ascending: false)
          .order('post_id', ascending: false);
    }));
    return (postIds: _ids(bucket), nextBefore: edge);
  }

  String _requireMe() =>
      _me ?? (throw const SavedCollectionsFailure('signed_out'));

  static String _validName(String raw) {
    if (validateCollectionName(raw) != null) {
      throw const SavedCollectionsFailure('invalid');
    }
    return raw.trim();
  }

  /// Every request: 15 s timeout, missing backend -> [SavedCollectionsUnavailable],
  /// everything else -> [SavedCollectionsFailure].
  static Future<T> _guard<T>(Future<T> Function() request) async {
    try {
      return await request().timeout(_timeout);
    } on PostgrestException catch (error) {
      throw _failure(error);
    } catch (_) {
      // Timeouts, offline sockets, client exceptions, malformed responses.
      throw const SavedCollectionsFailure('network');
    }
  }

  static Exception _failure(PostgrestException error) => switch (error.code) {
        // Table, column, function or relationship not in the schema cache
        // (current PostgREST) or not in the database (older versions).
        'PGRST205' ||
        'PGRST204' ||
        'PGRST202' ||
        'PGRST200' ||
        '42P01' ||
        '42703' =>
          const SavedCollectionsUnavailable(),
        '42501' => const SavedCollectionsFailure('forbidden'),
        '23505' => const SavedCollectionsFailure('duplicate'),
        '54000' => const SavedCollectionsFailure('limit'),
        '22023' || '23514' => const SavedCollectionsFailure('invalid'),
        // A collection, post or save that no longer exists (foreign key), or
        // an id that cannot exist (not a uuid, e.g. a hand-edited link).
        '23503' || '22P02' => const SavedCollectionsFailure('not_found'),
        _ => const SavedCollectionsFailure('network'),
      };

  // Rows are parsed defensively: unexpected shapes are skipped, not thrown.
  static SavedCollection? _collection(Map<String, dynamic> row) {
    final id = row['id'];
    final name = row['name'];
    if (id is! String || name is! String) return null;
    final updatedAt = row['updated_at'];
    final latest = row['latest'];
    return SavedCollection(
      id: id,
      name: name,
      postCount: _count(row['items']),
      updatedAt: (updatedAt is String ? DateTime.tryParse(updatedAt) : null) ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      coverPostIds: [
        if (latest is List)
          for (final item in latest)
            if (item is Map && item['post_id'] is String)
              item['post_id'] as String,
      ].take(_coverCount).toList(),
    );
  }

  /// `items:saved_collection_posts(count)` arrives as `[{"count": n}]`.
  static int _count(Object? embed) {
    if (embed is List && embed.isNotEmpty) {
      final first = embed.first;
      if (first is Map && first['count'] is num) {
        return (first['count'] as num).toInt();
      }
    }
    return 0;
  }

  static List<_Member> _members(List<Map<String, dynamic>> rows) => [
        for (final row in rows)
          if ((row['post_id'], _wholeMillisecond(row['created_at']))
              case (final String postId, final DateTime at))
            (postId: postId, at: at),
      ];

  static List<String> _ids(List<_Member> rows) =>
      [for (final row in rows) row.postId];

  /// A timestamptz truncated to whole milliseconds, identically on the VM
  /// and the web (where DateTime has no microseconds).
  static DateTime? _wholeMillisecond(Object? value) => value is String
      ? DateTime.tryParse(
          value.replaceFirstMapped(_subMillisecond, (m) => m[1]!))?.toUtc()
      : null;

  static String _iso(DateTime value) => value.toUtc().toIso8601String();
}

final savedCollectionsServiceProvider =
    Provider<SavedCollectionsService>((ref) => SavedCollectionsService());

sealed class SavedCollectionsState {
  const SavedCollectionsState();
}

class SavedCollectionsAvailable extends SavedCollectionsState {
  final List<SavedCollection> collections;
  const SavedCollectionsAvailable(this.collections);
}

class SavedCollectionsUnavailableState extends SavedCollectionsState {
  const SavedCollectionsUnavailableState();
}

/// Watches sessionUserIdProvider; signed out ->
/// SavedCollectionsAvailable(const []). Unavailable backend ->
/// SavedCollectionsUnavailableState. Other errors propagate (AsyncError) so
/// the UI can retry.
final savedCollectionsProvider =
    FutureProvider<SavedCollectionsState>((ref) async {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return const SavedCollectionsAvailable([]);
  final service = ref.watch(savedCollectionsServiceProvider);
  try {
    return SavedCollectionsAvailable(await service.list());
  } on SavedCollectionsUnavailable {
    return const SavedCollectionsUnavailableState();
  }
});

/// Collection ids containing the post for the current user; empty when
/// signed out or unavailable. Disposed when no sheet watches it, so a
/// reopened sheet never shows memberships from before an unsave.
final postCollectionIdsProvider =
    FutureProvider.autoDispose.family<Set<String>, String>((ref, postId) async {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return <String>{};
  final service = ref.watch(savedCollectionsServiceProvider);
  try {
    return await service.collectionIdsForPost(postId);
  } on SavedCollectionsUnavailable {
    return <String>{};
  }
});
