import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';

/// Server calls for muting one chat (202612120003_chat_mute.sql).
class ChatMuteApi {
  const ChatMuteApi();

  /// Partners whose chat I muted.
  Future<Set<String>> load() async {
    final rows = await SupabaseService.client
        .rpc('my_chat_state')
        .timeout(const Duration(seconds: 10));
    return mutedPartnersOf(rows);
  }

  Future<void> setMuted(String partnerId, bool muted) =>
      SupabaseService.client.rpc('mute_chat', params: {
        'p_partner': partnerId,
        'p_muted': muted,
      }).timeout(const Duration(seconds: 10));
}

/// The partners marked muted in `my_chat_state` rows (older servers send no
/// `muted_at`, so nothing is muted there).
Set<String> mutedPartnersOf(Object? rows) => {
      if (rows is List)
        for (final r in rows)
          if (r is Map && r['muted_at'] != null && r['partner_id'] is String)
            r['partner_id'] as String
    };

final chatMuteApiProvider = Provider<ChatMuteApi>((_) => const ChatMuteApi());

/// Chats whose message notifications I turned off: the server sends no push
/// for that person's messages and the app does not chime for them, but the
/// messages still arrive and show as unread. Calls still ring. The other
/// person is never told.
class MutedChats extends StateNotifier<Set<String>> {
  final ChatMuteApi _api;

  /// Bumped by every local change, so a load that started earlier cannot
  /// overwrite a mute the person just set.
  int _changes = 0;

  MutedChats(this._api, {bool load = true}) : super(const {}) {
    if (load) refresh();
  }

  Future<void> refresh() async {
    final startedAt = _changes;
    try {
      final found = await _api.load();
      if (mounted && startedAt == _changes) state = found;
    } catch (_) {/* older backend or offline: keep what is known */}
  }

  /// Takes the mutes from `my_chat_state` rows another screen just loaded.
  void absorb(Object? rows) {
    if (!mounted || rows is! List) return;
    _changes++;
    state = mutedPartnersOf(rows);
  }

  bool isMuted(String partnerId) => state.contains(partnerId);

  /// Mutes or unmutes [partnerId]'s chat. Returns false when the server
  /// refused; the previous state comes back then.
  Future<bool> setMuted(String partnerId, bool muted) async {
    final before = state;
    _changes++;
    state = muted ? {...state, partnerId} : ({...state}..remove(partnerId));
    try {
      await _api.setMuted(partnerId, muted);
      return true;
    } catch (_) {
      if (mounted) {
        _changes++;
        state = before;
      }
      return false;
    }
  }
}

final mutedChatsProvider =
    StateNotifierProvider<MutedChats, Set<String>>((ref) {
  final me = ref.watch(sessionUserIdProvider);
  return MutedChats(ref.watch(chatMuteApiProvider), load: me != null);
});
