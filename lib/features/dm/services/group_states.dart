import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';

/// What the server keeps for me about one group.
typedef GroupState = ({int unread, bool muted, bool spam});

/// My groups with something unread, with their notices off or among the spam,
/// by group id.
/// Live: the server writes my row when somebody else writes in the group
/// (202612230110_group_chats.sql). Nobody else can read it.
final groupStatesProvider = StreamProvider<Map<String, GroupState>>((ref) {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return const Stream.empty();
  final out = StreamController<Map<String, GroupState>>();
  Timer? retry;
  // As the messages do: what is known stays, and it is joined again shortly.
  void resubscribe() {
    retry ??= Timer(const Duration(seconds: 5), ref.invalidateSelf);
  }

  final sub = SupabaseService.client
      .from('group_chat_state')
      .stream(primaryKey: ['group_id', 'user_id'])
      .eq('user_id', me)
      .listen(
          (rows) => out.add({
                for (final row in rows)
                  row['group_id'] as String: (
                    unread: (row['unread'] as num?)?.toInt() ?? 0,
                    muted: row['muted_at'] != null,
                    spam: row['spam_at'] != null
                  )
              }),
          onError: (_) => resubscribe(),
          onDone: resubscribe);
  ref.onDispose(() {
    retry?.cancel();
    sub.cancel();
    out.close();
  });
  return out.stream;
});

/// Unread messages of the groups I did not mute, for the Messages tab.
final unreadGroupCountProvider = Provider<int>((ref) {
  if (ref.watch(sessionUserIdProvider) == null) return 0;
  final states = ref.watch(groupStatesProvider);
  if (states.isReloading || !states.hasValue) return 0;
  return states.requireValue.values
      .where((state) => !state.muted)
      .fold(0, (sum, state) => sum + state.unread);
});
