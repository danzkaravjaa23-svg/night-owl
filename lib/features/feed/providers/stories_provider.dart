import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';
import '../../profile/services/safety_controls.dart';
import '../../../models/story.dart';
import '../../../models/user_profile.dart';
import '../../../core/l10n/tr.dart';

/// What a story is read with, wherever it is shown.
const storyColumns =
    '*, profiles!user_id (id, username, full_name, avatar_url, is_verified), venues!venue_id (name), venue_catalog!venue_ref(name)';

/// [rows] of `stories` with the names of the people tagged in them, in one
/// request for all. Without an answer the stories still show.
Future<List<Map<String, dynamic>>> withMentionNames(List<dynamic> rows) async {
  final stories = rows.cast<Map<String, dynamic>>();
  List<String> tagged(Map<String, dynamic> story) =>
      [...?(story['mentions'] as List?)?.map((id) => '$id')];
  final ids = {for (final story in stories) ...tagged(story)};
  if (ids.isEmpty) return stories;
  try {
    final people = await SupabaseService.client
        .from('profiles')
        .select('id, username, full_name')
        .inFilter('id', ids.take(200).toList())
        .timeout(const Duration(seconds: 8));
    final names = {
      for (final person in people as List)
        if (UserProfile.nameToShow(
                person['username'] as String?, person['full_name'] as String?)
            case final name when name.isNotEmpty)
          '${person['id']}': name
    };
    return [
      for (final story in stories)
        {
          ...story,
          'mention_names': {
            for (final id in tagged(story))
              if (names[id] case final name?) id: name
          }
        }
    ];
  } catch (_) {
    return stories;
  }
}

/// Ids go into the address of a request, which may only be so long.
const _partSize = 100;

Future<List<dynamic>> _inParts(List<String> ids,
        Future<List<dynamic>> Function(List<String> part) ask) async =>
    [
      for (final rows in await Future.wait([
        for (var i = 0; i < ids.length; i += _partSize)
          ask(ids.skip(i).take(_partSize).toList())
      ]))
        ...rows
    ];

/// Which of [stories] [me] has already seen.
Future<Set<String>> _seenOf(String? me, List<Story> stories) async {
  if (me == null || stories.isEmpty) return const {};
  try {
    final views = await _inParts(
        [for (final s in stories) s.id],
        (ids) async => await SupabaseService.client
            .from('story_views')
            .select('story_id')
            .eq('viewer_id', me)
            .inFilter('story_id', ids));
    return {
      for (final v in views)
        if (v['story_id'] case final id?) '$id'
    };
  } catch (_) {
    return const {};
  }
}

// ─── Active stories grouped by user ──────────────────────────────────────────
final storiesProvider = FutureProvider<List<StoryRing>>((ref) async {
  // Зөвхөн дагадаг хүмүүс + өөрийн story (500к scale дээр global fetch болохгүй)
  final me = ref.watch(sessionUserIdProvider);
  ref.watch(socialVersionProvider);

  List<String> targetIds = [];
  if (me != null) {
    try {
      final f = await SupabaseService.client
          .from('follows')
          .select('following_id')
          .eq('follower_id', me)
          .order('created_at', ascending: false)
          .limit(1000);
      targetIds = (f as List).map((e) => e['following_id'].toString()).toList();
    } catch (_) {}
    // People whose stories I muted stay out of the row (their profile
    // still shows them).
    final muted = await ref.watch(mutesProvider.future);
    targetIds.removeWhere((id) => muted[id]?.stories == true);
    targetIds.add(me); // өөрийн story үргэлж багтана
  }

  Future<List<dynamic>> latest(List<String> authors) async {
    var query = SupabaseService.client
        .from('stories')
        .select(storyColumns)
        // Хугацаа дууссан story-г сервер талд шүүнэ (200 мөрийн limit үрэхгүй)
        .gt('expires_at', DateTime.now().toUtc().toIso8601String());
    if (authors.isNotEmpty) query = query.inFilter('user_id', authors);
    return await query.order('created_at', ascending: false).limit(200);
  }

  final data = targetIds.isEmpty
      ? await latest(const [])
      : await _inParts(targetIds, latest);
  if (targetIds.length > _partSize) {
    data.sort((a, b) =>
        '${b['created_at']}'.compareTo('${a['created_at']}')); // newest first
  }

  final stories = (await withMentionNames(data.take(200).toList()))
      .map((j) => Story.fromJson(j))
      .where((s) => !s.isExpired)
      .toList();

  final viewedIds = await _seenOf(me, stories);

  // Group by userId, put own stories first
  final Map<String, List<Story>> grouped = {};
  for (final s in stories) {
    grouped.putIfAbsent(s.userId, () => []).add(s);
  }

  // Build rings
  final rings = grouped.entries.map((e) {
    final userId = e.key;
    final userStories = e.value
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    final author =
        userStories.first.author ?? UserProfile(id: userId, username: 'User');
    return StoryRing(
      userId: userId,
      author: author,
      stories: userStories,
      hasUnseenStories: userStories.any((s) => !viewedIds.contains(s.id)),
      seenIds: viewedIds,
    );
  }).toList();

  // Own story first
  rings.sort((a, b) {
    if (a.userId == me) return -1;
    if (b.userId == me) return 1;
    return b.latest.createdAt.compareTo(a.latest.createdAt);
  });

  return rings;
});

