import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/app_icons.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/router/app_router.dart';
import '../../core/services/supabase_service.dart';
import '../../core/providers/user_settings_provider.dart';
import '../../core/utils/lost_pick.dart';
import '../dm/services/lost_chat.dart';
import '../feed/providers/feed_provider.dart' show feedTabReselectProvider;
import '../post/services/lost_post.dart';
import '../calls/widgets/incoming_call_watcher.dart';
import '../feathers/services/feather_service.dart' show featherServiceProvider;
import '../../core/widgets/app_avatar.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/gradient_button.dart';
import '../../core/widgets/night_owl_brand.dart';
import '../../core/widgets/sculpted_icon.dart';
import '../../core/widgets/app_motion.dart';
import '../../core/widgets/dark_system_ui.dart';
import '../../core/widgets/navigation_spotlight.dart';
import '../notifications/activity_chime.dart';
import '../notifications/push_listener.dart';
import '../../core/widgets/update_notice.dart';
import '../../core/l10n/tr.dart';
import '../profile/widgets/place_request_note.dart';
import 'app_tour.dart';

/// Bottom nav shell — center-FAB template (Instagram/TikTok маягийн док)
class MainShell extends ConsumerStatefulWidget {
  final Widget child;
  const MainShell({super.key, required this.child});

  @override
  ConsumerState<MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<MainShell>
    with WidgetsBindingObserver {
  Timer? _presenceTimer;
  bool _foreground = true;
  bool _beating = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    _startPresence();
    WidgetsBinding.instance
        .addPostFrameCallback((_) => unawaited(_bringBack()));
  }

  /// A photo that was taken, or words that were typed, while Android closed the
  /// app behind the camera: the page they belong to opens again with them.
  Future<void> _bringBack() async {
    final me = SupabaseService.currentUser?.id;
    if (me == null) return;
    final lost = await LostPick.take(me);
    if (lost == null || !mounted || SupabaseService.currentUser?.id != me) {
      return;
    }
    final router = GoRouter.of(context);
    if (lost.kind == 'post' || lost.kind == 'reel') {
      openLostPost(router, lost);
    } else {
      await openLostChat(router, me, lost);
    }
  }

