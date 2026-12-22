import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../profile/services/people_service.dart';

/// The people who see my close-friends stories
/// (server: 202612230001_close_friends_and_highlights). Nobody is told that
/// they are on the list, or were taken off it.
class CloseFriendsService {
  static const _timeout = Duration(seconds: 12);

  /// Everyone on my list, the newest first.
  Future<List<PersonRow>> all() async {
    final rows = await SupabaseService.client
        .from('close_friends')
        .select(
            'created_at, profiles!friend_id (id, username, full_name, avatar_url, is_verified)')
        .order('created_at', ascending: false)
        .limit(2000)
        .timeout(_timeout);
    return [
      for (final row in rows as List)
        if (row['profiles'] case final Map person)
          Map<String, dynamic>.from(person)
    ];
  }

  Future<void> set(String id, {required bool on}) =>
      SupabaseService.client.rpc('set_close_friend',
          params: {'p_friend': id, 'p_on': on}).timeout(_timeout);
}

/// Replaced in tests.
final closeFriendsServiceProvider =
    Provider<CloseFriendsService>((_) => CloseFriendsService());

final closeFriendsProvider =
    FutureProvider.autoDispose<List<PersonRow>>((ref) async {
  if (ref.watch(sessionUserIdProvider) == null) return const [];
  return ref.watch(closeFriendsServiceProvider).all();
});
