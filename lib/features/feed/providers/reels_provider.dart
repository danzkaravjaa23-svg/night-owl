import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/widgets/network_video.dart' show isVideoUrl;
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';
import '../services/reel_taste.dart';

/// Filter before the limit, so a run of recent photo posts cannot hide videos.
/// Legacy live recordings sometimes have media_type=image; their URL still
/// identifies them. Validate those matches after fetching as well.
class ReelsRepository {
  final SupabaseClient client;
  final Duration requestTimeout;
  const ReelsRepository(this.client,
      {this.requestTimeout = const Duration(seconds: 15)});

  static const _columns =
      'id, user_id, caption, media_url, media_urls, media_type, '
      'likes_count, comments_count, created_at, venue_ref, moderation_status, '
      'venue_catalog!venue_ref (name), '
      'profiles!user_id (username, full_name, avatar_url, interests)';
  static const _videoFilter = 'media_type.eq.video,'
      'media_url.ilike.%.mp4*,media_url.ilike.%.webm*,'
      'media_url.ilike.%.mov*,media_url.ilike.%.m4v*,'
      'media_url.ilike.%.avi*,media_url.ilike.%.mkv*';

  static Map<String, dynamic>? normalize(Map<String, dynamic> post) {
    final url = post['media_url'] as String?;
    final alternatives = (post['media_urls'] as List?)?.whereType<String>() ??
        const Iterable<String>.empty();
    final candidates = [if (url != null) url, ...alternatives];
    String? media;
    String? typedFallback;
    for (final candidate in candidates) {
      final uri = Uri.tryParse(candidate);
      if (uri == null ||
          !uri.hasAuthority ||
          (uri.scheme != 'https' && uri.scheme != 'http')) {
        continue;
      }
      if (isVideoUrl(candidate)) {
        media = candidate;
        break;
      }
      // A carousel may carry its photo cover in media_url. Prefer an actual
      // video from media_urls before considering an opaque, typed video URL.
      if (post['media_type'] == 'video' &&
          !RegExp(r'\.(avif|bmp|gif|heic|heif|ico|jpe?g|png|svg|webp)$',
                  caseSensitive: false)
              .hasMatch(uri.path)) {
        typedFallback ??= candidate;
      }
    }
    media ??= typedFallback;
    if (media == null || post['id'] is! String || post['user_id'] is! String) {
      return null;
    }
    return {...post, 'media_url': media};
  }

  Future<List<Map<String, dynamic>>> load() async {
    final rows = await client
        .from('posts')
        .select(_columns)
        .or(_videoFilter)
        .order('created_at', ascending: false)
        .order('id', ascending: false)
        .limit(100)
        .timeout(requestTimeout);
    return rows.map(normalize).whereType<Map<String, dynamic>>().toList();
  }

  Future<List<Map<String, dynamic>>> loadFollowing() async {
    final data = await client.rpc('get_following_reels',
        params: {'p_limit': 50}).timeout(requestTimeout);
    return (data as List)
        .map((row) => normalize(Map<String, dynamic>.from(row as Map)))
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  /// What [me] likes, for the order of "Танд". Without an answer in time the
  /// videos come in an order that knows less, not later.
  Future<ReelTaste> taste(String me) async {
    if (me.isEmpty) return const ReelTaste();
    try {
      var question =
          client.from('profiles').select(ReelTaste.columns).eq('id', me);
      PostgrestTransformBuilder<PostgrestList> newest = question;
      for (final table in ['likes', 'comments', 'saved_posts']) {
        newest = newest
            .order('created_at', ascending: false, referencedTable: table)
            .limit(200, referencedTable: table);
      }
      final rows = await newest.timeout(const Duration(seconds: 3));
      return rows.isEmpty ? const ReelTaste() : ReelTaste.fromJson(rows.first);
    } catch (_) {
      return const ReelTaste();
    }
  }

  Future<Map<String, dynamic>?> find(String id) async {
    final row = await client
        .from('posts')
        .select(_columns)
        .eq('id', id)
        .maybeSingle()
        .timeout(requestTimeout);
    return row == null ? null : normalize(row);
  }
}

final reelsProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  ref.watch(sessionUserIdProvider);
  ref.watch(postsVersionProvider);
  ref.watch(socialVersionProvider);
  _loadedAt = DateTime.now();
  return ReelsRepository(SupabaseService.client).load();
});

/// Kept like the list, so that only the first opening waits for it.
final reelTasteProvider = FutureProvider<ReelTaste>((ref) =>
    ReelsRepository(SupabaseService.client)
        .taste(ref.watch(sessionUserIdProvider) ?? ''));

DateTime? _loadedAt;

/// Whether others may have posted since [reelsProvider] asked.
bool get reelsAreOld =>
    _loadedAt != null &&
    DateTime.now().difference(_loadedAt!) > const Duration(minutes: 5);

final followingReelsProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final account = ref.watch(sessionUserIdProvider);
  ref.watch(postsVersionProvider);
  ref.watch(socialVersionProvider);
  if (account == null) return [];
  return ReelsRepository(SupabaseService.client).loadFollowing();
});
