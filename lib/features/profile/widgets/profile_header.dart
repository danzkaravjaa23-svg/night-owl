import '../../../core/widgets/authorized_media.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../models/user_profile.dart';
import '../../../core/l10n/tr.dart';

/// The top of a profile, mine and everybody else's: the cover with its
/// buttons, the picture beside the counts, the name, the words and [buttons].
class ProfileHeader extends StatelessWidget {
  final UserProfile profile;
  final Widget avatar;
  final bool coverBusy;

  /// On the cover: at its left end (or [onBack]) and at its right end.
  final Widget? leading;
  final VoidCallback? onBack;
  final List<Widget> actions;

  /// Null where the cover cannot be changed.
  final VoidCallback? onEditCover;

  /// Under the words: who of my people follow them.
  final Widget? note;

  /// Side by side; one under another on a narrow phone with large text.
  final List<Widget> buttons;

  /// A small button at the end of [buttons].
  final Widget? extra;
  final VoidCallback onFollowers;
  final VoidCallback onFollowing;

  const ProfileHeader({
    super.key,
    required this.profile,
    required this.avatar,
    this.leading,
    this.onBack,
    this.actions = const [],
    this.onEditCover,
    this.note,
    required this.buttons,
    this.extra,
    required this.onFollowers,
    required this.onFollowing,
    this.coverBusy = false,
  });

  @override
  Widget build(BuildContext context) {
    final username =
        (profile.username?.trim() ?? '').replaceFirst(RegExp(r'^@+'), '');
    final name = profile.name?.trim() ?? '';
    final bio = profile.bio?.trim() ?? '';
    final title = name.isNotEmpty
        ? name
        : username.isNotEmpty
            ? '@$username'
            : tr('Профайл');
    final coverHeight = 140 + MediaQuery.paddingOf(context).top;
    final cover = _ProfileCover(url: profile.coverUrl, busy: coverBusy);
    final avatarFrame = Container(
        width: 96,
        height: 96,
        decoration: BoxDecoration(shape: BoxShape.circle, boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: .12),
              blurRadius: 16,
              offset: const Offset(0, 6))
        ]),
        child: avatar);
    // No entrance of its own: it comes with the page.
    return ColoredBox(
            color: AppColors.bgBase,
            child: Stack(children: [
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                SizedBox(
                  // Reserve less height so the avatar overlaps the cover's lower edge.
                  height: coverHeight - 24,
                  child: Stack(clipBehavior: Clip.none, children: [
                    Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: coverHeight,
                        // The cover is a picture with white controls on it
                        // in both themes: the clock and battery above it
                        // are white too (they were dark on dark by day).
                        // Not on the web, where this would change the
                        // page's theme colour.
                        child: kIsWeb
                            ? cover
                            : AnnotatedRegion<SystemUiOverlayStyle>(
                                value: SystemUiOverlayStyle.light.copyWith(
                                    statusBarColor: Colors.transparent),
                                child: cover)),
                    // Нүүр зураг дээрх нэгдсэн толгой (DS-06): status bar-ыг
                    // өөрөө тооцож, медиа дээр шилэн товчтой.
                    Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: AppHeader.media(
                            title: username.isEmpty ? null : username,
                            centerTitle: true,
                            scrim: true,
                            leading: leading,
                            onBack: onBack,
                            actions: actions)),
                  ]),
                ),
                Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          LayoutBuilder(builder: (context, constraints) {
                            final stats = Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                      child: _ProfileStat(
                                          count: profile.postsCount,
                                          label: profile.postsCount == 1
                                              ? tr('Пост##Post')
                                              : tr('Пост'))),
                                  Expanded(
                                      child: _ProfileStat(
                                          count: profile.followersCount,
                                          label: profile.followersCount == 1
                                              ? tr('Дагагч##one')
                                              : tr('Дагагч'),
                                          onPressed: onFollowers)),
                                  Expanded(
                                      child: _ProfileStat(
                                          count: profile.followingCount,
                                          label: tr('Дагаж буй'),
                                          onPressed: onFollowing)),
                                ]);
                            if (constraints.maxWidth < 360 &&
                                MediaQuery.textScalerOf(context).scale(19) >
                                    24) {
                              return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    avatarFrame,
                                    const SizedBox(height: 10),
                                    stats
                                  ]);
                            }
                            return Row(children: [
                              avatarFrame,
                              const SizedBox(width: 12),
                              Expanded(child: stats)
                            ]);
                          }),
                          const SizedBox(height: 12),
                          Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                // Instagram-style name: 15 px Montserrat Bold
                                // (h3 token at w700, DS-04).
                                Flexible(
                                    child: Text(title,
                                        style: AppTextStyles.h3.copyWith(
                                            fontWeight: FontWeight.w700,
                                            height: 1.3))),
                                if (profile.isVerified) ...[
                                  const SizedBox(width: 6),
                                  Padding(
                                      padding: const EdgeInsets.only(top: 3),
                                      child: Tooltip(
                                          message: tr('Баталгаажсан профайл'),
                                          child: Icon(Icons.verified,
                                              color: AppColors.accentText,
                                              size: 18))),
                                ],
                              ]),
                          if (bio.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Text(bio,
                                style: AppTextStyles.bodyMd.copyWith(
                                    color: AppColors.textSecondary,
                                    height: 1.5)),
                          ],
                          if (profile.interests.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Wrap(spacing: 8, runSpacing: 8, children: [
                              for (final interest in profile.interests)
                                Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 12, vertical: 7),
                                    decoration: BoxDecoration(
                                        color: AppColors.silver
                                            .withValues(alpha: .08),
                                        borderRadius: BorderRadius.circular(
                                            AppRadii.pill)),
                                    child: Text(interest,
                                        style: TextStyle(
                                            color: AppColors.textSecondary,
                                            fontSize: 12,
                                            height: 1.3))),
                            ]),
                          ],
                          if (note != null) ...[
                            const SizedBox(height: 10),
                            note!,
                          ],
                          const SizedBox(height: 14),
                          LayoutBuilder(builder: (context, constraints) {
                            if (constraints.maxWidth < 360 &&
                                MediaQuery.textScalerOf(context).scale(13) >
                                    17) {
                              return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (final button in [
                                      ...buttons,
                                      if (extra != null) extra!
                                    ])
                                      Padding(
                                          padding:
                                              const EdgeInsets.only(top: 8),
                                          child: button),
                                  ]);
                            }
                            return Row(children: [
                              for (final (i, button) in buttons.indexed) ...[
                                if (i > 0) const SizedBox(width: 6),
                                Expanded(child: button),
                              ],
                              if (extra != null) ...[
                                const SizedBox(width: 6),
                                extra!,
                              ],
                            ]);
                          }),
                        ])),
              ]),
              // Keep the entire cover-edit target hittable across the overlapping edge.
              // The 44 px hit box has a 2 px inset, so right 18 puts the 40 px
              // disc on the 20 px gutter, like AppHeader's actions above it.
              if (onEditCover != null)
                Positioned(
                    right: 18,
                    top: coverHeight - 52,
                    child: GlassIconButton(
                        icon: Icons.photo_camera_outlined,
                        onMedia: true,
                        tooltip: tr('Нүүр зураг солих'),
                        onTap: coverBusy ? null : onEditCover)),
            ]));
  }
}

