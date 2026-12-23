import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../models/user_profile.dart';
import '../../profile/services/block_report_service.dart';
import '../../../core/l10n/tr.dart';

/// What a like count belongs to: the table its likes are in.
enum LikeTarget {
  /// Feed posts and reels (a reel is a post with one video).
  post('likes', 'post_id'),
  comment('comment_likes', 'comment_id');

  const LikeTarget(this.table, this.idColumn);
  final String table;
  final String idColumn;
}

/// One page of the people who liked [id], newest first. [rows] is how many
/// likes the server sent, so the list knows whether more follow even when
/// some of them have no profile to show.
typedef LikersPage = ({List<UserProfile> people, int rows});
typedef LikersLoader = Future<LikersPage> Function(LikeTarget target, String id,
    {required int offset, required int limit});

/// Reads the likes the signed-in person may see: the server only answers for
/// posts and comments they can open.
Future<LikersPage> loadLikers(LikeTarget target, String id,
    {required int offset, required int limit}) async {
  final rows = await SupabaseService.client
      .from(target.table)
      .select('user_id, created_at, profiles!user_id '
          '(id, username, full_name, avatar_url, is_verified, is_banned)')
      .eq(target.idColumn, id)
      .order('created_at', ascending: false)
      .order('user_id')
      .range(offset, offset + limit - 1)
      .timeout(const Duration(seconds: 12));
  return (
    people: [
      for (final row in rows)
        if (row['profiles'] case final Map<String, dynamic> profile)
          UserProfile.fromJson(profile),
    ],
    rows: rows.length,
  );
}

/// Shows who liked [id] (a long press on a like count, as on Instagram) and
/// returns the chosen person's id, or null when the sheet was closed.
///
/// [dark] is for the always-dark screens (reels, the full-screen viewer).
Future<String?> showLikersSheet(
    BuildContext context, LikeTarget target, String id,
    {bool dark = false, LikersLoader loader = loadLikers}) {
  HapticFeedback.mediumImpact();
  return showAppSheet<String>(
    context: context,
    dark: dark,
    builder: (_) => LikersSheet(target: target, id: id, loader: loader),
  );
}

/// [showLikersSheet], then the chosen person's profile on top of this page.
Future<void> openLikers(BuildContext context, LikeTarget target, String id,
    {bool dark = false, LikersLoader loader = loadLikers}) async {
  final person =
      await showLikersSheet(context, target, id, dark: dark, loader: loader);
  if (person != null && context.mounted) context.push('/creator/$person');
}

class LikersSheet extends ConsumerStatefulWidget {
  final LikeTarget target;
  final String id;
  final LikersLoader loader;
  const LikersSheet(
      {super.key,
      required this.target,
      required this.id,
      this.loader = loadLikers});

  static const pageSize = 50;

  @override
  ConsumerState<LikersSheet> createState() => _LikersSheetState();
}

class _LikersSheetState extends ConsumerState<LikersSheet> {
  final _people = <UserProfile>[];
  final _shown = <String>{};
  int _offset = 0;
  bool _loading = false;
  bool _more = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading || !_more) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      // People this account blocked stay out of sight here too.
      final blocked = await ref.read(blockedIdsProvider.future);
      final page = await widget.loader(widget.target, widget.id,
          offset: _offset, limit: LikersSheet.pageSize);
      if (!mounted) return;
      setState(() {
        _offset += page.rows;
        _more = page.rows == LikersSheet.pageSize;
        for (final person in page.people) {
          // A like added meanwhile moves the pages, so one can come twice.
          if (person.isBanned ||
              blocked.contains(person.id) ||
              !_shown.add(person.id)) {
            continue;
          }
          _people.add(person);
        }
        _loading = false;
      });
      // Nobody of this page can be shown: look further by itself.
      if (_people.isEmpty) _load();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height;
    return SizedBox(
      height: (height * .62).clamp(320.0, height),
      child: Column(children: [
        AppSheetHeader(title: tr('Лайк дарсан хүмүүс'), showClose: true),
        Expanded(child: _body()),
      ]),
    );
  }

  Widget _body() {
    if (_people.isEmpty) {
      if (_failed) return _failure();
      if (!_loading && !_more) return _empty();
      return const _LikersSkeleton();
    }
    return ListView.builder(
      padding: EdgeInsets.only(
          bottom: MediaQuery.paddingOf(context).bottom + AppSpacing.x4),
      itemCount: _people.length + (_more || _failed ? 1 : 0),
      itemBuilder: (_, i) {
        if (i < _people.length) return _PersonRow(person: _people[i]);
        if (_failed) {
          return Center(
              child: TextButton(
                  onPressed: _load, child: Text(tr('Дахин оролдох'))));
        }
        // Reached the end of the loaded rows: bring the next page.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _load();
        });
        return const Padding(
            padding: EdgeInsets.all(AppSpacing.x4),
            child: Center(
                child: SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))));
      },
    );
  }

  Widget _empty() => _Message(
      icon: AppIcons.like,
      text: widget.target == LikeTarget.comment
          ? tr('Энэ сэтгэгдэлд лайк алга байна')
          : tr('Одоогоор лайк алга байна'));

  Widget _failure() => _Message(
        icon: Icons.cloud_off_outlined,
        text: tr('Жагсаалтыг ачаалж чадсангүй'),
        action: GradientButton(
            label: tr('Дахин оролдох'),
            size: GradientButtonSize.sm,
            fullWidth: false,
            onPressed: _load),
      );
}

