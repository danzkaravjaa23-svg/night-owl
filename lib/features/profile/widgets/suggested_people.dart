import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';
import '../providers/follow_provider.dart';
import '../services/people_service.dart';
import '../../../core/l10n/tr.dart';

/// People the signed-in person does not follow yet, best guesses first.
final suggestedPeopleProvider =
    FutureProvider.autoDispose<List<SuggestedPerson>>((ref) async {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return const [];
  return ref.watch(peopleServiceProvider).suggestions(me);
});

/// Follows or unfollows; the answer is 'following', 'requested' or 'none'.
/// Replaced in tests.
final followActionProvider =
    Provider<Future<String> Function(String id, bool follow)>(
        (_) => (id, follow) => DiscoveryService().follow(id, follow));

/// A row of people to follow ("Танд санал болгох хүмүүс"). Shows nothing
/// while there is nobody to suggest, or when the list could not be loaded.
class SuggestedPeople extends ConsumerStatefulWidget {
  /// The title folds the row away and brings it back, and the phone
  /// remembers which: on a profile it stands above the posts.
  final bool foldable;

  /// Folded until the phone remembers something else.
  final bool folded;
  const SuggestedPeople(
      {super.key, this.foldable = false, this.folded = false});

  @override
  ConsumerState<SuggestedPeople> createState() => _SuggestedPeopleState();
}

class _SuggestedPeopleState extends ConsumerState<SuggestedPeople> {
  /// Taken away by hand, for as long as the app runs.
  static final _dismissed = <String>{};

  static const _foldedKey = 'suggested_people.folded';
  late bool _folded = widget.foldable && widget.folded;

  @override
  void initState() {
    super.initState();
    if (!widget.foldable) return;
    SharedPreferences.getInstance().then((prefs) {
      final kept = prefs.getBool(_foldedKey);
      if (mounted && kept != null) setState(() => _folded = kept);
    }, onError: (_) {});
  }

  void _fold() {
    setState(() => _folded = !_folded);
    final folded = _folded;
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setBool(_foldedKey, folded))
        .ignore();
  }

  final _status = <String, String>{};
  final _busy = <String>{};

  Future<void> _toggle(SuggestedPerson person) async {
    final id = person.id;
    if (!_busy.add(id)) return;
    setState(() {});
    final follow = (_status[id] ?? 'none') == 'none';
    try {
      final status = await ref.read(followActionProvider)(id, follow);
      if (!mounted) return;
      _status[id] = status;
      ref.invalidate(followProvider(id));
      ref.invalidate(followCountsProvider(id));
      ref.invalidate(currentProfileProvider);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('Дагаж чадсангүй. Дахин оролдоно уу.'))));
      }
    } finally {
      _busy.remove(id);
      if (mounted) setState(() {});
    }
  }

  Widget _card(SuggestedPerson person) {
    final id = person.id;
    final status = _status[id] ?? 'none';
    final name = person.shownName;
    final busy = _busy.contains(id);
    return Container(
      key: ValueKey('suggested-$id'),
      width: 152,
      margin: const EdgeInsets.only(right: AppSpacing.x2),
      decoration: BoxDecoration(
          color: AppColors.bgSurface,
          borderRadius: BorderRadius.circular(AppRadii.md)),
      child: Stack(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.x3, AppSpacing.x4, AppSpacing.x3, AppSpacing.x3),
          child: Column(children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => context.push('/creator/$id'),
              child: Column(children: [
                AppAvatar(
                    imageUrl: person.profile['avatar_url'] as String?,
                    initial: name.isEmpty ? '?' : name[0].toUpperCase(),
                    size: 60),
                const SizedBox(height: AppSpacing.x2),
                Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.labelMd.copyWith(
                        color: AppColors.textPrimary,
                        fontWeight: FontWeight.w700)),
                Text(person.reason,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyXs
                        .copyWith(color: AppColors.textSecondary)),
              ]),
            ),
            const Spacer(),
            const SizedBox(height: AppSpacing.x2),
            if (status == 'none')
              GradientButton(
                  label: person.followsMe ? tr('Буцааж дагах') : tr('Дагах'),
                  size: GradientButtonSize.sm,
                  busy: busy,
                  onPressed: () => _toggle(person))
            else
              OutlineButton(
                  label: status == 'requested' ? tr('Хүсэлттэй') : tr('Дагасан'),
                  size: GradientButtonSize.sm,
                  onPressed: busy ? null : () => _toggle(person)),
          ]),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: Semantics(
            button: true,
            label: tr('Санал болгохоос хасах'),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _dismissed.add(id)),
              child: SizedBox(
                  width: 40,
                  height: 40,
                  child: Center(
                      child: SculptedIcon(AppIcons.close,
                          size: 14, color: AppColors.textTertiary))),
            ),
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final people = [
      for (final person in ref.watch(suggestedPeopleProvider).valueOrNull ??
          const <SuggestedPerson>[])
        if (!_dismissed.contains(person.id)) person
    ];
    if (people.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.x5),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          key: const ValueKey('suggested-people-title'),
          onTap: widget.foldable ? _fold : null,
          child: Padding(
            padding: AppSpacing.pageH,
            child: Row(children: [
              Expanded(
                  child: Text(tr('Танд санал болгох хүмүүс'),
                      style: AppTextStyles.h3)),
              if (widget.foldable)
                Icon(
                    _folded
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_up_rounded,
                    semanticLabel: _folded ? tr('Дэлгэх') : tr('Хураах##Collapse'),
                    color: AppColors.textSecondary),
            ]),
          ),
        ),
        if (!_folded) const SizedBox(height: AppSpacing.x3),
        if (!_folded)
          SingleChildScrollView(
            key: const ValueKey('suggested-people'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.only(left: AppSpacing.page, right: 12),
            child: IntrinsicHeight(
              child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [for (final person in people) _card(person)]),
            ),
          ),
      ]),
    );
  }
}