/// The scrolling page of a person: once the cover has gone by, their name
/// stays on top, so nothing runs under the clock.
class ProfileScroll extends StatefulWidget {
  final String name;
  final VoidCallback? onBack;
  final Widget child;
  const ProfileScroll(
      {super.key, required this.name, this.onBack, required this.child});

  @override
  State<ProfileScroll> createState() => _ProfileScrollState();
}

class _ProfileScrollState extends State<ProfileScroll> {
  bool _away = false;

  bool _scrolled(ScrollNotification moved) {
    final away = moved.metrics.pixels > 150;
    if (moved.depth == 0 &&
        moved.metrics.axis == Axis.vertical &&
        away != _away) {
      setState(() => _away = away);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        // A tab with less in it takes the page back up without a scroll: only
        // its measures say so.
        NotificationListener<ScrollMetricsNotification>(
            onNotification: (changed) => _scrolled(changed.asScrollUpdate()),
            child: NotificationListener<ScrollNotification>(
                onNotification: _scrolled, child: widget.child)),
        Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: AnimatedSwitcher(
                duration: AppMotion.duration(
                    context, const Duration(milliseconds: 160)),
                child: _away
                    ? AppHeader.title(
                        title: widget.name,
                        compact: true,
                        centerTitle: true,
                        showBack: widget.onBack != null,
                        onBack: widget.onBack,
                        showDivider: true,
                        backgroundColor: AppColors.bgBase)
                    : const SizedBox.shrink())),
      ]);
}

/// The shape of a profile while it loads: the same places, nothing jumps
/// when the person comes.
class ProfileSkeleton extends StatelessWidget {
  final VoidCallback? onBack;
  const ProfileSkeleton({super.key, this.onBack});

