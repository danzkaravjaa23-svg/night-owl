import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';

/// What of one person I chose not to see (Instagram "Mute").
class MuteState {
  final bool posts, stories;
  const MuteState({this.posts = false, this.stories = false});
  bool get any => posts || stories;
}

/// Someone in my muted or "story hidden from" list, for Settings.
class SafetyAccount {
  final String id;
  final String username;
  final String? avatarUrl;
  final MuteState mute;
  const SafetyAccount(
      {required this.id,
      required this.username,
      this.avatarUrl,
      this.mute = const MuteState()});

  factory SafetyAccount.fromRow(Map<String, dynamic> row, String idColumn) {
    final profile = row['profiles'];
    return SafetyAccount(
        id: row[idColumn] as String,
        username: profile is Map ? profile['username'] as String? ?? '' : '',
        avatarUrl: profile is Map ? profile['avatar_url'] as String? : null,
        mute: MuteState(
            posts: row['mute_posts'] == true,
            stories: row['mute_stories'] == true));
  }
}

/// Mute and "hide my story from" (server: 202612110006_safety_controls).
/// The other person is never told.
class SafetyControls {
  Future<List<SafetyAccount>> muted() async {
    final rows = await SupabaseService.client
        .from('user_mutes')
        .select(
            'muted_id, mute_posts, mute_stories, profiles!muted_id (username, avatar_url)')
        .order('created_at', ascending: false)
        .limit(2000);
    return [
      for (final row in (rows as List).cast<Map<String, dynamic>>())
        SafetyAccount.fromRow(row, 'muted_id')
    ];
  }

  Future<List<SafetyAccount>> storyHidden() async {
    final rows = await SupabaseService.client
        .from('story_hides')
        .select('viewer_id, profiles!viewer_id (username, avatar_url)')
        .order('created_at', ascending: false)
        .limit(2000);
    return [
      for (final row in (rows as List).cast<Map<String, dynamic>>())
        SafetyAccount.fromRow(row, 'viewer_id')
    ];
  }

  /// People I blocked, newest first. A blocked person's profile may be
  /// unreadable; they are still listed so they can be unblocked.
  Future<List<SafetyAccount>> blocked() async {
    final me = SupabaseService.currentUser?.id;
    if (me == null) return const [];
    final rows = await SupabaseService.client
        .from('blocks')
        .select('blocked_id')
        .eq('blocker_id', me)
        .limit(2000);
    final ids = [
      for (final row in (rows as List)) (row as Map)['blocked_id'] as String
    ];
    if (ids.isEmpty) return const [];
    final profiles = <String, Map<String, dynamic>>{};
    try {
      final found = await SupabaseService.client
          .from('profiles')
          .select('id, username, avatar_url')
          .inFilter('id', ids);
      for (final p in (found as List).cast<Map<String, dynamic>>()) {
        profiles[p['id'] as String] = p;
      }
    } catch (_) {}
    return [
      for (final id in ids)
        SafetyAccount(
            id: id,
            username: profiles[id]?['username'] as String? ?? '',
            avatarUrl: profiles[id]?['avatar_url'] as String?)
    ];
  }

  Future<void> setMute(String userId,
          {required bool posts, required bool stories}) =>
      SupabaseService.client.rpc('set_mute', params: {
        'p_user': userId,
        'p_posts': posts,
        'p_stories': stories,
      }).timeout(const Duration(seconds: 10));

  Future<void> setStoryHidden(String userId, {required bool hidden}) =>
      SupabaseService.client.rpc('set_story_hidden', params: {
        'p_viewer': userId,
        'p_hidden': hidden,
      }).timeout(const Duration(seconds: 10));
}

final safetyControlsProvider =
    Provider<SafetyControls>((_) => SafetyControls());

/// The last answer about each account. An empty one instead would show everybody
/// again, and the next change would save a mute away.
final _knownMutes = Provider((_) => <String, Map<String, MuteState>>{});

/// My mutes by person. Empty when signed out or the server is older; as they
/// were when it does not answer.
final mutesProvider = FutureProvider<Map<String, MuteState>>((ref) async {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return const {};
  final known = ref.read(_knownMutes);
  try {
    final list = await ref.read(safetyControlsProvider).muted();
    return known[me] = {for (final a in list) a.id: a.mute};
  } catch (_) {
    return known[me] ?? const {};
  }
});

/// People I hide my story from.
final storyHiddenProvider = FutureProvider<Set<String>>((ref) async {
  if (ref.watch(sessionUserIdProvider) == null) return const {};
  try {
    final list = await ref.read(safetyControlsProvider).storyHidden();
    return {for (final a in list) a.id};
  } catch (_) {
    return const {};
  }
});