  void _startPresence() {
    _presenceTimer?.cancel();
    if (!_foreground) return;
    unawaited(_beat());
    _presenceTimer =
        Timer.periodic(const Duration(seconds: 60), (_) => unawaited(_beat()));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      _startPresence();
    } else {
      _presenceTimer?.cancel();
      _presenceTimer = null;
    }
  }

  Future<void> _beat() async {
    if (!mounted || !_foreground || _beating) return;
    final me = SupabaseService.currentUser?.id;
    if (me == null) return;
    // Once a day at most; not part of the activity status.
    unawaited(ref.read(featherServiceProvider).seenToday());
    _beating = true;
    try {
      final notifier = ref.read(userSettingsProvider.notifier);
      await notifier.ready;
      if (!mounted ||
          !_foreground ||
          !ref.read(userSettingsProvider).activity) {
        return;
      }
      if (SupabaseService.currentUser?.id != me) return;
      await SupabaseService.client.from('profiles').update({
        'last_seen_at': DateTime.now().toUtc().toIso8601String()
      }).eq('id', me);
      // A privacy toggle may have completed while this request was in flight.
      if (mounted &&
          SupabaseService.currentUser?.id == me &&
          !ref.read(userSettingsProvider).activity) {
        await SupabaseService.client
            .from('profiles')
            .update({'last_seen_at': null}).eq('id', me);
      }
    } catch (_) {
      // Presence is optional and must never interrupt navigation.
    } finally {
      _beating = false;
    }
  }

  bool _warmed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_warmed) return;
    _warmed = true;
    AppAvatar.warmOwls(context);
  }

  @override
  void dispose() {
    _presenceTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 800;
    // New notifications and messages chime while the signed-in app is open.
    final Widget page = IncomingCallWatcher(
        child: ActivityChimeListener(
            child: PushNotificationsListener(
                child: UpdateNotice(
                    child: Scaffold(
      backgroundColor: AppColors.bgBase,
      // Pages go on under the dock; it floats over them.
      extendBody: true,
      body: wide
          ? Row(children: [
              const SizedBox(width: 200, child: _DesktopNavigation()),
              Expanded(
                  child: Center(
                      child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 720),
                          child: widget.child))),
            ])
          : widget.child,
      bottomNavigationBar: wide ? null : _BottomNav(),
    )))));
    final atFeed = _atFeed;
    final touring = atFeed && ref.watch(tourProvider);
    final shell = Stack(children: [
      page,
      if (touring) const DarkSystemUi(child: AppTour()),
    ]);
    if (kIsWeb) return shell; // web-д browser back history-гоор явна
    return BackButtonListener(
      onBackButtonPressed: _onBack,
      // Feed биш tab дээр predictive back-ийг систем биш Flutter хүлээж авна
      child: PopScope(
        canPop: atFeed && !touring,
        child: NotificationListener<NavigationNotification>(
          // Shell navigator-ийн "pop боломжгүй" мэдэгдэл PopScope-ийг дарахгүй байх
          onNotification: (n) {
            if ((atFeed && !touring) || n.canHandlePop) return false;
            const NavigationNotification(canHandlePop: true).dispatch(context);
            return true;
          },
          child: shell,
        ),
      ),
    );
  }

  bool get _atFeed => GoRouterState.of(context).uri.path == AppRoutes.feed;

  // Feed биш tab дээр pop хийх зүйлгүй бол back → Feed (аппаас гарахгүй)
  Future<bool> _onBack() async {
    // A dialog, sheet or page on the ROOT navigator covers the shell: close
    // that first. go_router 13 would send back to the nested tab navigator
    // and pop the page underneath it instead.
    if (ModalRoute.isCurrentOf(context) == false) {
      return Navigator.of(context, rootNavigator: true).maybePop();
    }
    if (_atFeed && ref.read(tourProvider)) {
      ref.read(tourProvider.notifier).state = false;
      return true;
    }
    if (_atFeed || GoRouter.of(context).canPop()) return false;
    context.go(AppRoutes.feed);
    return true;
  }
}

