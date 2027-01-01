import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/router/app_router.dart' show AppRoutes;
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/feather_icon.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/settings_rows.dart';
import '../../profile/widgets/invite_sheet.dart';
import '../services/feather_service.dart';
import '../widgets/feather_sheets.dart';
import '../../../core/l10n/tr.dart';

/// "Өд": how many feathers I have, how to get more, and where they came from.
class FeathersScreen extends ConsumerWidget {
  const FeathersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final feathers = ref.watch(feathersProvider);
    final mine = feathers.valueOrNull;
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppHeader.title(
          title: tr('Өд'),
          fallbackLocation: AppRoutes.profile,
          actions: [
            if (mine != null)
              GlassIconButton(
                  icon: Icons.info_outline_rounded,
                  tooltip: tr('Өдийн дүрэм'),
                  onTap: () => showFeatherRules(context, mine.rules)),
          ]),
      body: feathers.when(
        skipLoadingOnRefresh: true,
        loading: () =>
            Center(child: OwlLoading(message: tr('Өдийг тоолж байна'))),
        error: (_, __) => Center(
            child: OwlLoading(
                state: OwlLoadingState.error,
                message: tr('Өдийг ачаалж чадсангүй'),
                onRetry: () => ref.invalidate(feathersProvider))),
        data: (data) => data == null
            ? EmptyState(
                icon: Icons.hourglass_empty_rounded,
                title: tr('Өд удахгүй нээгдэнэ'))
            : RefreshIndicator(
                // The colours every other pull-to-refresh of the app has.
                color: AppColors.accentText,
                backgroundColor: AppColors.bgElevated,
                onRefresh: () async {
                  ref.invalidate(feathersProvider);
                  try {
                    await ref.read(feathersProvider.future);
                  } catch (_) {
                    // The page shows the error with its own retry.
                  }
                },
                child: Center(
                    child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 640),
                        child: _Page(data))),
              ),
      ),
    );
  }
}

class _Page extends ConsumerWidget {
  final Feathers data;
  const _Page(this.data);

  Future<void> _code(BuildContext context, WidgetRef ref) async {
    await showFeatherCodeSheet(context, data);
    if (context.mounted) ref.invalidate(feathersProvider);
  }