  @override
  Widget build(BuildContext context) {
    final coverHeight = 140 + MediaQuery.paddingOf(context).top;
    final grey = AppColors.bgSurface;
    Widget bar(double width, double height) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(color: grey, borderRadius: AppRadii.pillR));
    return Semantics(
      label: tr('Профайл ачаалж байна'),
      liveRegion: true,
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
              height: coverHeight - 24,
              child: Stack(clipBehavior: Clip.none, children: [
                Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: coverHeight,
                    child: const DarkSystemUi(
                        child: _ProfileCover(blank: true))),
                if (onBack != null)
                  Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: AppHeader.media(onBack: onBack)),
              ])),
          SkeletonPulse(
              child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Container(
                        width: 96,
                        height: 96,
                        decoration:
                            BoxDecoration(shape: BoxShape.circle, color: grey)),
                    const SizedBox(width: 12),
                    for (var i = 0; i < 3; i++)
                      Expanded(
                          child: Column(children: [
                        bar(26, 16),
                        const SizedBox(height: 9),
                        bar(52, 10),
                      ])),
                  ]),
                  const SizedBox(height: 16),
                  bar(150, 14),
                  const SizedBox(height: 20),
                  Row(children: [
                    Expanded(child: bar(double.infinity, 36)),
                    const SizedBox(width: 6),
                    Expanded(child: bar(double.infinity, 36)),
                  ]),
                ]),
          )),
        ]),
      ),
    );
  }
}

/// A quiet button of a profile (edit, share, message, following). Without a
/// [label] only its icon shows, and [tooltip] says what it is.
class ProfileButton extends StatelessWidget {
  final IconData icon;
  final String? label;
  final String? tooltip;
  final bool busy;
  final VoidCallback? onPressed;
  const ProfileButton(
      {super.key,
      required this.icon,
      this.label,
      this.tooltip,
      this.busy = false,
      required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final label = this.label;
    final glyph = busy
        ? const OwlLoading(size: 16, compact: true)
        : SculptedIcon(icon, size: 16, color: AppColors.textPrimary);
    final style = FilledButton.styleFrom(
        backgroundColor: AppColors.silver.withValues(alpha: .14),
        disabledBackgroundColor: AppColors.silver.withValues(alpha: .14),
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        minimumSize: label == null
            ? const Size(44, 36)
            : const Size.fromHeight(36),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.pill)),
        textStyle: AppTextStyles.btnSm
            .copyWith(fontSize: 14, fontWeight: FontWeight.w600));
    final button = PressFeedback(
        child: label == null
            ? FilledButton(
                onPressed: busy ? null : onPressed, style: style, child: glyph)
            : FilledButton.icon(
                onPressed: busy ? null : onPressed,
                style: style,
                icon: glyph,
                label: Text(label, textAlign: TextAlign.center)));
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

class ProfileContentTabs extends StatelessWidget {
  final int selected;
  final ValueChanged<int> onChanged;

  /// The saved posts: only on my own profile.
  final bool saved;
  const ProfileContentTabs(
      {super.key,
      required this.selected,
      required this.onChanged,
      this.saved = true});

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, constraints) {
        // DS-09: идэвхгүй — outline, идэвхтэй — filled (shared AppIcons for
        // saved and short video).
        final tabs = [
          (tr('Нийтлэл'), Icons.grid_on_rounded, Icons.grid_on_rounded),
          if (saved) (tr('Хадгалсан'), AppIcons.save, AppIcons.saveActive),
          (tr('Бичлэг'), AppIcons.shortVideo, AppIcons.shortVideoActive),
          (tr('Repost##many'), Icons.repeat_rounded, Icons.repeat_rounded),
        ];
        final labels = [for (final tab in tabs) tab.$1];
        final labelStyle = AppTextStyles.labelLg.copyWith(fontSize: 13);
        final labelWidth = constraints.maxWidth / labels.length - 8;
        // Only for very large text, as in the admin panel: up to there icons
        // stand alone, whether their names would fit or not.
        final large = MediaQuery.textScalerOf(context).scale(14) > 20;
        final stacked = large && labels.any((label) {
          final painter = TextPainter(
              text: TextSpan(text: label, style: labelStyle),
              textScaler: MediaQuery.textScalerOf(context),
              textDirection: Directionality.of(context),
              maxLines: 1)
            ..layout();
          final doesNotFit = painter.width > labelWidth;
          painter.dispose();
          return doesNotFit;
        });

        IconData glyph(int index, bool active) =>
            active ? tabs[index].$3 : tabs[index].$2;

        Widget tab(int index) {
          final active = selected == index;
          final icon = SculptedIcon(glyph(index, active),
              size: 21,
              color: active ? AppColors.silver : AppColors.textTertiary);
          final label = Text(labels[index],
              textAlign: stacked ? TextAlign.start : TextAlign.center,
              style: labelStyle.copyWith(
                  color: active
                      ? AppColors.textPrimary
                      : AppColors.textSecondary));
          if (!stacked) {
            // Instagram: icons only, the name is the tooltip/semantics.
            return Semantics(
                button: true,
                selected: active,
                label: labels[index],
                excludeSemantics: true,
                child: Tooltip(
                    message: labels[index],
                    child: InkWell(
                        onTap: () => onChanged(index),
                        child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Center(
                                child: SculptedIcon(glyph(index, active),
                                    size: 24,
                                    color: active
                                        ? AppColors.textPrimary
                                        : AppColors.textTertiary))))));
          }
          return Semantics(
              button: true,
              selected: active,
              child: Tooltip(
                  message: labels[index],
                  excludeFromSemantics: true,
                  child: PressFeedback(
                      child: InkWell(
                          borderRadius: BorderRadius.circular(stacked ? 12 : 0),
                          onTap: () => onChanged(index),
                          child: AnimatedContainer(
                              duration: AppMotion.duration(
                                  context, AppMotion.release),
                              padding: EdgeInsets.symmetric(
                                  horizontal: stacked ? 14 : 4, vertical: 14),
                              decoration: BoxDecoration(
                                  borderRadius:
                                      BorderRadius.circular(AppRadii.md),
                                  color: stacked && active
                                      ? AppColors.silver.withValues(alpha: .08)
                                      : Colors.transparent),
                              child: stacked
                                  ? Row(children: [
                                      icon,
                                      const SizedBox(width: 12),
                                      Expanded(child: label),
                                      const SizedBox(width: 12),
                                      if (active)
                                        Icon(Icons.check_rounded,
                                            size: 20, color: AppColors.silver)
                                      else
                                        const SizedBox(width: 20),
                                    ])
                                  : Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                          icon,
                                          const SizedBox(height: 4),
                                          label,
                                        ]))))));
        }

        if (stacked) {
          return Column(children: [
            for (var index = 0; index < labels.length; index++) tab(index),
          ]);
        }
        return Container(
          decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.hairline))),
          child: Stack(children: [
            IntrinsicHeight(
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  for (var index = 0; index < labels.length; index++)
                    Expanded(child: tab(index)),
                ])),
            Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: AnimatedAlign(
                    alignment:
                        Alignment(selected * 2 / (labels.length - 1) - 1.0, 0),
                    duration: AppMotion.duration(
                        context, const Duration(milliseconds: 380)),
                    curve: Curves.easeOutCubic,
                    child: FractionallySizedBox(
                        widthFactor: 1 / labels.length,
                        child: Container(
                          height: 1.5,
                          color: AppColors.textPrimary,
                        )),
                  ),
                )),
          ]),
        );
      });
}

