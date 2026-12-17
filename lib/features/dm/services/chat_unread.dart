import '../../../core/services/supabase_service.dart';

/// Marks the newest message [partner] sent to [me] unread. Only that one:
/// marking them all made the badge count the whole chat.
Future<void> markChatUnread(
    {required String me, required String partner}) async {
  final rows = await SupabaseService.client
      .from('messages')
      .select('id')
      .eq('sender_id', partner)
      .eq('receiver_id', me)
      .order('created_at', ascending: false)
      .limit(1);
  final newest = (rows as List).firstOrNull as Map?;
  if (newest == null) return;
  await SupabaseService.client
      .from('messages')
      .update({'is_read': false})
      .eq('id', newest['id'] as String)
      .eq('receiver_id', me);
}