  Future<void> _inviter(BuildContext context, WidgetRef ref) async {
    if (!await showInviterSheet(context) || !context.mounted) return;
    ref.invalidate(feathersProvider);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(InviterAnswer.ok.message)));
  }

  Future<void> _staff(BuildContext context, WidgetRef ref) async {
    final place = await showStaffSignInSheet(context);
    if (place == null || !context.mounted) return;
    ref.invalidate(feathersProvider);
    await context.push(AppRoutes.featherCode(place));
    // Signed out there, perhaps.
    ref.invalidate(feathersProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rules = data.rules;
    final places = [for (final place in data.partners) place.name].join(', ');
    final mine = [
      for (final place in data.partners)
        if (place.staff) place
    ];
    const between = SizedBox(height: AppSpacing.x6);
    const under = SizedBox(height: AppSpacing.x3);
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(AppSpacing.page, AppSpacing.x2,
          AppSpacing.page, AppSpacing.x8 + MediaQuery.paddingOf(context).bottom),
      children: [
        _Total(data),
        under,
        Text(
            data.enabled
                ? tr('Туршилтын үе: өд одоогоор мөнгө биш, туршилт дуусахад тэглэгдэнэ. Юунд хэрэглэхийг дараа зарлана.')
                : tr('Өд цуглуулах түр зогссон байна. Цуглуулсан өд тань хэвээрээ.'),
            style:
                AppTextStyles.bodySm.copyWith(color: AppColors.textSecondary)),
        if (data.canNameInviter) ...[
          between,
          SettingsCard(children: [
            SettingsRow(
                key: const ValueKey('feathers-inviter'),
                icon: Icons.waving_hand_outlined,
                title: tr('Хэн таныг урьсан бэ?'),
                subtitle: tr('Найзынхаа нэрийг бичвэл тэр танаас болж өд авна.'),
                onTap: () => _inviter(context, ref)),
          ]),
        ],
        if (data.enabled) ...[
          between,
          SettingsSectionLabel(tr('Өд цуглуулах')),
          under,
          SettingsCard(children: [
            SettingsRow(
                key: const ValueKey('feathers-invite'),
                icon: Icons.person_add_alt_1_outlined,
                title: tr('Найзаа урих'),
                subtitle:
                    tr('Найз тань {0} өөр өдөр ашиглахад өд орно.', [rules.friendDays]),
                trailing: _Plus(rules.invite),
                onTap: () => showInviteSheet(context)),
            if (data.partners.isNotEmpty) ...[
              const SettingsDivider(),
              SettingsRow(
                  key: const ValueKey('feathers-visit'),
                  icon: AppIcons.venue,
                  title: tr('Түнш газарт очих'),
                  subtitle: data.visitedTonight
                      ? tr('Өнөө шөнийн өдөө авсан. Маргааш дахин ирээрэй.')
                      : tr('{0}. Ажилтнаас кодоо асуугаад оруулна.', [places]),
                  trailing: data.visitedTonight
                      ? Icon(AppIcons.selected, color: AppColors.success)
                      : _Plus(rules.visit),
                  onTap:
                      data.visitedTonight ? null : () => _code(context, ref)),
              const SettingsDivider(),
              SettingsRow(
                  icon: Icons.add_a_photo_outlined,
                  title: tr('Тэндээс story, пост'),
                  subtitle:
                      tr('Кодоо оруулсан шөнөө газрыг нь байршлаар сонгож оруулна.'),
                  trailing: _Plus(rules.content)),
            ],
          ]),
        ],
        if (data.partners.isNotEmpty) ...[
          between,
          SettingsSectionLabel(tr('Ажилтанд')),
          under,
          SettingsCard(children: [
            for (final place in mine) ...[
              SettingsRow(
                  key: ValueKey('feathers-show-${place.ref}'),
                  icon: Icons.pin_outlined,
                  title: place.name,
                  subtitle: tr('Зочдод үзүүлэх кодоо нээх'),
                  onTap: () => context.push(AppRoutes.featherCode(place.ref))),
              const SettingsDivider(),
            ],
            SettingsRow(
                key: const ValueKey('feathers-staff-sign-in'),
                icon: Icons.login_rounded,
                title: tr('Ажилтнаар нэвтрэх'),
                subtitle: tr('Газрынхаа нэр, нууц үгээр'),
                onTap: () => _staff(context, ref)),
          ]),
        ],
        if (data.friends.isNotEmpty) ...[
          between,
          SettingsSectionLabel(tr('Урьсан найзууд')),
          under,
          SettingsCard(children: [
            for (final (i, friend) in data.friends.indexed) ...[
              if (i > 0) const SettingsDivider(),
              _FriendRow(friend),
            ],
          ]),
        ],
        between,
        SettingsSectionLabel(tr('Түүх')),
        under,
        if (data.entries.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.x4),
            child: Text(tr('Эхний өдөө цуглуулаарай.'),
                textAlign: TextAlign.center,
                style: AppTextStyles.bodyMd
                    .copyWith(color: AppColors.textSecondary)),
          )
        else
          SettingsCard(children: [
            for (final (i, entry) in data.entries.indexed) ...[
              if (i > 0) const SettingsDivider(),
              FeatherEntryRow(entry),
            ],
          ]),
      ],
    );
  }
}

/// The big number.
class _Total extends StatelessWidget {
  final Feathers data;
  const _Total(this.data);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(AppSpacing.x5),
        decoration: BoxDecoration(
            gradient: AppGradients.primary, borderRadius: AppRadii.lgR),
        child: Row(children: [
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('Миний өд'),
                  style: AppTextStyles.labelLg.copyWith(color: Colors.white)),
              const SizedBox(height: AppSpacing.x1),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(featherCount(data.total),
                    key: const ValueKey('feathers-total'),
                    style:
                        AppTextStyles.displayLg.copyWith(color: Colors.white)),
              ),
              if (data.waiting > 0) ...[
                const SizedBox(height: AppSpacing.x1),
                Text(
                    tr('{0} нь баталгаажихыг хүлээж байна', [featherCount(data.waiting)]),
                    style: AppTextStyles.bodySm.copyWith(color: Colors.white)),
              ],
            ]),
          ),
          const SizedBox(width: AppSpacing.x3),
          const FeatherIcon(size: 56, color: Colors.white),
        ]),
      );
}

/// "+500".
class _Plus extends StatelessWidget {
  final int amount;
  const _Plus(this.amount);

  @override
  Widget build(BuildContext context) => Text('+${featherCount(amount)}',
      style: AppTextStyles.labelLg.copyWith(color: AppColors.accentText));
}

class _FriendRow extends StatelessWidget {
  final FeatherFriend friend;
  const _FriendRow(this.friend);

  @override
  Widget build(BuildContext context) {
    final name = friend.username.isEmpty ? tr('Найз') : friend.username;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.x2),
      leading: AppAvatar(
          imageUrl: friend.avatarUrl, initial: name[0].toUpperCase(), size: 40),
      title: Text(name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyles.labelLg),
      subtitle: Text(
          friend.done
              ? tr('Идэвхтэй болсон')
              : friend.missed
                  ? tr('Хугацаандаа идэвхтэй болоогүй')
                  : tr('Идэвхтэй болохыг нь хүлээж байна'),
          style: AppTextStyles.bodySm.copyWith(color: AppColors.textSecondary)),
      trailing: friend.done
          ? Icon(AppIcons.selected, color: AppColors.success)
          : null,
      onTap: () => context.push('/creator/${friend.id}'),
    );
  }
}

