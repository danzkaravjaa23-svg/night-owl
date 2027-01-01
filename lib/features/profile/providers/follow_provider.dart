import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart'
    show socialVersionProvider;

/// Whom I follow ('following') and whom I asked to ('requested'), by id.
final followStatesProvider =
    FutureProvider.autoDispose<Map<String, String>>((ref) async {
  final me = ref.watch(sessionUserIdProvider);
  ref.watch(socialVersionProvider); // left a private account, blocked somebody
  if (me == null) return const {};
  final client = SupabaseService.client;
  final (follows, requests) = await (
    // The newest first: the server sends a thousand at most.
    client
        .from('follows')
        .select('following_id')
        .eq('follower_id', me)
        .order('created_at', ascending: false),
    client
        .from('follow_requests')
        .select('target_id')
        .eq('requester_id', me)
  ).wait.timeout(const Duration(seconds: 12));
  return {
    for (final row in requests) row['target_id'] as String: 'requested',
    for (final row in follows) row['following_id'] as String: 'following',
  };
});

/// A part of a list of people. [rows] is how many the server sent, so the list
/// knows whether more follow even when one of them has no profile.
typedef FollowPage = ({List<Map<String, dynamic>> people, int rows});

// ─── Follow service ───────────────────────────────────────────────────────────
class FollowService {
  static const pageSize = 100;

  /// Нэст хийсэн `profiles` мөрийг цэвэр map болгож задлана
  static List<Map<String, dynamic>> _flatten(List data) {
    final out = <Map<String, dynamic>>[];
    for (final row in data) {
      final p = row['profiles'];
      if (p is Map) out.add(Map<String, dynamic>.from(p));
    }
    return out;
  }

  /// Followers list (who follows targetUserId)
  static Future<FollowPage> getFollowers(
      String userId, {int offset = 0, int limit = pageSize}) async {
    final data = await SupabaseService.client
        .from('follows')
        .select('follower_id, created_at, profiles!follower_id (id, username, avatar_url, is_verified, full_name)')
        .eq('following_id', userId)
        .order('created_at', ascending: false)
        .order('follower_id')
        .range(offset, offset + limit - 1);
    return (people: _flatten(data), rows: data.length);
  }

  /// Following list (who targetUserId follows)
  static Future<FollowPage> getFollowing(
      String userId, {int offset = 0, int limit = pageSize}) async {
    final data = await SupabaseService.client
        .from('follows')
        .select('following_id, created_at, profiles!following_id (id, username, avatar_url, is_verified, full_name)')
        .eq('follower_id', userId)
        .order('created_at', ascending: false)
        .order('following_id')
        .range(offset, offset + limit - 1);
    return (people: _flatten(data), rows: data.length);
  }

  /// Миний дагаж буй хүмүүсийн id-ууд (жагсаалтад товч зурахад)
  static Future<Set<String>> myFollowingIds() async {
    final me = SupabaseService.currentUser?.id;
    if (me == null) return {};
    final data = await SupabaseService.client
        .from('follows')
        .select('following_id')
        .eq('follower_id', me);
    return {for (final r in (data as List)) r['following_id'] as String};
  }
}
