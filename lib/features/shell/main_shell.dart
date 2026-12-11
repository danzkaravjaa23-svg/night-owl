import 'dart:async';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text_styles.dart';
import '../../core/router/app_router.dart';
import '../../core/services/supabase_service.dart';
import '../../core/providers/user_settings_provider.dart';
import '../feed/providers/feed_provider.dart' show feedTabReselectProvider;
import '../calls/widgets/incoming_call_watcher.dart';
import '../../core/widgets/night_owl_brand.dart';
import '../../core/widgets/sculpted_icon.dart';
import '../../core/widgets/app_motion.dart';
import '../../core/widgets/premium_surface.dart';
import '../../core/widgets/navigation_spotlight.dart';
import '../notifications/activity_chime.dart';
import '../notifications/push_listener.dart';
import '../../core/widgets/update_notice.dart';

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
    final shell = IncomingCallWatcher(
        child: ActivityChimeListener(
            child: PushNotificationsListener(
                child: UpdateNotice(
                    child: Scaffold(
      backgroundColor: AppColors.bgBase,
      extendBody: false,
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
    if (kIsWeb) return shell; // web-д browser back history-гоор явна
    final atFeed = _atFeed;
    return BackButtonListener(
      onBackButtonPressed: _onBack,
      // Feed биш tab дээр predictive back-ийг систем биш Flutter хүлээж авна
      child: PopScope(
        canPop: atFeed,
        child: NotificationListener<NavigationNotification>(
          // Shell navigator-ийн "pop боломжгүй" мэдэгдэл PopScope-ийг дарахгүй байх
          onNotification: (n) {
            if (atFeed || n.canHandlePop) return false;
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
    if (_atFeed || GoRouter.of(context).canPop()) return false;
    context.go(AppRoutes.feed);
    return true;
  }
}

class _BottomNav extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final index = _indexFromLocation(GoRouterState.of(context).uri.path);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final unread = ref.watch(unreadDmCountProvider);
    return ColoredBox(
      color: AppColors.bgBase,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [AppColors.bgElevated, AppColors.bgBase]),
              borderRadius: BorderRadius.circular(36),
              border: Border.all(
                  color: AppColors.silver.withValues(alpha: dark ? .22 : .16)),
              boxShadow: [
                BoxShadow(
                    color: AppColors.accentStart
                        .withValues(alpha: dark ? .12 : .06),
                    blurRadius: 20,
                    offset: const Offset(0, 5))
              ],
            ),
            child: ClipRRect(
                borderRadius: BorderRadius.circular(36),
                child: SizedBox(
                  height: 72 +
                      (MediaQuery.textScalerOf(context).scale(12) - 12)
                              .clamp(0, 24) *
                          3,
                  child: Stack(children: [
                    Positioned.fill(
                      child: NavigationSpotlight(selectedIndex: index),
                    ),
                    Row(children: [
                      // Posts first: the feed is the home tab people return
                      // to most, so it sits under the thumb's resting spot.
                      _NavItem(
                          icon: Icons.people_outline_rounded,
                          activeIcon: Icons.people_rounded,
                          label: 'Нийтлэл',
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
                          icon: Icons.location_on_outlined,
                          activeIcon: Icons.location_on_rounded,
                          label: 'Газрууд',
                          isActive: index == 1,
                          onTap: () => context.go(AppRoutes.explore)),
                      Expanded(
                          child: Center(
                              child: _CreateFab(
                                  onTap: () => _showCreateSheet(context)))),
                      _NavItem(
                          icon: Icons.send_outlined,
                          activeIcon: Icons.send_rounded,
                          label: 'Мессеж',
                          isActive: index == 3,
                          badge: unread,
                          onTap: () => context.go(AppRoutes.dmList)),
                      _NavItem(
                          icon: Icons.person_outline_rounded,
                          activeIcon: Icons.person_rounded,
                          label: 'Профайл',
                          isActive: index == 4,
                          onTap: () => context.go(AppRoutes.profile)),
                    ]),
                  ]),
                )),
          ),
        ),
      ),
    );
  }

  void _showCreateSheet(BuildContext context) {
    FocusManager.instance.primaryFocus?.unfocus();
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.bgElevated,
      isScrollControlled: true, // контентдээ багтаж overflow гарахгүй
      showDragHandle: false,
      sheetAnimationStyle: AppMotion.reduced(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: AppMotion.enter, reverseDuration: AppMotion.exit),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (_) => SafeArea(
        child: SingleChildScrollView(
            child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                    color: AppColors.hairline,
                    borderRadius: BorderRadius.circular(2))),
            const SizedBox(height: 20),
            Text('Шинээр үүсгэх', style: AppTextStyles.h2),
            const SizedBox(height: 20),

            // Нийтлэл
            _CreateOption(
              icon: Icons.add_photo_alternate_outlined,
              label: 'Нийтлэл',
              subtitle: 'Зураг, видео эсвэл бичвэр хуваалцах',
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.pop(context);
                context.push(AppRoutes.createPost);
              },
            ),
            const SizedBox(height: 12),

            _CreateOption(
              icon: Icons.add_circle_outline_rounded,
              label: 'Story',
              subtitle: 'Өнөө оройн мөчөө хуваалцах',
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.pop(context);
                context.push(AppRoutes.createStory);
              },
            ),
            const SizedBox(height: 12),

            // Богино видео (зөвхөн venue эзэд)
            _CreateOption(
              icon: Icons.explore_outlined,
              label: 'Богино видео',
              subtitle: 'Өөрийн туршлага, дуртай газраа хуваалцах',
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.pop(context);
                context.push(AppRoutes.createReel);
              },
            ),
            const SizedBox(height: 12),

            // Live (100+ followers; the screen says so otherwise)
            _CreateOption(
              icon: Icons.sensors_rounded,
              label: 'Live',
              subtitle: 'Дагагчидтайгаа шууд холбогдох (100+ дагагч)',
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.pop(context);
                context.push(AppRoutes.goLive);
              },
            ),
            const SizedBox(height: 12),

            // Эвент
            _CreateOption(
              icon: Icons.event_rounded,
              label: 'Эвент',
              subtitle: 'Үйл явдал зарлах (бизнес)',
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.pop(context);
                context.push(AppRoutes.createEvent);
              },
            ),
            const SizedBox(height: 12),

            // Газар
            _CreateOption(
              icon: Icons.add_location_alt_rounded,
              label: 'Газар',
              subtitle: 'Газрын зураг дээр шинэ газар нэмэх',
              gradient: AppColors.accentGradient,
              onTap: () {
                Navigator.pop(context);
                context.push('${AppRoutes.venueEdit}?new=1');
              },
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
      {required this.icon,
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
                value: badge > 0 ? '$badge уншаагүй' : null,
                child: PressFeedback(
                    pressedScale: .95,
                    child: TextButton(
                      onPressed: onTap,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 4),
                        minimumSize: const Size(48, 64),
                        foregroundColor: isActive
                            ? AppColors.silver
                            : AppColors.textTertiary,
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
                                child: IconTheme.merge(
                                  data: IconThemeData(
                                      shadows: isActive
                                          ? [
                                              Shadow(
                                                  color: AppColors.silver
                                                      .withValues(alpha: .42),
                                                  blurRadius: 8)
                                            ]
                                          : const []),
                                  child: SculptedIcon(
                                      isActive ? activeIcon : icon,
                                      size: 24,
                                      active: isActive),
                                ),
                              ))),
                          if (badge > 0)
                            Positioned(
                                top: -2,
                                right: -6,
                                child: ExcludeSemantics(
                                    child: _UnreadBadge(count: badge))),
                        ]),
                        const SizedBox(height: 2),
                        Text(label,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                                fontSize: 12,
                                height: 1.2,
                                fontWeight: FontWeight.w600)),
                      ]),
                    )))),
      );
}