class _BottomNav extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final path = GoRouterState.of(context).uri.path;
    final index = _indexFromLocation(path);
    // Under a short video the dock is dark by day too: a white one glared.
    if (path == AppRoutes.reels &&
        Theme.of(context).brightness == Brightness.light) {
      return Theme(
          data: AppTheme.dark,
          child: Builder(builder: (context) => _dock(context, ref, index)));
    }
    return _dock(context, ref, index);
  }

  /// The [color] on a dock that may be darker than the app.
  static Color _on(BuildContext context, Color color) =>
      Theme.of(context).brightness == Brightness.dark
          ? AppColors.toDark(color)!
          : color;

  Widget _dock(BuildContext context, WidgetRef ref, int index) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final unread = ref.watch(unreadDmCountProvider);
    // Rows of words end softly under the dock; a short video fills the screen.
    final ground = GoRouterState.of(context).uri.path == AppRoutes.reels
        ? 0.0
        : .9;
    return DecoratedBox(
      decoration: BoxDecoration(
          gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [
            .2,
            1
          ],
              colors: [
            AppColors.bgBase.withValues(alpha: 0),
            AppColors.bgBase.withValues(alpha: ground)
          ])),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: _on(context, AppColors.control),
              borderRadius: BorderRadius.circular(36),
              // Хүрээгүй: док зөөлөн сүүдэр дээрээ хөвнө.
              boxShadow: [
                BoxShadow(
                    color: (dark ? Colors.black : AppColors.accentStart)
                        .withValues(alpha: dark ? .45 : .12),
                    blurRadius: 24,
                    offset: const Offset(0, 8))
              ],
            ),
            child: ClipRRect(
                borderRadius: BorderRadius.circular(36),
                child: SizedBox(
                  // Labels are one line with text scaling clamped to 1.3x
                  // (4 + 32 + 2 + 12 * 1.2 * 1.3 + 4 ≈ 61), so the 64 px tap
                  // target always fits and the dock no longer grows.
                  height: 72,
                  // Side inset keeps the first and last labels clear of the dock's
                  // rounded corners; the spotlight shares it, so it stays aligned.
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Stack(children: [
                      Positioned.fill(
                        child: NavigationSpotlight(selectedIndex: index),
                      ),
                      Row(children: [
                        // Posts first: the feed is the home tab people return
                        // to most, so it sits under the thumb's resting spot.
                        _NavItem(
                            icon: AppIcons.feed,
                            activeIcon: AppIcons.feedActive,
                            label: tr('Нийтлэл##Feed'),
                            isActive: index == 0,
                            onTap: () {
                              if (index == 0) {
                                ref
                                    .read(feedTabReselectProvider.notifier)
                                    .state++;
                              }
                              context.go(AppRoutes.feed);
                            }),
                        _NavItem(
                            key: TourSpot.places,
                            icon: AppIcons.venue,
                            activeIcon: AppIcons.venueActive,
                            label: tr('Газрууд'),
                            isActive: index == 1,
                            onTap: () => context.go(AppRoutes.explore)),
                        Expanded(
                            child: Center(
                                child: _CreateFab(
                                    key: TourSpot.create,
                                    onTap: () => _showCreateSheet(context)))),
                        // Instagram Direct-style paper plane for Messages.
                        _NavItem(
                            key: TourSpot.messages,
                            icon: Icons.send_outlined,
                            activeIcon: Icons.send_rounded,
                            label: tr('Мессеж'),
                            isActive: index == 3,
                            badge: unread,
                            onTap: () => context.go(AppRoutes.dmList)),
                        _NavItem(
                            key: TourSpot.profile,
                            icon: AppIcons.profile,
                            activeIcon: AppIcons.profileActive,
                            label: tr('Профайл'),
                            isActive: index == 4,
                            onTap: () => context.go(AppRoutes.profile)),
                      ]),
                    ]),
                  ),
                )),
          ),
        ),
      ),
    );
  }

  void _showCreateSheet(BuildContext context) {
    FocusManager.instance.primaryFocus?.unfocus();
    // The theme supplies the background, the radius and the one drag handle.
    // Each option closes the sheet with the SHEET's context, then navigates
    // with the dock's context.
    showAppSheet<void>(
      context: context,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: SingleChildScrollView(
            child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AppSheetHeader(
                title: tr('Шинээр үүсгэх'), padding: const EdgeInsets.only(bottom: 12)),

            // Нийтлэл
            _CreateOption(
              icon: Icons.add_photo_alternate_outlined,
              label: tr('Нийтлэл##Post'),
              subtitle: tr('Зураг, видео эсвэл бичвэр хуваалцах'),
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.of(sheetContext).pop();
                context.push(AppRoutes.createPost);
              },
            ),
            const SizedBox(height: 8),

            _CreateOption(
              icon: Icons.add_circle_outline_rounded,
              label: 'Story',
              subtitle: tr('Өнөө оройн мөчөө хуваалцах'),
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.of(sheetContext).pop();
                context.push(AppRoutes.createStory);
              },
            ),
            const SizedBox(height: 8),

            // Богино видео (зөвхөн venue эзэд)
            _CreateOption(
              icon: AppIcons.shortVideo,
              label: tr('Богино видео'),
              subtitle: tr('Өөрийн туршлага, дуртай газраа хуваалцах'),
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.of(sheetContext).pop();
                context.push(AppRoutes.createReel);
              },
            ),
            const SizedBox(height: 8),

            // Live (the server says who may)
            _CreateOption(
              icon: Icons.sensors_rounded,
              label: 'Live',
              subtitle: tr('Шууд дамжуулалт эхлүүлэх'),
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.of(sheetContext).pop();
                context.push(AppRoutes.goLive);
              },
            ),
            const SizedBox(height: 8),

            // Эвент
            _CreateOption(
              icon: Icons.event_rounded,
              label: tr('Эвент'),
              subtitle: tr('Үйл явдал зарлах (бизнес)'),
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.of(sheetContext).pop();
                context.push(AppRoutes.createEvent);
              },
            ),

            // A new place: admins only.
            Consumer(
              builder: (_, ref, __) => !ref.watch(canAddPlacesProvider)
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: _CreateOption(
                        icon: Icons.add_location_alt_rounded,
                        label: tr('Газар'),
                        subtitle: tr('Газрын зураг дээр шинэ газар нэмэх'),
                        gradient: AppColors.accentGradient,
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          context.push('${AppRoutes.venueEdit}?new=1');
                        },
                      ),
                    ),
            ),
          ]),
        )),
      ),
    );
  }

  int _indexFromLocation(String location) {
    if (location.startsWith('/feed')) return 0;
    if (location.startsWith('/explore')) return 1;
    if (location.startsWith('/map')) return 1;
    if (location.startsWith('/reels')) return 0;
    if (location.startsWith('/dm')) return 3;
    if (location.startsWith('/profile')) return 4;
    return 0;
  }
}

