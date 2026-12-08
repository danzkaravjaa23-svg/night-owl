import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';

/// Ids of posts I have reposted. Empty when signed out or when the backend
/// has no reposts yet.
final repostIdsProvider = FutureProvider<Set<String>>((ref) async {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return {};
  try {
    final rows = await SupabaseService.client
        .rpc('my_repost_ids')
        .timeout(const Duration(seconds: 10));
    return {
      for (final row in (rows is List ? rows : const []))
        if (row is String) row
    };
  } catch (_) {
    return {};
  }
});

class RepostService {
  /// Toggles my repost. Returns the new state, or null when it failed.
  static Future<bool?> toggle(String postId) async {
    try {
      final result = await SupabaseService.client.rpc('toggle_repost',
          params: {'p_post': postId}).timeout(const Duration(seconds: 10));
      return result == true;
    } catch (_) {
      return null;
    }
  }

  /// Posts [userId] reposted that I may see (grid columns).
  static Future<List<Map<String, dynamic>>> of(String userId) async {
    final rows = await SupabaseService.client.rpc('reposts_of',
        params: {'p_user': userId}).timeout(const Duration(seconds: 15));
    return [
      for (final row in (rows is List ? rows : const []))
        if (row is Map) Map<String, dynamic>.from(row)
    ];
  }
}