class _CreateFab extends StatelessWidget {
  final VoidCallback onTap;
  const _CreateFab({required this.onTap});

  @override
  Widget build(BuildContext context) => PressFeedback(
        pressedScale: .94,
        child: ActionSheen(
          radius: 48,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFF9879EC),
                  Color(0xFF7654D6),
                  Color(0xFF503294)
                ],
              ),
              shape: BoxShape.circle,
              border: Border.all(
                  color: const Color(0xFFBCA6F8).withValues(alpha: .5)),
              boxShadow: [
                const BoxShadow(color: Color(0xFF493079), offset: Offset(0, 3)),
                BoxShadow(
                    color: AppColors.accentStart
                        .withValues(alpha: AppColors.isDarkMode ? .24 : .12),
                    offset: const Offset(0, 5),
                    blurRadius: 18),
              ],
            ),
            child: IconButton(
              onPressed: onTap,
              tooltip: 'Шинээр үүсгэх',
              iconSize: 28,
              style: IconButton.styleFrom(
                  fixedSize: const Size(48, 48), foregroundColor: Colors.white),
              icon: const Icon(Icons.add_rounded, color: Colors.white),
            ),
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
          side: WidgetStateProperty.resolveWith((states) => BorderSide(
              color: states.contains(WidgetState.focused)
                  ? AppColors.neonCyan
                  : AppColors.hairline,
              width: states.contains(WidgetState.focused) ? 2 : 1)),
        ),
        child: PressFeedback(
            pressedScale: .985,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                      gradient: gradient,
                      borderRadius: BorderRadius.circular(16)),
                  child: Center(
                      child: SculptedIcon(icon,
                          color: Colors.white, size: 26, onDark: true)),
                ),
                const SizedBox(width: 16),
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
                Icon(Icons.chevron_right, color: AppColors.textTertiary),
              ]),
            )),
      );
}

class _DesktopNavigation extends StatelessWidget {
  const _DesktopNavigation();
  @override
  Widget build(BuildContext context) {
    final location = GoRouterState.of(context).uri.path;
    const destinations = [
      (AppRoutes.feed, Icons.people_outline_rounded, 'Нийтлэл'),
      (AppRoutes.explore, Icons.location_on_outlined, 'Газрууд'),
      (AppRoutes.reels, Icons.smart_display_outlined, 'Богино видео'),
      (AppRoutes.dmList, Icons.send_outlined, 'Мессеж'),
      (AppRoutes.profile, Icons.person_outline_rounded, 'Профайл'),
      (AppRoutes.saved, Icons.bookmark_border_rounded, 'Хадгалсан'),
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
                                                destination.$2,
                                                size: 22,
                                                active:
                                                    location == destination.$1),
                                            title: Text(destination.$3,
                                                style: const TextStyle(
                                                    fontSize: 13)),
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                                    horizontal: 12),
                                            onTap: () =>
                                                context.go(destination.$1))),
                                  const SizedBox(height: 16),
                                  FilledButton.icon(
                                      onPressed: () => _BottomNav()
                                          ._showCreateSheet(context),
                                      icon: const SculptedIcon(
                                          Icons.add_rounded,
                                          size: 18,
                                          color: Colors.white,
                                          onDark: true),
                                      label: const Text('Нийтлэх')),
                                  const Spacer(),
                                  Text('УЛААНБААТАР\nAFTER HOURS',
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