/// Persistent labels make destinations discoverable without guessing icons.
class _NavItem extends StatelessWidget {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool isActive;
  final VoidCallback onTap;

  /// Unread count shown as a small pill on the icon (0 = none).
  final int badge;

  const _NavItem(
      {super.key,
      required this.icon,
      required this.activeIcon,
      required this.label,
      required this.isActive,
      required this.onTap,
      this.badge = 0});

  @override
  Widget build(BuildContext context) => Expanded(
        child: MergeSemantics(
            child: Semantics(
                selected: isActive,
                value: badge > 0 ? tr('{0} уншаагүй', [badge]) : null,
                child: PressFeedback(
                    pressedScale: .95,
                    child: TextButton(
                      // A light tick, like the system tab bar.
                      onPressed: () {
                        HapticFeedback.selectionClick();
                        onTap();
                      },
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 4),
                        minimumSize: const Size(48, 64),
                        foregroundColor: _BottomNav._on(
                            context,
                            isActive
                                ? AppColors.silver
                                : AppColors.textTertiary),
                        shape: const RoundedRectangleBorder(),
                      ),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Stack(clipBehavior: Clip.none, children: [
                          SizedBox.square(
                              dimension: 32,
                              child: Center(
                                  child: AnimatedScale(
                                scale: isActive ? 1.08 : 1,
                                duration: AppMotion.duration(
                                    context, AppMotion.release),
                                curve: Curves.easeOutCubic,
                                child: SculptedIcon(
                                    isActive ? activeIcon : icon,
                                    size: 24,
                                    active: isActive),
                              ))),
                          if (badge > 0)
                            Positioned(
                                top: -2,
                                right: -6,
                                child: ExcludeSemantics(
                                    child: _UnreadBadge(count: badge))),
                        ]),
                        const SizedBox(height: 2),
                        // One line that never breaks mid-word: grows a little
                        // with the system font, then shrinks to fit the slot.
                        MediaQuery.withClampedTextScaling(
                          maxScaleFactor: 1.3,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(label,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.visible,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    fontSize: 12,
                                    height: 1.2,
                                    fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ]),
                    )))),
      );
}

class _CreateFab extends StatelessWidget {
  final VoidCallback onTap;
  const _CreateFab({super.key, required this.onTap});

  @override
  Widget build(BuildContext context) => PressFeedback(
        pressedScale: .94,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: AppColors.accentGradient,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                  color: AppColors.accentStart.withValues(alpha: .22),
                  offset: const Offset(0, 4),
                  blurRadius: 12),
            ],
          ),
          child: IconButton(
            onPressed: onTap,
            tooltip: tr('Шинээр үүсгэх'),
            iconSize: 28,
            style: IconButton.styleFrom(
                fixedSize: const Size(48, 48), foregroundColor: Colors.white),
            icon: const Icon(AppIcons.add, color: Colors.white),
          ),
        ),
      );
}