class _ProfileStat extends StatelessWidget {
  final int count;
  final String label;
  final VoidCallback? onPressed;
  const _ProfileStat(
      {required this.count, required this.label, this.onPressed});

  String get formatted {
    if (count >= 1000000) return '${(count / 1000000).toStringAsFixed(1)}M';
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}K';
    return '$count';
  }

  @override
  Widget build(BuildContext context) {
    final content = Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          // Статистик — AppTextStyles token (DS-04)
          Text(formatted,
              textAlign: TextAlign.center,
              style: AppTextStyles.h2.copyWith(height: 1.2)),
          const SizedBox(height: 4),
          // Large text would break "Followers" in the middle.
          FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(label,
                  style: AppTextStyles.caption.copyWith(height: 1.4))),
        ]));
    return onPressed == null
        ? content
        : InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(AppRadii.sm),
            child: content);
  }
}

class _ProfileCover extends StatelessWidget {
  final String? url;
  final bool busy;

  /// Nothing is known yet: only the dark of it.
  final bool blank;
  const _ProfileCover({this.url, this.busy = false, this.blank = false});

  Widget _fallback() => Image.asset('assets/images/tonight_city.png',
      fit: BoxFit.cover,
      alignment: const Alignment(0, -0.15),
      errorBuilder: (_, __, ___) => ColoredBox(color: AppColors.bgElevated));

  @override
  Widget build(BuildContext context) => SizedBox(
      height: 140,
      child: Stack(fit: StackFit.expand, children: [
        if (blank)
          const ColoredBox(color: AppColors.bgElevatedDark)
        else if (url?.isNotEmpty == true)
          AuthorizedImage(
              imageUrl: url!,
              fit: BoxFit.cover,
              memCacheWidth: 1200,
              // Dark, as the covers are: a white one flashed.
              placeholder: (_, __) =>
                  const ColoredBox(color: AppColors.bgElevatedDark),
              errorWidget: (_, __, ___) => _fallback())
        else
          ColoredBox(color: AppColors.bgElevatedDark, child: _fallback()),
        DecoratedBox(
            decoration: BoxDecoration(
                gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [
              0,
              0.6,
              1
            ],
                    colors: [
              const Color(0x240B0D17),
              AppColors.bgBase.withValues(alpha: 0.12),
              AppColors.bgBase
            ]))),
        if (busy)
          Center(
              child: OwlLoading(
                  size: 32,
                  compact: true,
                  onDark: true,
                  message: tr('Нүүр зургийг хадгалж байна'))),
      ]));
}
