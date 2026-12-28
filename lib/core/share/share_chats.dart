import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/discovery/services/discovery_service.dart';
import '../../features/dm/providers/group_provider.dart';
import '../../features/profile/services/block_report_service.dart';
import '../services/supabase_service.dart';
import '../l10n/tr.dart';

String get shareChatFailedText => tr('Илгээж чадсангүй');

/// Someone the user has a chat with, or a group, for the share sheet's row.
class ShareChat {
  const ShareChat(
      {required this.id,
      required this.name,
      this.avatarUrl,
      this.isGroup = false});

  final String id;
  final String name;

  /// The path of its picture for a group (GroupAvatar).
  final String? avatarUrl;
  final bool isGroup;
}

/// Loads the user's chats and sends a message into one. Tests swap it
/// through [shareChatsProvider].
class ShareChats {
  const ShareChats();

  static const _limit = 30;

  /// The newest chats and groups first, at most 30; empty when signed out or
  /// when they cannot load (the share sheet then just leaves the row out).
  Future<List<ShareChat>> recent() async {
    try {
      final client = SupabaseService.client;
      if (client.auth.currentUser == null) return const [];
      final me = client.auth.currentUser!.id;
      final asked = GroupService.myGroups(ownerId: me)
          .timeout(const Duration(seconds: 10))
          .catchError((Object _) => <Map<String, dynamic>>[]);
      // Their chat stays in my list, but nothing can be sent there.
      final blocked = BlockReportService.myBlockedIds()
          .timeout(const Duration(seconds: 10), onTimeout: () => {});
      final rows = await client
          .rpc('dm_conversations')
          .timeout(const Duration(seconds: 10));
      final unwritable = await blocked;
      final chats = <(String, ShareChat)>[
        for (final group in await asked)
          (
            '${group['last_at'] ?? ''}',
            ShareChat(
                id: group['id'] as String,
                name: group['name'] as String? ?? tr('Групп'),
                avatarUrl: group['photo_path'] as String?,
                isGroup: true)
          )
      ];
      for (final row in (rows as List).whereType<Map>()) {
        final id = row['partner_id'];
        if (id is! String || id.isEmpty || unwritable.contains(id)) continue;
        final name = row['partner_username'];
        chats.add((
          '${row['last_at'] ?? ''}',
          ShareChat(
              id: id,
              name: name is String ? name : '',
              avatarUrl: row['partner_avatar_url'] as String?)
        ));
      }
      chats.sort((a, b) => b.$1.compareTo(a.$1));
      return [for (final (_, chat) in chats.take(_limit)) chat];
    } catch (_) {
      return const [];
    }
  }

  /// [mediaPath] is a file in my own folder of the `chat` bucket.
  Future<void> send(ShareChat chat, String message,
      {String? mediaPath}) async {
    if (chat.isGroup) {
      if (!await GroupService.sendMessage(chat.id, message,
              mediaPath: mediaPath)
          .timeout(const Duration(seconds: 15))) {
        throw StateError('not sent');
      }
      return;
    }
    if (mediaPath == null) {
      return DiscoveryService()
          .send(chat.id, message)
          .timeout(const Duration(seconds: 15));
    }
    await SupabaseService.client.rpc('send_chat_message', params: {
      'p_receiver': chat.id,
      'p_body': message,
      'p_media_path': mediaPath,
      'p_reply': null,
    }).timeout(const Duration(seconds: 15));
  }
}

final shareChatsProvider = Provider<ShareChats>((ref) => const ShareChats());