class _CreateOption extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subtitle;
  final Gradient gradient;
  final VoidCallback onTap;

  const _CreateOption({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.gradient,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          padding: EdgeInsets.zero,
          backgroundColor: AppColors.bgSurface,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        ).copyWith(
          // Frameless; the ring shows on keyboard focus only.
          side: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.focused)
                  ? BorderSide(color: AppColors.neonCyan, width: 2)
                  : BorderSide.none),
        ),
        child: PressFeedback(
            pressedScale: .985,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                      gradient: gradient,
                      borderRadius: BorderRadius.circular(16)),
                  child: Center(
                      child: SculptedIcon(icon,
                          color: Colors.white, size: 22, onDark: true)),
                ),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text(label, style: AppTextStyles.labelLg),
                      const SizedBox(height: 3),
                      Text(subtitle,
                          style: AppTextStyles.bodyXs
                              .copyWith(color: AppColors.textSecondary)),
                    ])),
                Icon(AppIcons.forward, color: AppColors.textTertiary),
              ]),
            )),
      );
}

class _DesktopNavigation extends StatelessWidget {
  const _DesktopNavigation();
  @override
  Widget build(BuildContext context) {
    final location = GoRouterState.of(context).uri.path;
    // (route, icon, selected icon, label): outline glyph, filled when selected.
    final destinations = [
      (AppRoutes.feed, AppIcons.feed, AppIcons.feedActive, tr('Нийтлэл##Feed')),
      (AppRoutes.explore, AppIcons.venue, AppIcons.venueActive, tr('Газрууд')),
      (
        AppRoutes.reels,
        AppIcons.shortVideo,
        AppIcons.shortVideoActive,
        tr('Богино видео##Videos')
      ),
      // Instagram Direct-style paper plane for Messages (as in the dock).
      (AppRoutes.dmList, Icons.send_outlined, Icons.send_rounded, tr('Мессеж')),
      (AppRoutes.profile, AppIcons.profile, AppIcons.profileActive, tr('Профайл')),
      (AppRoutes.saved, AppIcons.save, AppIcons.saveActive, tr('Хадгалсан')),
    ];
    return SafeArea(
        child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
                child: ConstrainedBox(
                    constraints:
                        BoxConstraints(minHeight: constraints.maxHeight),
                    child: IntrinsicHeight(
                        child: Padding(
                            padding: const EdgeInsets.all(18),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  const SizedBox(height: 16),
                                  const FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: Alignment.centerLeft,
                                      child: NightOwlBrand(size: 26)),
                                  const SizedBox(height: 32),
                                  for (final destination in destinations)
                                    Padding(
                                        padding:
                                            const EdgeInsets.only(bottom: 8),
                                        child: ListTile(
                                            selected:
                                                location == destination.$1,
                                            selectedColor: AppColors.silver,
                                            selectedTileColor: AppColors.silver
                                                .withValues(alpha: 0.12),
                                            shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14)),
                                            leading: SculptedIcon(
                                                location == destination.$1
                                                    ? destination.$3
                                                    : destination.$2,
                                                size: 22,
                                                active:
                                                    location == destination.$1),
                                            title: Text(destination.$4,
                                                style: const TextStyle(
                                                    fontSize: 13)),
                                            contentPadding: const EdgeInsets.symmetric(
                                                horizontal: 12),
                                            onTap: () => context.go(destination.$1))),
                                  const SizedBox(height: 16),
                                  GradientButton(
                                      label: tr('Нийтлэх'),
                                      size: GradientButtonSize.md,
                                      icon: const Icon(AppIcons.add, size: 18),
                                      onPressed: () => _BottomNav()
                                          ._showCreateSheet(context)),
                                  const Spacer(),
                                  Text(tr('УЛААНБААТАР\nAFTER HOURS'),
                                      style: AppTextStyles.labelSm),
                                  const SizedBox(height: 24),
                                ])))))));
  }
}

/// Small gradient pill with the unread count ("9+" above nine).
class _UnreadBadge extends StatelessWidget {
  final int count;
  const _UnreadBadge({required this.count});

  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('nav-unread-badge'),
        constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
        padding: const EdgeInsets.symmetric(horizontal: 5),
        decoration: BoxDecoration(
            gradient: AppColors.accentGradient,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: AppColors.bgBase, width: 2)),
        alignment: Alignment.center,
        child: Text(count > 9 ? '9+' : '$count',
            style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                height: 1.1,
                fontWeight: FontWeight.w800)),
      );
}