String _day(DateTime? time) {
  if (time == null) return '';
  String two(int n) => '$n'.padLeft(2, '0');
  return '${time.year}.${two(time.month)}.${two(time.day)}';
}

/// One line of the book. [who] is for the admin list.
class FeatherEntryRow extends StatelessWidget {
  final FeatherEntry entry;
  final String? who;
  final VoidCallback? onTap;
  const FeatherEntryRow(this.entry, {super.key, this.who, this.onTap});

  @override
  Widget build(BuildContext context) {
    final place = entry.venue ?? tr('Түнш газар');
    final what = switch (entry.kind) {
      FeatherKind.invite => entry.friend == null
          ? tr('Найзаа урьсан')
          : tr('Найзаа урьсан: {0}', [entry.friend]),
      FeatherKind.visit => tr('{0}: очсон', [place]),
      FeatherKind.content => tr('{0}: story, пост', [place]),
    };
    final state = entry.voided
        ? tr('Цуцлагдсан')
        : entry.waiting
            ? tr('Баталгаажих: {0}', [_day(entry.countsFrom)])
            : tr('Баталгаажсан##Confirmed');
    return SettingsRow(
      icon: switch (entry.kind) {
        FeatherKind.invite => Icons.person_add_alt_1_outlined,
        FeatherKind.visit => AppIcons.venue,
        FeatherKind.content => Icons.add_a_photo_outlined,
      },
      title: who ?? what,
      subtitle: [if (who != null) what, _day(entry.at), state].join(' · '),
      onTap: onTap,
      trailing: Text('+${featherCount(entry.amount)}',
          style: AppTextStyles.labelLg.copyWith(
              color: entry.voided ? AppColors.textTertiary : AppColors.success,
              decoration: entry.voided ? TextDecoration.lineThrough : null)),
    );
  }
}

/// The way to my feathers from other pages (profile, invite). Nothing while
/// they load, when the server has none, or when it did not answer.
class FeatherCard extends ConsumerWidget {
  final EdgeInsetsGeometry padding;
  const FeatherCard({super.key, this.padding = EdgeInsets.zero});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mine = ref.watch(feathersProvider).valueOrNull;
    if (mine == null) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: Material(
        color: AppColors.bgElevated,
        borderRadius: AppRadii.mdR,
        child: InkWell(
          key: const ValueKey('feather-card'),
          borderRadius: AppRadii.mdR,
          onTap: () => context.push(AppRoutes.feathers),
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.x4),
            child: Row(children: [
              FeatherIcon(size: 24, color: AppColors.accentText),
              const SizedBox(width: AppSpacing.x3),
              Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr('{0} өд', [featherCount(mine.total)]),
                          style: AppTextStyles.labelLg),
                      const SizedBox(height: AppSpacing.x1),
                      Text(tr('Найзаа урьж цуглуулаарай'),
                          style: AppTextStyles.bodySm),
                    ]),
              ),
              const SizedBox(width: AppSpacing.x2),
              Icon(AppIcons.forward, color: AppColors.textTertiary, size: 22),
            ]),
          ),
        ),
      ),
    );
  }
}

/// On the page of a partner place: enter tonight's code here.
class PartnerPlaceCard extends ConsumerWidget {
  final String venueRef;
  const PartnerPlaceCard({super.key, required this.venueRef});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mine = ref.watch(feathersProvider).valueOrNull;
    final place = mine?.partner(venueRef);
    if (mine == null || place == null || !mine.enabled) {
      return const SizedBox.shrink();
    }
    final staff = place.staff, done = mine.visitedTonight && !staff;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.x3),
      child: SettingsCard(children: [
        SettingsRow(
          key: const ValueKey('partner-place'),
          icon: Icons.redeem_outlined,
          title: staff
              ? tr('Зочдод код үзүүлэх')
              : done
                  ? tr('Өнөө шөнийн өдөө авсан')
                  : tr('Энд ирээд {0} өд аваарай', [featherCount(mine.rules.visit)]),
          subtitle: staff
              ? tr('Өдийн түнш газар. Код минут тутам солигдоно.')
              : done
                  ? tr('Эндээсээ story, пост оруулбал +{0} өд.', [featherCount(mine.rules.content)])
                  : tr('Ажилтнаас кодоо асуугаад энд оруулна.'),
          onTap: done
              ? null
              : staff
                  ? () => context.push(AppRoutes.featherCode(venueRef))
                  : () async {
                      await showFeatherCodeSheet(context, mine);
                      if (context.mounted) ref.invalidate(feathersProvider);
                    },
        ),
      ]),
    );
  }
}
