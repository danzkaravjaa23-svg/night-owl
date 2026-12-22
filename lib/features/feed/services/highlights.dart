import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../../../models/story.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';
import '../providers/stories_provider.dart';

/// Past stories a person keeps on the profile under a name
/// (server: 202612230001_close_friends_and_highlights).
class StoryHighlight {
  final String id, title;

  /// Its stories, the oldest first: id, `media_url` and `media_type` only.
  /// Those I may not see are not among them.
  final List<Map<String, dynamic>> items;
  const StoryHighlight(
      {required this.id, required this.title, required this.items});

  List<String> get storyIds => [for (final item in items) '${item['id']}'];

  /// The first picture; null when it holds only videos.
  String? get cover => items
      .where((item) => item['media_type'] != 'video')
      .map((item) => '${item['media_url']}')
      .firstOrNull;
}

class HighlightsService {
  static const maxTitle = 30, maxStories = 100;
  static const _timeout = Duration(seconds: 12);

  /// The highlights of [userId], the newest first, without the empty ones.
  Future<List<StoryHighlight>> of(String userId) async {
    final rows = await SupabaseService.client
        .from('story_highlights')
        .select(
            'id, title, story_highlight_items (stories (id, media_url, media_type, created_at))')
        .eq('user_id', userId)
        .order('created_at', ascending: false)
        .limit(50)
        .timeout(_timeout);
    return [
      for (final row in rows as List)
        StoryHighlight(
            id: '${row['id']}',
            title: '${row['title']}',
            items: [
              for (final item
                  in row['story_highlight_items'] as List? ?? const [])
                if (item['stories'] case final Map story)
                  Map<String, dynamic>.from(story)
            ]..sort(
                (a, b) => '${a['created_at']}'.compareTo('${b['created_at']}')))
    ].where((highlight) => highlight.items.isNotEmpty).toList();
  }

  Future<List<Story>> _stories(List<String> ids) async {
    final rows = await SupabaseService.client
        .from('stories')
        .select(storyColumns)
        .inFilter('id', ids)
        .order('created_at')
        .timeout(_timeout);
    return [
      for (final row in await withMentionNames(rows as List))
        Story.fromJson(row)
    ];
  }

  /// The stories of [highlight] as the viewer shows them.
  Future<List<Story>> stories(StoryHighlight highlight) =>
      _stories(highlight.storyIds);

  /// My own stories to choose from, the newest first, also those whose 24
  /// hours are over.
  // shortcut: the newest 300; page through them once somebody has more.
  Future<List<Story>> mine(String me) async {
    final rows = await SupabaseService.client
        .from('stories')
        .select('id, user_id, media_url, media_type, created_at, expires_at')
        .eq('user_id', me)
        .order('created_at', ascending: false)
        .limit(300)
        .timeout(_timeout);
    return [for (final row in rows as List) Story.fromJson(row)];
  }

  /// Saves my highlight [id] (null: a new one) as [title] with exactly
  /// [stories].
  Future<void> save(
          {String? id, required String title, required List<String> stories}) =>
      SupabaseService.client.rpc('save_highlight', params: {
        'p_highlight': id,
        'p_title': title,
        'p_stories': stories,
      }).timeout(_timeout);

  Future<void> delete(String id) => SupabaseService.client
      .rpc('delete_highlight', params: {'p_highlight': id}).timeout(_timeout);
}

/// Replaced in tests.
final highlightsServiceProvider =
    Provider<HighlightsService>((_) => HighlightsService());

final highlightsProvider = FutureProvider.autoDispose
    .family<List<StoryHighlight>, String>((ref, userId) async {
  ref.watch(socialVersionProvider);
  if (ref.watch(sessionUserIdProvider) == null) return const [];
  return ref.watch(highlightsServiceProvider).of(userId);
});
