import '../../../core/services/supabase_service.dart';
import '../../../core/services/legacy_rpc_fallback.dart';
import '../../../models/user_profile.dart';
import '../services/group_polls.dart';

/// Групп чатын үйлчилгээ — group_chats / group_members / group_messages
class GroupService {
  static final _groupIdPattern = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
      caseSensitive: false);

  /// Миний гишүүнээр орсон группүүд (сүүлийн мессежтэй хамт)
  static Future<List<Map<String, dynamic>>> myGroups(
      {required String ownerId}) async {
    if (SupabaseService.currentUser?.id != ownerId) return [];
    final me = ownerId;
    final rows = await SupabaseService.client
        .from('group_members')
        .select('group_id, group_chats!inner(id, name, created_by, created_at, photo_path)')
        .eq('user_id', me);
    final groups = <Map<String, dynamic>>[];
    for (final r in (rows as List).cast<Map<String, dynamic>>()) {
      final g = r['group_chats'] as Map<String, dynamic>?;
      if (g != null) groups.add(g);
    }
    // Сүүлийн мессежийг ГРУПП тус бүрээр (limit 1) авна.
    // Өмнө нь бүх группд нийт 60 мөр авдаг байсан тул нэг идэвхтэй групп
    // бусад группуудын сүүлийн мессежийг "залгидаг" байсан алдааг зассан.
    if (groups.isNotEmpty) {
      await Future.wait(groups.map((g) async {
        try {
          final last = await SupabaseService.client
              .from('group_messages')
              .select('body, created_at, sender_id, sender:profiles(username)')
              .eq('group_id', g['id'] as String)
              .order('created_at', ascending: false)
              .limit(1)
              .maybeSingle();
          g['last_msg'] = last?['body'];
          g['last_sender_id'] = last?['sender_id'];
          g['last_sender'] = (last?['sender'] as Map?)?['username'];
          g['last_at'] = last?['created_at'] ?? g['created_at'];
        } catch (_) {
          g['last_at'] = g['created_at'];
        }
      }));
      groups.sort((a, b) => (b['last_at'] as String? ?? '')
          .compareTo(a['last_at'] as String? ?? ''));
    }
    return groups;
  }

  /// Групп үүсгээд гишүүдийг нэмнэ. Амжилттай бол group id буцаана.
  /// create_group RPC транзакцаар (атомик) үүсгэнэ. Зөвхөн хуучин managed
  /// сервер RPC байхгүйг тодорхой мэдэгдсэн үед хоёр insert хийж, гишүүд
  /// орохгүй бол group_chats-ийг буцааж устгана. Серверийн татгалзлыг тойрохгүй.
  static Future<String?> createGroup(String name, List<String> memberIds,
      {bool Function()? isCurrent}) async {
    final me = SupabaseService.currentUser?.id;
    if (me == null) return null;
    bool canContinue() =>
        SupabaseService.currentUser?.id == me && (isCurrent?.call() ?? true);
    if (!canContinue()) return null;
    final members = {...memberIds, me}.toList(); // өөрийгөө заавал оруулна

    // 1) RPC — атомик
    try {
      final res = await SupabaseService.client.rpc('create_group', params: {
        'p_name': name,
        'p_member_ids': members,
      });
      if (!canContinue()) return null;
      // A UUID scalar is the RPC contract. Empty/malformed success must not
      // repeat a possibly completed transaction through direct inserts.
      return res is String && _groupIdPattern.hasMatch(res) ? res : null;
    } catch (error) {
      if (!canUseLegacyRpcFallback(error, rpcName: 'create_group')) return null;
    }

    // Never continue a legacy multi-request write in a different auth session.
    if (!canContinue()) return null;
    // 2) Fallback — compensating delete-тэй
    String? gid;
    try {
      final g = await SupabaseService.client
          .from('group_chats')
          .insert({'name': name, 'created_by': me})
          .select('id')
          .single();
      gid = g['id'] as String;
      if (!canContinue()) return null;
      await SupabaseService.client.from('group_members').insert([
        for (final uid in members) {'group_id': gid, 'user_id': uid},
      ]);
      return canContinue() ? gid : null;
    } catch (_) {
      // Гишүүд орж чадаагүй бол orphan группыг цэвэрлэнэ
      if (gid != null && canContinue()) {
        try {
          await SupabaseService.client
              .from('group_chats')
              .delete()
              .eq('id', gid);
        } catch (_) {}
      }
      return null;
    }
  }

  /// The group's name (a deep link brings none) and who made it: only that
  /// person can add members. Null when it cannot be read.
  static Future<({String? name, String? owner, String? photo})?> about(
      String groupId) async {
    try {
      final g = await SupabaseService.client
          .from('group_chats')
          .select('name, created_by, photo_path')
          .eq('id', groupId)
          .maybeSingle();
      return g == null
          ? null
          : (
              name: g['name'] as String?,
              owner: g['created_by'] as String?,
              photo: g['photo_path'] as String?
            );
    } catch (_) {
      return null;
    }
  }

  /// Группээс гарна (өөрийн group_members мөрийг устгана)
  static Future<bool> leaveGroup(String groupId) async {
    final me = SupabaseService.currentUser?.id;
    if (me == null) return false;
    try {
      await SupabaseService.client
          .from('group_members')
          .delete()
          .eq('group_id', groupId)
          .eq('user_id', me);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Группд шинэ гишүүд нэмнэ (аль хэдийн байгааг алгасна)
  static Future<bool> addMembers(String groupId, List<String> userIds) async {
    if (userIds.isEmpty) return true;
    try {
      await SupabaseService.client.from('group_members').upsert([
        for (final uid in userIds) {'group_id': groupId, 'user_id': uid},
      ], onConflict: 'group_id,user_id', ignoreDuplicates: true);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Группийн гишүүд (нэр, зурагтай). Null when they cannot be read.
  static Future<List<Map<String, dynamic>>?> members(String groupId) async {
    try {
      final rows = await SupabaseService.client
          .from('group_members')
          .select(
              'user_id, profiles!inner(id, username, full_name, avatar_url)')
          .eq('group_id', groupId);
      return [
        for (final r in (rows as List).cast<Map<String, dynamic>>())
          if (r['profiles'] != null)
            UserProfile.withShownName(r['profiles'] as Map<String, dynamic>)
      ];
    } catch (_) {
      return null;
    }
  }

  /// The names and pictures of [ids], for messages of people who are not in
  /// the list of members.
  static Future<List<Map<String, dynamic>>> people(List<String> ids) async {
    final rows = await SupabaseService.client
        .from('profiles')
        .select('id, username, full_name, avatar_url')
        .inFilter('id', ids)
        .timeout(_timeout);
    return rows.map(UserProfile.withShownName).toList();
  }

  /// [mediaPath] is a photo, video, voice message or file that was already
  /// uploaded to my folder of the private `chat` bucket.
  static Future<bool> sendMessage(String groupId, String body,
      {String? mediaPath, String? replyTo}) async {
    final me = SupabaseService.currentUser?.id;
    if (me == null) return false;
    try {
      await SupabaseService.client.from('group_messages').insert({
        'group_id': groupId,
        'sender_id': me,
        'body': body,
        if (mediaPath != null) 'media_path': mediaPath,
        if (replyTo != null) 'reply_to': replyTo,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  static const _timeout = Duration(seconds: 20);

  /// Up to when each other member has read the group.
  static Future<Map<String, DateTime>> seen(String groupId) async {
    final rows = await SupabaseService.client
        .rpc('group_seen', params: {'p_group': groupId}).timeout(_timeout);
    return {
      for (final row in (rows as List).cast<Map>())
        if (DateTime.tryParse('${row['read_at']}') case final at?)
          row['user_id'] as String: at
    };
  }

  /// My reaction, or null to take it back. Answers with everybody's.
  static Future<Map<String, dynamic>> react(
          String messageId, String? emoji) async =>
      Map<String, dynamic>.from(await SupabaseService.client.rpc(
          'react_to_group_message',
          params: {'p_message': messageId, 'p_emoji': emoji}).timeout(_timeout));

  static Future<void> unsend(String messageId) =>
      SupabaseService.client.rpc('unsend_group_message',
          params: {'p_message': messageId}).timeout(_timeout);

  static Future<void> rename(String groupId, String name) =>
      SupabaseService.client.rpc('rename_group',
          params: {'p_group': groupId, 'p_name': name}).timeout(_timeout);

  /// Takes a person out of a group I made, or back what they were asked.
  static Future<void> removeMember(String groupId, String userId) =>
      SupabaseService.client.rpc('remove_group_member',
          params: {'p_group': groupId, 'p_user': userId}).timeout(_timeout);

  /// [path] is a photo in my folder of the `chat` bucket; null takes it away.
  static Future<void> setPhoto(String groupId, String? path) =>
      SupabaseService.client.rpc('set_group_photo',
          params: {'p_group': groupId, 'p_path': path}).timeout(_timeout);

  static Future<void> mute(String groupId, bool muted) =>
      SupabaseService.client.rpc('mute_group',
          params: {'p_group': groupId, 'p_muted': muted}).timeout(_timeout);

  /// Out of the list and quiet, or back again (202701030101_spam_chats.sql).
  static Future<void> spam(String groupId, bool spam) =>
      SupabaseService.client.rpc('spam_group',
          params: {'p_group': groupId, 'p_spam': spam}).timeout(_timeout);

  /// Everything in the group was seen. Asked again with the next message, so
  /// a failure is not told.
  static Future<void> read(String groupId) async {
    try {
      await SupabaseService.client
          .rpc('read_group', params: {'p_group': groupId}).timeout(_timeout);
    } catch (_) {}
  }

  /// Sends a poll to the group; its message is written by the server.
  static Future<void> createPoll(String groupId, PollDraft draft) =>
      SupabaseService.client.rpc('create_group_poll', params: {
        'p_group': groupId,
        'p_question': draft.question,
        'p_options': draft.options,
        'p_multiple': draft.multiple,
      }).timeout(_timeout);

  static Future<List<GroupPoll>> polls(List<String> ids) async {
    final rows = await SupabaseService.client
        .rpc('group_polls_state', params: {'p_polls': ids}).timeout(_timeout);
    return (rows as List)
        .map(GroupPoll.fromJson)
        .whereType<GroupPoll>()
        .toList();
  }

  /// My choices replace the earlier ones; none takes my vote back.
  static Future<GroupPoll?> vote(String pollId, Set<int> choices) async =>
      GroupPoll.fromJson(await SupabaseService.client.rpc('vote_group_poll',
          params: {
            'p_poll': pollId,
            'p_options': choices.toList()..sort()
          }).timeout(_timeout));

  static Future<GroupPoll?> closePoll(String pollId) async =>
      GroupPoll.fromJson(await SupabaseService.client.rpc('close_group_poll',
          params: {'p_poll': pollId}).timeout(_timeout));
}
