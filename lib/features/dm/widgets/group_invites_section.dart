import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../services/group_invites.dart';
import '../../../core/l10n/tr.dart';

/// The groups I am asked to join, in the chat list above the chats. Nothing
/// is shown while there are none, or when they cannot be read.
class GroupInvitesSection extends ConsumerStatefulWidget {
  /// I joined a group: the chat list has a new row.
  final VoidCallback onJoined;
  const GroupInvitesSection({super.key, required this.onJoined});

  @override
  ConsumerState<GroupInvitesSection> createState() =>
      _GroupInvitesSectionState();
}

class _GroupInvitesSectionState extends ConsumerState<GroupInvitesSection> {
  /// The group whose answer is on its way.
  String? _busy;

  Future<void> _answer(GroupInvite invite, bool accept) async {
    if (_busy != null) return;
    setState(() => _busy = invite.groupId);
    InviteAnswer? said;
    try {
      said = await GroupInvites.answer(invite.groupId, accept: accept);
    } catch (_) {
      said = null;
    }
    if (!mounted) return;
    setState(() => _busy = null);
    // Also after a failure: somebody else may have answered or withdrawn it.
    ref.invalidate(groupInvitesProvider);
    if (said == InviteAnswer.joined) {
      widget.onJoined();
      context.push(
          '/group/${invite.groupId}?name=${Uri.encodeComponent(invite.groupName)}');
    } else if (said != InviteAnswer.declined) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(said == null
              ? tr('Хариу илгээж чадсангүй. Дахин оролдоно уу.')
              : tr('Энэ группт нэгдэх боломжгүй болсон байна.'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final invites = ref.watch(groupInvitesProvider).valueOrNull ?? const [];
    if (invites.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.page, AppSpacing.x6, AppSpacing.page, AppSpacing.x2),
          child: Text(tr('Группийн урилга'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.labelLg.copyWith(
                  color: AppColors.textPrimary, fontWeight: FontWeight.w700))),
      for (final invite in invites)
        _InviteRow(
            key: ValueKey('group-invite-${invite.groupId}'),
            invite: invite,
            busy: _busy == invite.groupId,
            enabled: _busy == null,
            onAnswer: (accept) => _answer(invite, accept)),
    ]);
  }
}

class _InviteRow extends StatelessWidget {
  final GroupInvite invite;
  final bool busy;
  final bool enabled;
  final ValueChanged<bool> onAnswer;
  const _InviteRow(
      {super.key,
      required this.invite,
      required this.busy,
      required this.enabled,
      required this.onAnswer});

  @override
  Widget build(BuildContext context) {
    final people = invite.members > 0 ? tr(' · {0} гишүүн', [invite.members]) : '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.page, AppSpacing.x2, AppSpacing.x2, AppSpacing.x2),
      child: Row(children: [
        // Who asks: a group that I am not in has no face of its own yet.
        AppAvatar(
            imageUrl: invite.inviterAvatar,
            initial: invite.inviterName.characters.first.toUpperCase(),
            size: 48),
        const SizedBox(width: AppSpacing.x3),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(invite.groupName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  AppTextStyles.labelLg.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: AppSpacing.x1),
          Text(tr('{0} урьсан{1}', [invite.inviterName, people]),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodySm
                  .copyWith(color: AppColors.textSecondary)),
        ])),
        const SizedBox(width: AppSpacing.x2),
        FilledButton(
            key: ValueKey('group-invite-join-${invite.groupId}'),
            onPressed: enabled ? () => onAnswer(true) : null,
            child: busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : Text(tr('Нэгдэх'))),
        IconButton(
            key: ValueKey('group-invite-decline-${invite.groupId}'),
            tooltip: tr('Татгалзах'),
            onPressed: enabled ? () => onAnswer(false) : null,
            icon: Icon(AppIcons.close, color: AppColors.textSecondary)),
      ]),
    );
  }
}