// ─── Story service ────────────────────────────────────────────────────────────
class StoryService {
  static Future<String?> createStory({
    required String mediaUrl,
    String mediaType = 'image',
    String? caption,
    int duration = 5,
    String? venueId,
    String? venueRef,
    List<String> mentions = const [],
    String? musicUrl,
    String? musicTitle,
    String? musicArtist,
  }) async {
    final user = SupabaseService.currentUser;
    if (user == null) return tr('Нэвтэрнэ үү');
    try {
      await SupabaseService.client.from('stories').insert({
        'user_id': user.id,
        'media_url': mediaUrl,
        'media_type': mediaType,
        'caption': caption,
        // Видеоны бодит урт (create талд хэмжсэн), зураг 5с
        'duration': duration.clamp(1, 120),
        if (venueId != null) 'venue_id': venueId,
        if (venueRef != null) 'venue_ref': venueRef,
        if (mentions.isNotEmpty) 'mentions': mentions,
        if (musicUrl != null) 'music_url': musicUrl,
        if (musicTitle != null) 'music_title': musicTitle,
        if (musicArtist != null) 'music_artist': musicArtist,
      });
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  /// The story [id] by itself, or null when it is over, was deleted or is
  /// not for me. Throws when there is no answer.
  static Future<StoryRing?> ring(String id) async {
    final rows = await SupabaseService.client
        .from('stories')
        .select(storyColumns)
        .eq('id', id)
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
        .limit(1)
        .timeout(const Duration(seconds: 10));
    final found = await withMentionNames(rows as List);
    if (found.isEmpty) return null;
    final story = Story.fromJson(found.first);
    return StoryRing(
        userId: story.userId,
        author: story.author ?? UserProfile(id: story.userId, username: 'User'),
        stories: [story]);
  }

  /// The stories [userId] has now, the oldest first, as their profile shows
  /// them: also of a person I muted or do not follow. Null when there are none
  /// for me. Throws when there is no answer.
  static Future<StoryRing?> ringOf(String userId) async {
    final rows = await SupabaseService.client
        .from('stories')
        .select(storyColumns)
        .eq('user_id', userId)
        .gt('expires_at', DateTime.now().toUtc().toIso8601String())
        .order('created_at', ascending: true)
        .limit(100)
        .timeout(const Duration(seconds: 10));
    final stories = [
      for (final row in await withMentionNames(rows as List))
        Story.fromJson(row)
    ];
    if (stories.isEmpty) return null;
    return StoryRing(
        userId: userId,
        author:
            stories.first.author ?? UserProfile(id: userId, username: 'User'),
        stories: stories,
        seenIds: await _seenOf(SupabaseService.currentUser?.id, stories));
  }

  /// Deletes my story for everyone. Throws when it is still there.
  static Future<void> delete(String id) async {
    final gone = await SupabaseService.client
        .from('stories')
        .delete()
        .eq('id', id)
        .eq('user_id', SupabaseService.currentUser?.id ?? '')
        .select('id')
        .timeout(const Duration(seconds: 15));
    if ((gone as List).isEmpty) throw StateError('The story was not deleted');
  }

  /// Saves the words, the place and the people of my story; the picture
  /// stays. Gives back its review status.
  static Future<String> edit(String id,
          {required String? caption,
          required String? venueRef,
          required List<String> mentions}) async =>
      '${await SupabaseService.client.rpc('edit_story', params: {
            'p_story': id,
            'p_caption': caption,
            'p_venue': venueRef,
            'p_mentions': mentions,
          }).timeout(const Duration(seconds: 15))}';

  static Future<void> markViewed(String storyId) async {
    final me = SupabaseService.currentUser?.id;
    if (me == null) return;
    try {
      await SupabaseService.client.from('story_views').upsert({
        'story_id': storyId,
        'viewer_id': me,
      }, onConflict: 'story_id, viewer_id');
      // Increment view_count
      await SupabaseService.client.rpc('increment_story_views',
          params: {'story_id': storyId}).catchError((_) => null);
    } catch (_) {}
  }

  /// Тухайн story-г одоогийн хэрэглэгч лайк дарсан эсэх
  static Future<bool> isLiked(String storyId) async {
    final me = SupabaseService.currentUser?.id;
    if (me == null) return false;
    try {
      final rows = await SupabaseService.client
          .from('story_likes')
          .select('story_id')
          .eq('story_id', storyId)
          .eq('user_id', me)
          .limit(1);
      return (rows as List).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Story лайк toggle (like=true → нэмэх, false → хасах).
  /// Амжилттай бол true — UI optimistic төлөвөө буцаахад ашиглана.
  static Future<bool> toggleLike(String storyId, bool like) async {
    final me = SupabaseService.currentUser?.id;
    if (me == null) return false;
    try {
      if (like) {
        await SupabaseService.client.from('story_likes').upsert({
          'story_id': storyId,
          'user_id': me,
        }, onConflict: 'story_id, user_id');
      } else {
        await SupabaseService.client
            .from('story_likes')
            .delete()
            .eq('story_id', storyId)
            .eq('user_id', me);
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}
