import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../../core/services/screen_cache.dart';
import '../../../core/services/supabase_service.dart';

/// The chats I pinned, archived, muted, deleted or put among the spam: the rows of
/// `my_chat_state` by partner.
typedef ChatStates = Map<String, Map<String, dynamic>>;

/// The last answer, in memory like the messages of a chat opened before. On a
/// weak signal it keeps deleted and archived chats where they belong.
final _last = ScreenCache<ChatStates>(capacity: 2);

String? _key(String me) => ScreenCache.key(me, 'chat-states');

/// What account [me] was told last; null before the first answer.
ChatStates? knownChatStates(String me) => _last.get(_key(me));

/// Asks the server again; [onRows] gets its rows as they came.
Future<ChatStates> loadChatStates(
    String me, void Function(Object? rows) onRows) async {
  Object? rows;
  try {
    rows = await SupabaseService.client
        .rpc('my_chat_state')
        // Only the first answer is worth a long wait.
        .timeout(Duration(seconds: knownChatStates(me) == null ? 20 : 8));
  } on PostgrestException catch (error) {
    // A server from before pins and deleted chats has none of them.
    if (error.code != 'PGRST202') rethrow;
  }
  onRows(rows);
  final states = {
    if (rows is List)
      for (final row in rows.cast<Map<String, dynamic>>())
        row['partner_id'] as String: row
  };
  // Signed out meanwhile: nothing of that account stays in memory.
  if (SupabaseService.currentUser?.id == me) _last.put(_key(me), states);
  return states;
}

/// A change the server has just accepted, in case it cannot be asked next.
void noteChatState(String me, String partner,
    {bool? pinned, bool? archived, bool? spam, bool hide = false}) {
  final known = knownChatStates(me);
  if (known == null) return;
  final now = DateTime.now().toUtc().toIso8601String();
  _last.put(_key(me), {
    ...known,
    partner: {
      ...?known[partner],
      'partner_id': partner,
      // The server takes the pin off a chat that is put away or deleted.
      if (pinned != null || archived == true || spam == true || hide)
        'pinned_at': pinned == true ? now : null,
      if (archived != null) 'archived_at': archived ? now : null,
      if (spam != null) ...{
        'spam_at': spam ? now : null,
        'muted_at': spam ? now : null,
        'archived_at': null,
      },
      if (hide) 'hidden_at': now,
    },
  });
}
