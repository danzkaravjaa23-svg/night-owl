import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../widgets/featured_places_rail.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../events/widgets/featured_events_section.dart';
import '../../feed/widgets/explore_reels_section.dart';
import 'map_screen.dart';
import '../../../core/l10n/tr.dart';

/// Keep the interactive map mounted while browsing events and short videos.
class ExploreScreen extends StatefulWidget {
  const ExploreScreen({super.key});
  @override
  State<ExploreScreen> createState() => _ExploreScreenState();
}

class _ExploreScreenState extends State<ExploreScreen> {
  final _scroll = ScrollController();
  final _discovery = GlobalKey(), _featured = GlobalKey();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _showDiscovery() {
    final target = _discovery.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(target,
          duration:
              AppMotion.reduced(context) ? Duration.zero : AppMotion.enter,
          curve: Curves.easeOutCubic);
    }
  }

  /// For Android's back: the pulled-up part goes down again. False when the
  /// map is there already.
  bool _down() {
    if (!_scroll.hasClients || _scroll.offset < 1) return false;
    _scrollTo(0);
    return true;
  }

  void _scrollTo(double offset) {
    if (!_scroll.hasClients) return;
    offset = math.min(offset, _scroll.position.maxScrollExtent);
    if (AppMotion.reduced(context)) {
      _scroll.jumpTo(offset);
    } else {
      _scroll.animateTo(offset,
          duration: AppMotion.enter, curve: Curves.easeOutCubic);
    }
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      // Keep scrolled content out from under the status bar / Dynamic Island.
      // MapScreen's own SafeArea then sees no top inset, so nothing doubles.
      child: SafeArea(
          bottom: false,
          child: LayoutBuilder(builder: (context, constraints) {
            // The map takes the screen and goes on under the dock, which lies
            // over the end of the page too. The arrow that floats over it says
            // that there is more to pull up.
            final dock = MediaQuery.paddingOf(context).bottom;
            final mapHeight = math.max(500.0, constraints.maxHeight);
            return SingleChildScrollView(
                key: const PageStorageKey('explore-discovery-scroll'),
                controller: _scroll,
                child: Column(children: [
                  SizedBox(
                      height: mapHeight,
                      child: MapScreen(
                          embedded: true,
                          foot: dock,
                          onBack: _down,
                          pull: (small) => ListenableBuilder(
                              listenable: _scroll,
                              builder: (_, arrow) {
                                // It goes as the page comes up.
                                final up = _scroll.hasClients
                                    ? (_scroll.offset / 80).clamp(0.0, 1.0)
                                    : 0.0;
                                return IgnorePointer(
                                    ignoring: up == 1,
                                    child: Opacity(
                                        opacity: 1 - up,
                                        child: TickerMode(
                                            enabled: up < 1, child: arrow!)));
                              },
                              child: _PullUp(
                                  small: small,
                                  // The places stand on the dock, with the
                                  // map in sight over them.
                                  onTap: () => _scrollTo(mapHeight -
                                      constraints.maxHeight +
                                      dock +
                                      (_featured.currentContext?.size?.height ??
                                          0)))))),
                  KeyedSubtree(
                      key: _featured, child: const FeaturedPlacesRail()),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                    child: Material(
                      color: AppColors.accentStart
                          .withValues(alpha: AppColors.isDarkMode ? .12 : .07),
                      borderRadius: BorderRadius.circular(AppRadii.lg),
                      child: InkWell(
                        onTap: _showDiscovery,
                        borderRadius: BorderRadius.circular(AppRadii.lg),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Row(children: [
                            Icon(Icons.auto_awesome_outlined,
                                color: AppColors.accentText, size: 24),
                            const SizedBox(width: 12),
                            Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                  Text(tr('Эвент, богино видео үзэх'),
                                      style: AppTextStyles.labelLg.copyWith(
                                          color: AppColors.textPrimary)),
                                  const SizedBox(height: 4),
                                  Text(tr('Багийн сонголт · Газруудын бичлэг'),
                                      style: AppTextStyles.bodyXs.copyWith(
                                          color: AppColors.textSecondary,
                                          height: 1.4)),
                                ])),
                            const SizedBox(width: 8),
                            Icon(Icons.arrow_downward_rounded,
                                color: AppColors.textSecondary, size: 20),
                          ]),
                        ),
                      ),
                    ),
                  ),
                  Column(key: _discovery, children: [
                    const FeaturedEventsSection(),
                    const ExploreReelsSection(),
                    Padding(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
                        child: Divider(height: 1, color: AppColors.hairline)),
                    TextButton.icon(
                        onPressed: () => _scrollTo(0),
                        icon: const Icon(Icons.map_outlined),
                        label: Text(tr('Газрын зураг руу буцах'))),
                    SizedBox(height: 24 + dock),
                  ]),
                ]));
          })));
}

/// Floats over the foot of the map: what is under it can be pulled up, or
/// comes with a tap. [small] is the arrow alone.
class _PullUp extends StatefulWidget {
  final bool small;
  final VoidCallback onTap;
  const _PullUp({required this.small, required this.onTap});
  @override
  State<_PullUp> createState() => _PullUpState();
}

class _PullUpState extends State<_PullUp> with SingleTickerProviderStateMixin {
  // It moves where a phone's animations are off as well: the movement is what
  // says that there is more.
  late final _float = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
      animationBehavior: AnimationBehavior.preserve);
  Timer? _rest;

  @override
  void initState() {
    super.initState();
    _move();
  }

  /// Up and down three times, a short rest, and again.
  void _move() => _float.repeat(reverse: true, count: 6).whenComplete(
      () => _rest = Timer(const Duration(milliseconds: 1400), _move));

  @override
  void dispose() {
    _rest?.cancel();
    _float.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
          child: Padding(
        // The room it rises into: outside of its box no finger finds it.
        padding: const EdgeInsets.only(top: 7),
        child: AnimatedBuilder(
          animation: _float,
          builder: (_, child) => Transform.translate(
              offset: Offset(0, -7 * Curves.easeInOut.transform(_float.value)),
              child: child),
          child: Material(
            color: AppColors.bgElevated,
            elevation: 6,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const ValueKey('explore-pull-up'),
              onTap: widget.onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 46),
                child: Padding(
                  padding: widget.small
                      ? const EdgeInsets.all(5)
                      : const EdgeInsets.fromLTRB(5, 5, 18, 5),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    DecoratedBox(
                        decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: AppGradients.primary),
                        child: Padding(
                            padding: const EdgeInsets.all(6),
                            child: Icon(
                                Icons.keyboard_double_arrow_up_rounded,
                                semanticLabel:
                                    widget.small ? tr('Онцлох газрууд') : null,
                                size: 24,
                                color: Colors.white))),
                    if (!widget.small) ...[
                      const SizedBox(width: 10),
                      Flexible(
                          child: Text(tr('Онцлох газрууд'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.labelMd.copyWith(
                                  color: AppColors.textPrimary,
                                  fontWeight: FontWeight.w700))),
                    ],
                  ]),
                ),
              ),
            ),
          ),
        ),
      ));
}
