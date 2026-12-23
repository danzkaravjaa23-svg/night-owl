import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/discovery/services/discovery_service.dart';
import '../services/supabase_service.dart';
import '../l10n/tr.dart';

String get shareChatFailedText => tr('Илгээж чадсангүй');

/// Someone the user has a chat with, for the share sheet's chats row.
class ShareChat {
  const ShareChat({required this.id, required this.name, this.avatarUrl});

  final String id;
  final String name;
  final String? avatarUrl;
}

/// Loads the user's chats and sends a message into one. Tests swap it
/// through [shareChatsProvider].
class ShareChats {
  const ShareChats();

  static const _limit = 30;

  /// The newest chats first, at most 30; empty when signed out or when they
  /// cannot load (the share sheet then just leaves the row out).
  Future<List<ShareChat>> recent() async {
    try {
      final client = SupabaseService.client;
      if (client.auth.currentUser == null) return const [];
      final rows = await client
          .rpc('dm_conversations')
          .timeout(const Duration(seconds: 10));
      final chats = <ShareChat>[];
      for (final row in (rows as List).whereType<Map>()) {
        final id = row['partner_id'];
        if (id is! String || id.isEmpty) continue;
        final name = row['partner_username'];
        chats.add(ShareChat(
            id: id,
            name: name is String ? name : '',
            avatarUrl: row['partner_avatar_url'] as String?));
        if (chats.length == _limit) break;
      }
      return chats;
    } catch (_) {
      return const [];
    }
  }

  Future<void> send(String partnerId, String message) => DiscoveryService()
      .send(partnerId, message)
      .timeout(const Duration(seconds: 15));
}

final shareChatsProvider = Provider<ShareChats>((ref) => const ShareChats());
