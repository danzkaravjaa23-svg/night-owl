import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/legacy_rpc_fallback.dart';
import '../../../core/services/supabase_service.dart';
import '../../../models/user_profile.dart';
import '../../auth/providers/auth_provider.dart';
import '../providers/group_provider.dart';
import '../../../core/l10n/tr.dart';

/// An invitation to a group that waits for my answer.
class GroupInvite {
  final String groupId;
  final String groupName;
  final String inviterId;

  /// The inviter's own name, or their username when they gave none.
  final String inviterName;
  final String? inviterAvatar;
  final int members;
  const GroupInvite({
    required this.groupId,
    required this.groupName,
    required this.inviterId,
    required this.inviterName,
    this.inviterAvatar,
    this.members = 0,
  });

  static GroupInvite? fromJson(Object? row) {
    if (row is! Map) return null;
    final group = row['group_id'], inviter = row['inviter_id'];
    if (group is! String || inviter is! String) return null;
    final name = (row['group_name'] as String?)?.trim() ?? '';
    final shown = UserProfile.nameToShow(row['inviter_username'] as String?,
        row['inviter_full_name'] as String?);
    return GroupInvite(
      groupId: group,
      groupName: name.isEmpty ? tr('Групп') : name,
      inviterId: inviter,
      inviterName: shown.isEmpty ? tr('Хэрэглэгч') : shown,
      inviterAvatar: row['inviter_avatar_url'] as String?,
      members: (row['member_count'] as num?)?.toInt() ?? 0,
    );
  }
}

/// What the maker reads after adding people: [added] joined, [invited] were
/// asked.
String addedMembersText(int added, int invited) {
  if (added > 0 && invited > 0) {
    return tr('{0} гишүүн нэмэгдлээ, {1} хүнд урилга илгээлээ', [added, invited]);
  }
  if (invited > 0) return tr('Урилга илгээлээ. Зөвшөөрвөл группт орно.');
  if (added > 0) return tr('Гишүүн нэмэгдлээ');
  return tr('Урилга аль хэдийн илгээгдсэн байна');
}

/// What the server said to my answer.
enum InviteAnswer { joined, declined, unavailable }

/// Being put into a group needs a yes: somebody who follows the maker joins
/// at once, everybody else is invited and answers here.
class GroupInvites {
  static const _timeout = Duration(seconds: 20);

  static Future<List<GroupInvite>> mine() async {
    final rows =
        await SupabaseService.client.rpc('my_group_invites').timeout(_timeout);
    return (rows as List)
        .map(GroupInvite.fromJson)
        .whereType<GroupInvite>()
        .toList();
  }

  static Future<InviteAnswer> answer(String groupId,
      {required bool accept}) async {
    final said = await SupabaseService.client.rpc('respond_group_invite',
        params: {'p_group': groupId, 'p_accept': accept}).timeout(_timeout);
    return switch (said) {
      'joined' => InviteAnswer.joined,
      'declined' => InviteAnswer.declined,
      _ => InviteAnswer.unavailable,
    };
  }

  /// Adds people to a group I made: [added] joined at once, [invited] were
  /// asked. Somebody already asked is counted in neither.
  static Future<({int added, int invited})> add(
      String groupId, List<String> userIds) async {
    if (userIds.isEmpty) return (added: 0, invited: 0);
    try {
      final said = await SupabaseService.client.rpc('add_group_members',
          params: {'p_group': groupId, 'p_user_ids': userIds});
      if (said is! Map) throw const FormatException('add_group_members');
      return (
        added: (said['added'] as num?)?.toInt() ?? 0,
        invited: (said['invited'] as num?)?.toInt() ?? 0,
      );
    } catch (error) {
      // A server from before invitations adds everybody itself.
      if (!canUseLegacyRpcFallback(error, rpcName: 'add_group_members')) {
        rethrow;
      }
    }
    if (!await GroupService.addMembers(groupId, userIds)) {
      throw StateError('add members');
    }
    return (added: userIds.length, invited: 0);
  }

  /// Whom I asked into this group and who has not joined. Empty when it
  /// cannot be read: the list is a courtesy, the members are what matters.
  static Future<List<Map<String, dynamic>>> waiting(String groupId) async {
    try {
      final rows = await SupabaseService.client
          .rpc('group_invited', params: {'p_group': groupId}).timeout(_timeout);
      return [
        for (final row in rows as List)
          if (row is Map && row['user_id'] is String)
            UserProfile.withShownName(
                {...Map<String, dynamic>.from(row), 'id': row['user_id']})
      ];
    } catch (_) {
      return const [];
    }
  }
}

/// My open invitations. Read again when the chat list reloads.
final groupInvitesProvider =
    FutureProvider.autoDispose<List<GroupInvite>>((ref) async {
  if (ref.watch(sessionUserIdProvider) == null) return const [];
  return GroupInvites.mine();
});