// The sheet can be dark in the Day theme (reels), so its colours follow the
// sheet's own Theme and not the app's mode.
bool _isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;
Color _primary(BuildContext context) =>
    _isDark(context) ? AppColors.textPrimaryDark : AppColors.textPrimaryLight;
Color _secondary(BuildContext context) => _isDark(context)
    ? AppColors.textSecondaryDark
    : AppColors.textSecondaryLight;

class _PersonRow extends StatelessWidget {
  final UserProfile person;
  const _PersonRow({required this.person});

  @override
  Widget build(BuildContext context) {
    final dark = _isDark(context);
    final username = (person.username ?? '').replaceAll('@', '').trim();
    final name = (person.name ?? '').trim();
    return InkWell(
      onTap: () => Navigator.of(context).pop(person.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.page, vertical: AppSpacing.x2),
        child: Row(children: [
          AppAvatar(
              imageUrl: person.avatarUrl,
              initial: username.isEmpty ? '?' : username[0].toUpperCase(),
              size: 44,
              onDark: dark),
          const SizedBox(width: AppSpacing.x3),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Flexible(
                    child: Text(username.isEmpty ? tr('Хэрэглэгч') : username,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.labelLg
                            .copyWith(color: _primary(context))),
                  ),
                  if (person.isVerified) ...[
                    const SizedBox(width: AppSpacing.x1),
                    Icon(Icons.verified_rounded,
                        semanticLabel: tr('Баталгаажсан'),
                        color: dark
                            ? AppColors.neonCyanDark
                            : AppColors.neonCyanLight,
                        size: 15),
                  ],
                ]),
                if (name.isNotEmpty)
                  Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySm
                          .copyWith(color: _secondary(context))),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final IconData icon;
  final String text;
  final Widget? action;
  const _Message({required this.icon, required this.text, this.action});

  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.page),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 44, color: _secondary(context)),
            const SizedBox(height: AppSpacing.x3),
            Text(text,
                textAlign: TextAlign.center,
                style:
                    AppTextStyles.bodyMd.copyWith(color: _secondary(context))),
            if (action != null) ...[
              const SizedBox(height: AppSpacing.x4),
              action!,
            ],
          ]),
        ),
      );
}

class _LikersSkeleton extends StatelessWidget {
  const _LikersSkeleton();

  @override
  Widget build(BuildContext context) {
    final fill =
        _isDark(context) ? AppColors.bgSurfaceDark : AppColors.bgSurfaceLight;
    Widget bar(double width) => Container(
        width: width,
        height: 11,
        decoration: BoxDecoration(
            color: fill, borderRadius: BorderRadius.circular(AppRadii.sm)));
    return Semantics(
      label: tr('Ачаалж байна'),
      child: ListView.builder(
        physics: const NeverScrollableScrollPhysics(),
        itemCount: 6,
        itemBuilder: (_, __) => Padding(
          padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.page, vertical: AppSpacing.x2),
          child: Row(children: [
            Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: fill, shape: BoxShape.circle)),
            const SizedBox(width: AppSpacing.x3),
            Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              bar(120),
              const SizedBox(height: AppSpacing.x2),
              bar(72),
            ]),
          ]),
        ),
      ),
    );
  }
}
