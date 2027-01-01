import '../../../core/widgets/content_review_notice.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent, ScrollDirection;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/post_grid_thumbnail.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../../core/widgets/theme_toggle_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/pinch_zoom.dart';
import '../../../core/router/app_router.dart';
import '../../../core/share/share_sheet.dart';
import '../../auth/providers/auth_provider.dart';
import '../providers/feed_provider.dart';
import '../providers/stories_provider.dart';
import '../providers/saved_provider.dart';
import '../providers/repost_provider.dart';
import '../../../core/services/media_access.dart'
    show authorizedMediaClockProvider;
import '../../../core/services/supabase_service.dart';
import '../widgets/tagged_text.dart';
import '../widgets/live_story_bar.dart';
import '../../shell/app_tour.dart' show TourSpot;
import 'feed_viewer_screen.dart';
import '../widgets/comments_sheet.dart';
import '../widgets/likers_sheet.dart';
import '../services/saved_collections_service.dart';
import '../widgets/saved_collections_widgets.dart';
import '../../notifications/providers/notification_provider.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../../profile/utils/app_links.dart'
    show postChatMessage, postLink, postShareTitle;
import '../../profile/providers/follow_provider.dart';
import '../../events/widgets/events_rail.dart';
import '../../events/providers/event_provider.dart';
import '../../../models/post.dart';
import '../../post/widgets/post_music.dart';
import '../services/post_story_card.dart' show sharePostToStory;
import '../../live/providers/live_provider.dart' show activeLivesProvider;
import '../../profile/services/safety_controls.dart' show mutesProvider;
import '../../../core/constants/story_music.dart' show StorySong;
import '../../../models/user_profile.dart';
import '../../../core/l10n/tr.dart';

/// Query string-ийг хасаад нийтлэг isVideoUrl-ээр шалгана —
/// бүх дэлгэц дээр видео ангилал нэг мөр байх ёстой
bool _isVideoUrl(String? url) => isVideoUrl(url?.split('?').first);

class FeedScreen extends ConsumerStatefulWidget {
  const FeedScreen({super.key});

  @override
  ConsumerState<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends ConsumerState<FeedScreen>
    with WidgetsBindingObserver {
  final _scrollCtrl = ScrollController();
  final _refreshKey = GlobalKey<RefreshIndicatorState>();
  // Орох анимац зөвхөн эхний build дээр — scroll-оор буцахад дахин тоглохгүй
  // (setState хэрэггүй: дараагийн itemBuilder-ууд шинэ утгыг нь уншина)
  bool _introDone = false;
  bool _followingOnly = false;
  bool _storyOpen = false;
  Timer? _introTimer;

  /// When the app was left.
  DateTime? _leftAt;

  /// The bar at the top leaves on the way down and is back on the way up, as
  /// in Instagram: more of a post fits on the screen.
  final _barHidden = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollCtrl.addListener(_onScroll);
    // Tapping "Нийтлэл" again: back to the top, then fresh posts with the
    // pull-to-refresh spinner showing, so the refresh is seen.
    ref.listenManual(feedTabReselectProvider, (_, __) => _onReselect());
    _introTimer =
        Timer(const Duration(milliseconds: 900), () => _introDone = true);
  }

  /// After a while away the evening has moved on. Somebody who was reading
  /// further down keeps the place.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final now = ref.read(authorizedMediaClockProvider)();
    if (state == AppLifecycleState.paused) _leftAt = now;
    final left = _leftAt;
    if (state != AppLifecycleState.resumed || left == null) return;
    _leftAt = null;
    if (now.difference(left) < const Duration(minutes: 20)) return;
    if (!_scrollCtrl.hasClients || _scrollCtrl.offset <= 0) {
      _refresh();
    } else {
      ref.invalidate(storiesProvider);
      ref.invalidate(activeLivesProvider);
    }
  }

  void _onScroll() {
    final position = _scrollCtrl.position;
    if (position.pixels <= 0 ||
        position.userScrollDirection == ScrollDirection.forward) {
      _barHidden.value = false;
    } else if (position.userScrollDirection == ScrollDirection.reverse &&
        position.pixels > AppHeader.height) {
      _barHidden.value = true;
    }
    // The next page is asked for two or three posts before the end, so it is
    // usually there when the person arrives.
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 1600) {
      ref
          .read(
              (_followingOnly ? followingFeedProvider : feedProvider).notifier)
          .loadFeed();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _introTimer?.cancel();
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _barHidden.dispose();
    super.dispose();
  }

  Future<void> _onReselect() async {
    if (!mounted) return;
    _barHidden.value = false;
    HapticFeedback.selectionClick();
    if (_scrollCtrl.hasClients && _scrollCtrl.offset > 0) {
      await _scrollCtrl.animateTo(0,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic);
      if (!mounted) return;
    }
    final indicator = _refreshKey.currentState;
    if (indicator != null) {
      await indicator.show();
    } else {
      await _refresh();
    }
  }

  Future<void> _refresh() async {
    await ref
        .read((_followingOnly ? followingFeedProvider : feedProvider).notifier)
        .loadFeed(refresh: true);
    if (!mounted) return;
    ref.invalidate(mutesProvider);
    ref.invalidate(storiesProvider);
    ref.invalidate(activeLivesProvider);
    ref.invalidate(feedFollowingIdsProvider);
    ref.invalidate(upcomingEventsProvider);
  }

  /// Shorter after a block or a hidden post, the list is at its top without a
  /// scroll: only its measures say so.
  Widget _barBackAtTop(Widget list) =>
      NotificationListener<ScrollMetricsNotification>(
          onNotification: (changed) {
            if (changed.depth == 0 && changed.metrics.pixels <= 0) {
              _barHidden.value = false;
            }
            return false;
          },
          child: list);

  @override
  Widget build(BuildContext context) {
    final activeFeed = _followingOnly ? followingFeedProvider : feedProvider;
    final feedAsync = ref.watch(activeFeed);
    final rings = ref.watch(storiesProvider).valueOrNull ?? [];
    final posts = feedAsync.valueOrNull ?? [];
    final visiblePosts = posts;
    final notifier = ref.read(activeFeed.notifier);

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      body: SafeArea(
        bottom: false,
        child: Column(children: [
          ClipRect(
            child: ValueListenableBuilder<bool>(
              valueListenable: _barHidden,
              child: _FeedTopBar(),
              builder: (context, hidden, bar) => AnimatedAlign(
                  key: const ValueKey('feed-bar'),
                  duration: AppMotion.duration(
                      context, const Duration(milliseconds: 220)),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.bottomCenter,
                  // Without animations every post would jump by its height.
                  heightFactor: hidden && !AppMotion.reduced(context) ? 0 : 1,
                  child: bar),
            ),
          ),
          Expanded(
            child: TickerMode(
                enabled: !_storyOpen,
                child: _barBackAtTop(RefreshIndicator(
              key: _refreshKey,
              color: AppColors.accentText,
              backgroundColor: AppColors.bgElevated,
              onRefresh: _refresh,
              child: CustomScrollView(
                controller: _scrollCtrl,
                physics: const AlwaysScrollableScrollPhysics(),
                scrollCacheExtent: const ScrollCacheExtent.pixels(1000),
                slivers: [
                  const SliverToBoxAdapter(child: _FeedSearch()),
                  SliverToBoxAdapter(
                      child: AppEntrance(
                          child: Padding(
                              padding:
                                  const EdgeInsets.only(top: 6, bottom: 2),
                              child: LiveStoryBar(
                                  key: TourSpot.stories,
                                  rings: rings,
                                  onStory: (open) {
                                    if (mounted) {
                                      setState(() => _storyOpen = open);
                                    }
                                  })))),
                  SliverToBoxAdapter(
                    child: _FeedToolbar(
                      followingOnly: _followingOnly,
                      onFilterChanged: (value) {
                        // The other list may be too short to scroll back up.
                        _barHidden.value = false;
                        setState(() => _followingOnly = value);
                        if (value) ref.invalidate(feedFollowingIdsProvider);
                      },
                    ),
                  ),
                  if (feedAsync.isLoading && feedAsync.valueOrNull == null) ...[
                    SliverToBoxAdapter(
                        child: Semantics(
                            label: tr('Нийтлэлүүдийг ачаалж байна'),
                            liveRegion: true,
                            child: SkeletonPulse(
                                child: Column(children: [
                              _SkeletonCard(),
                              _SkeletonCard()
                            ]))))
                  ] else if (feedAsync.hasError &&
                      feedAsync.valueOrNull == null)
                    SliverToBoxAdapter(
                      child: SizedBox(
                          height: 360,
                          child: _ErrorView(
                            message: feedAsync.error.toString(),
                            onRetry: _refresh,
                          )),
                    )
                  else ...[
                    if (visiblePosts.isEmpty)
                      SliverToBoxAdapter(
                          child: _EmptyFeed(
                        followingOnly: _followingOnly,
                        onPost: () => context.push(AppRoutes.createPost),
                        onBrowse: () => setState(() => _followingOnly = false),
                      ))
                    else
                      SliverList.builder(
                        itemCount: visiblePosts.length,
                        itemBuilder: (_, postIdx) {
                          final post = visiblePosts[postIdx];
                          final card = _PostCard(
                            key: ValueKey(post.id),
                            post: post,
                            isLast: postIdx == visiblePosts.length - 1,
                            onOpenFull: () =>
                                Navigator.of(context, rootNavigator: true)
                                    .push(MaterialPageRoute<void>(
                              builder: (_) => FeedViewerScreen(
                                posts: [
                                  for (final p in visiblePosts)
                                    if (p.mediaUrl != null ||
                                        p.mediaUrls.isNotEmpty)
                                      p
                                ],
                                initialIndex: [
                                  for (final p in visiblePosts)
                                    if (p.mediaUrl != null ||
                                        p.mediaUrls.isNotEmpty)
                                      p.id
                                ].indexOf(post.id).clamp(0, 1 << 20),
                                onOpenPost: (p) =>
                                    context.push('/post/${p.id}'),
                                onOpenAuthor: (p) =>
                                    context.push('/creator/${p.userId}'),
                                onLike: (p, wasLiked) => notifier
                                    .toggleLike(p.id, currentlyLiked: wasLiked),
                              ),
                            )),
                            onLike: () async {
                              final ok = await notifier.toggleLike(post.id);
                              if (ok && mounted) {
                                final updated = ref
                                    .read(activeFeed)
                                    .valueOrNull
                                    ?.where((p) => p.id == post.id)
                                    .firstOrNull;
                                final other = _followingOnly
                                    ? feedProvider
                                    : followingFeedProvider;
                                if (updated != null && ref.exists(other)) {
                                  ref.read(other.notifier).syncLike(updated);
                                }
                              }
                              if (!ok && context.mounted) {
                                ScaffoldMessenger.of(context)
                                    .showSnackBar(SnackBar(
                                  content: Text(
                                      tr('Лайк хадгалж чадсангүй. Дахин оролдоно уу.')),
                                ));
                              }
                            },
                          );
                          return postIdx < 4
                              ? AppEntrance(
                                  index: postIdx,
                                  still: _introDone,
                                  child: card)
                              : card;
                        },
                      ),
                    SliverToBoxAdapter(
                        child: _FeedFooter(
                      notifier: notifier,
                      hasPosts: visiblePosts.isNotEmpty,
                    )),
                  ],
                  SliverToBoxAdapter(
                      child: SizedBox(
                          height: MediaQuery.paddingOf(context).bottom)),
                ],
              ),
            ))),
          ),
        ]),
      ),
    );
  }
}

/// Filter identifiers are scoped to the signed-in account, independent of
/// the currently fetched feed page. Pull-to-refresh also refreshes this list.
final feedFollowingIdsProvider = FutureProvider<Set<String>>((ref) async {
  ref.watch(sessionUserIdProvider);
  return FollowService.myFollowingIds();
});

/// The search field at the top of the feed. It is a doorway: a tap opens the
/// search page with the keyboard already up.
class _FeedSearch extends StatelessWidget {
  const _FeedSearch();

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.page, AppSpacing.x2, AppSpacing.page, 0),
        child: Semantics(
          key: const ValueKey('feed-search'),
          button: true,
          label: tr('Хүн, газар хайх'),
          excludeSemantics: true,
          onTap: () => context.push('/search?typing=1'),
          child: _Press(
            scale: 0.98,
            onTap: () => context.push('/search?typing=1'),
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.x4, vertical: AppSpacing.x2),
              decoration: BoxDecoration(
                  color: AppColors.quiet, borderRadius: AppRadii.pillR),
              child: Row(children: [
                Icon(AppIcons.search,
                    size: 20, color: AppColors.textSecondary),
                const SizedBox(width: AppSpacing.x2),
                Expanded(
                    child: Text(tr('Хүн, газар, #hashtag хайх'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.textSecondary))),
              ]),
            ),
          ),
        ),
      );
}

class _FeedToolbar extends StatelessWidget {
  final bool followingOnly;
  final ValueChanged<bool> onFilterChanged;
  const _FeedToolbar(
      {required this.followingOnly, required this.onFilterChanged});

  /// One choice of the title's menu: what it is, what it shows, and a tick
  /// on the one in use.
  PopupMenuItem<String> _choice(
          String value, IconData icon, String title, String about,
          {bool chosen = false}) =>
      PopupMenuItem(
        value: value,
        padding: EdgeInsets.zero,
        child: Semantics(
          selected: chosen,
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.x3),
            decoration: BoxDecoration(
                color: chosen
                    ? AppColors.accentStart.withValues(alpha: 0.12)
                    : null,
                borderRadius: AppRadii.mdR),
            child: Row(children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: chosen ? AppColors.accentGradient : null,
                    color: chosen ? null : AppColors.bgSurface),
                child: Icon(icon,
                    size: 20,
                    color: chosen ? Colors.white : AppColors.textSecondary),
              ),
              const SizedBox(width: AppSpacing.x3),
              Expanded(
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: AppTextStyles.labelLg
                              .copyWith(color: AppColors.textPrimary)),
                      Text(about,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodyXs
                              .copyWith(color: AppColors.textSecondary)),
                    ]),
              ),
              if (chosen)
                Icon(Icons.check_circle_rounded,
                    size: 20, color: AppColors.accentText),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => Padding(
        // One row: the title is the filter itself (as in Instagram), so the
        // first post starts a row higher on the screen.
        padding: const EdgeInsets.fromLTRB(20, 0, 12, 0),
        child: Row(children: [
          Expanded(
              child: Align(
                  alignment: Alignment.centerLeft,
                  child: PopupMenuButton<String>(
                    tooltip: tr('Нийтлэлийн шүүлтүүр'),
                    position: PopupMenuPosition.under,
                    menuPadding: const EdgeInsets.all(AppSpacing.x2),
                    constraints: const BoxConstraints(minWidth: 280),
                    shape: RoundedRectangleBorder(
                        borderRadius: AppRadii.lgR),
                    onSelected: (value) {
                      if (value == 'events') {
                        // Root navigator дээр нээгдэж dock-ийг бүрхэнэ (DS-02);
                        // дэвсгэр, булан, бариулыг theme өгнө.
                        showAppSheet<void>(
                          context: context,
                          builder: (_) => const _FeedEventsSheet(),
                        );
                      } else {
                        onFilterChanged(value == 'following');
                      }
                    },
                    color: AppColors.bgElevated,
                    itemBuilder: (_) => [
                      _choice('all', Icons.auto_awesome_rounded, tr('Бүх нийтлэл'),
                          tr('Хотын шинэ зураг, бичлэг'),
                          chosen: !followingOnly),
                      _choice('following', Icons.favorite_rounded, tr('Дагаж буй'),
                          tr('Зөвхөн таны дагадаг хүмүүс'),
                          chosen: followingOnly),
                      _choice('events', Icons.celebration_rounded, tr('Эвентүүд'),
                          tr('Ойрын үдэшлэг, тоглолт')),
                    ],
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        // Large text on a narrow phone shrinks to fit.
                        Flexible(
                            child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Semantics(
                                    header: true,
                                    child: Text(
                                        followingOnly ? tr('Дагаж буй') : tr('Нийтлэл##Feed'),
                                        key: const ValueKey('feed-title'),
                                        maxLines: 1,
                                        style: AppTextStyles.h2.copyWith(
                                            fontSize: 20,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: -.3))))),
                        const SizedBox(width: 2),
                        Icon(Icons.keyboard_arrow_down_rounded,
                            color: AppColors.textSecondary, size: 26),
                      ]),
                    ),
                  ))),
          IconButton(
            key: TourSpot.reels,
            tooltip: tr('Богино видео'),
            onPressed: () => context.push(AppRoutes.reels),
            icon: SculptedIcon(Icons.movie_rounded,
                color: AppColors.textSecondary, size: 22),
          ),
        ]),
      );
}

class _FeedEventsSheet extends ConsumerWidget {
  const _FeedEventsSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final events = ref.watch(upcomingEventsProvider);
    return SafeArea(
        child: Padding(
      // Гарчиг theme-ийн бариулын яг доор эхэлнэ (AppSheetHeader дээд зайгүй).
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        // "Хаах" нь sheet-ийн өөрийн context-оор pop хийнэ.
        AppSheetHeader(title: tr('Эвентүүд'), showClose: true),
        if (events.hasError)
          Padding(
              padding: const EdgeInsets.all(20),
              child: Column(children: [
                Text(tr('Эвентүүдийг ачаалж чадсангүй.')),
                TextButton(
                    onPressed: () => ref.invalidate(upcomingEventsProvider),
                    child: Text(tr('Дахин оролдох'))),
              ]))
        else if (!events.isLoading && (events.valueOrNull?.isEmpty ?? true))
          Padding(
              padding: const EdgeInsets.all(24),
              child: Text(tr('Удахгүй болох эвент одоогоор алга.'),
                  style: AppTextStyles.bodyMd))
        else
          const EventsRail(),
      ]),
    ));
  }
}

// ─── Брэндийн толгой: мэдэгдлийн товчтой (DS-06 AppHeader). Мессеж доод самбарт ───
// Theme toggle өмнөх байрандаа (эхний үйлдэл). Уншаагүй мэдэгдлийн тоог
// GlassIconButton-ийн badge харуулна; дэлгэц уншигч "Мэдэгдэл, N шинэ".
class _FeedTopBar extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unread = ref.watch(unreadNotifCountProvider);
    return AppHeader.brand(
      showDivider: true,
      actions: [
        const ThemeToggleButton(),
        GlassIconButton(
          icon: AppIcons.notifications,
          tooltip: tr('Мэдэгдэл'),
          badgeCount: unread,
          onTap: () => context.push(AppRoutes.notifications),
        ),
      ],
    );
  }
}

// ─── Дарахад жижигрэх + hover cursor (веб мэдрэмж) ───
class _Press extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  const _Press(
      {required this.child, this.onTap, this.onLongPress, this.scale = 0.92});

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: PressFeedback(
            pressedScale: scale,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              onLongPress: onLongPress,
              child: child,
            )),
      );
}

// ─── Post card with double-tap like ───
class _PostCard extends ConsumerStatefulWidget {
  final Post post;
  final bool isLast;
  final VoidCallback onLike;

  /// Opens the full-screen viewer at this post (swipe for the next posts).
  final VoidCallback? onOpenFull;

  const _PostCard(
      {super.key,
      required this.post,
      this.isLast = false,
      required this.onLike,
      this.onOpenFull});

  @override
  ConsumerState<_PostCard> createState() => _PostCardState();
}

class _PostCardState extends ConsumerState<_PostCard>
    with SingleTickerProviderStateMixin {
  late AnimationController _heartCtrl;
  late Animation<double> _heartAnim;
  bool _showHeart = false;
  bool? _savedOverride; // optimistic; null бол provider-оос уншина
  bool _saving = false;
  bool _hidden = false;
  bool _captionOpen = false; // урт тайлбарыг тэр дор нь дэлгэсэн эсэх

  /// The #hashtags and @names of the caption open on a tap.
  late final _tagLinks = TagLinks((tag) => openTag(context, tag));

  void _onFeedSoundChanged() {
    if (mounted) setState(() {});
  }

  void _toggleFeedSound() => _feedMuted.value = !_feedMuted.value;

  /// A post with music plays it while mostly on screen, if the feed's sound
  /// is on (the speaker on the photo, or a tap on the song's name).
  Widget _withMusic(StorySong? song, Widget media) => song == null
      ? media
      : PostMusic(song: song, muted: _feedMuted.value, child: media);

  bool? _repostOverride;
  bool _reposting = false;
  bool get _reposted =>
      _repostOverride ??
      (ref.watch(repostIdsProvider).valueOrNull?.contains(widget.post.id) ??
          false);

  /// Хуваалцах цонх (Instagram шиг): дээр нь сүүлийн чатууд руу шууд
  /// илгээх, доор нь Messenger, Facebook, Instagram, Telegram г.м., холбоос
  /// хуулах, Story-доо нэмэх.
  Future<void> _sharePost() => showShareSheet(
      context,
      ShareContent(
          url: postLink(widget.post.id),
          title: postShareTitle(widget.post.author?.username,
              video: widget.post.mediaUrls.length <= 1 &&
                  _isVideoUrl(widget.post.mediaUrl ??
                      (widget.post.mediaUrls.isNotEmpty
                          ? widget.post.mediaUrls.first
                          : null)))),
      chatMessage: postChatMessage(widget.post.id),
      actions: [
        ShareAction(
            key: const ValueKey('share-to-story'),
            label: tr('Story-доо нэмэх'),
            icon: Icons.add_circle_outline_rounded,
            onSelected: () {
              if (mounted) sharePostToStory(context, ref, widget.post);
            }),
      ]);

  Future<void> _toggleRepost() async {
    if (_reposting) return;
    _reposting = true;
    final before = _reposted;
    setState(() => _repostOverride = !before);
    HapticFeedback.lightImpact();
    final now = await RepostService.toggle(widget.post.id);
    _reposting = false;
    if (!mounted) return;
    if (now == null) {
      setState(() => _repostOverride = before);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Repost хийж чадсангүй. Дахин оролдоно уу.'))));
      return;
    }
    setState(() => _repostOverride = now);
    ref.invalidate(repostIdsProvider);
    if (now) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(tr('Repost хийлээ. Таны профайлын Repost хэсэгт харагдана.')),
          duration: const Duration(seconds: 2)));
    }
  }

  @override
  void initState() {
    super.initState();
    _feedMuted.addListener(_onFeedSoundChanged);
    _heartCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 850),
    );
    // Эхний 55%-д уян "pop", сүүлийн 30%-д бүдгэрнэ (build дахь FadeTransition)
    _heartAnim = CurvedAnimation(
        parent: _heartCtrl,
        curve: const Interval(0.0, 0.55, curve: Curves.elasticOut));
    _heartCtrl.addStatusListener((s) {
      if (s == AnimationStatus.completed) {
        setState(() => _showHeart = false);
        _heartCtrl.reset();
      }
    });
  }

  /// Хадгалсан эсэх: optimistic override эсвэл нийтлэг provider-оос
  /// (бүх карт нэг л query хуваалцана — N+1 байхгүй)
  bool get _saved {
    final saves = ref.watch(savedPostIdsProvider);
    if (!_saving && !saves.isLoading && !saves.hasError && saves.hasValue) {
      return saves.value!.contains(widget.post.id);
    }
    return _savedOverride ??
        saves.valueOrNull?.contains(widget.post.id) ??
        false;
  }

  /// Who liked this post (a long press on the heart or its count).
  void _openLikers() =>
      openLikers(context, LikeTarget.post, widget.post.id);

  void _openCollections() {
    if (SupabaseService.currentUser == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(tr('Нэвтэрнэ үү'))));
      return;
    }
    HapticFeedback.mediumImpact();
    showSaveToCollectionSheet(context, postId: widget.post.id);
  }

  Future<void> _toggleSave() async {
    if (_saving) return;
    _saving = true;
    final owner = SupabaseService.currentUser?.id;
    final postId = widget.post.id;
    var wrote = false;
    try {
      if (owner == null) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(tr('Нэвтэрнэ үү'))));
        return;
      }
      if (ref.read(sessionUserIdProvider) != owner) return;
      if (ref.read(savedPostIdsProvider).hasError) {
        ref.invalidate(savedPostIdsProvider);
      }
      final saves = await ref.read(savedPostIdsProvider.future);
      if (!mounted ||
          SupabaseService.currentUser?.id != owner ||
          ref.read(sessionUserIdProvider) != owner ||
          widget.post.id != postId) {
        return;
      }
      final was = saves.contains(postId);
      setState(() => _savedOverride = !was);
      HapticFeedback.lightImpact();
      final err = await SavedService.toggle(postId, was);
      if (!mounted ||
          SupabaseService.currentUser?.id != owner ||
          ref.read(sessionUserIdProvider) != owner ||
          widget.post.id != postId) {
        return;
      }
      if (err != null) {
        // Бүтэлгүйтвэл rollback + мэдэгдэнэ (чимээгүй алдахгүй)
        setState(() => _savedOverride = was);
        // dangerFill дээр цагаан текст — хоёр горимд AA (DS-01)
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(err, style: const TextStyle(color: Colors.white)),
            backgroundColor: AppColors.dangerFill));
        return;
      }
      wrote = true;
      if (was) ref.invalidate(savedCollectionsProvider);
      // Refetch дуустал override-оо барина — icon буцаж анивчихгүй
      ref.invalidate(savedPostIdsProvider);
      await ref.read(savedPostIdsProvider.future);
      if (mounted &&
          SupabaseService.currentUser?.id == owner &&
          ref.read(sessionUserIdProvider) == owner &&
          widget.post.id == postId) {
        setState(() => _savedOverride = null);
        if (!was) showSavedSnack(context, ref, postId);
      }
    } catch (_) {
      if (mounted &&
          SupabaseService.currentUser?.id == owner &&
          ref.read(sessionUserIdProvider) == owner &&
          widget.post.id == postId) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(wrote ? savedPostRefreshError : savedPostReadError,
                style: const TextStyle(color: Colors.white)),
            backgroundColor: AppColors.dangerFill));
      }
    } finally {
      _saving = false;
    }
  }

  @override
  void dispose() {
    _feedMuted.removeListener(_onFeedSoundChanged);
    _tagLinks.dispose();
    _heartCtrl.dispose();
    super.dispose();
  }

  void _doubleTapLike() {
    HapticFeedback.mediumImpact();
    if (!widget.post.isLikedByMe) widget.onLike();
    if (AppMotion.reduced(context)) return;
    setState(() => _showHeart = true);
    _heartCtrl.forward();
  }

  @override
  Widget build(BuildContext context) {
    final author = widget.post.author;
    final venue = widget.post.venue;
    final venueName = widget.post.venueName ?? venue?.name;
    final caption = (widget.post.caption ?? '').trim();
    final mediaUrl = widget.post.mediaUrl ??
        (widget.post.mediaUrls.isNotEmpty ? widget.post.mediaUrls.first : null);
    final isVideo = widget.post.mediaUrls.length <= 1 && _isVideoUrl(mediaUrl);
    final song = postSong(widget.post);
    final liked = widget.post.isLikedByMe;
    // Өнгөт цагираг зөвхөн үзээгүй story-той зохиогч дээр — цагираг утгатай
    final hasStory = ref.watch(storiesProvider.select((a) =>
        a.valueOrNull?.any(
            (r) => r.userId == widget.post.userId && r.hasUnseenStories) ??
        false));

    if (_hidden) return const SizedBox.shrink();

    void openPost() => context.push('/post/${widget.post.id}');
    void openAuthor() => context.push('/creator/${widget.post.userId}');
    void openComments() => showCommentsSheet(context, widget.post.id,
        myPost: widget.post.userId == SupabaseService.currentUser?.id);

    // Instagram-style: full-width media, no card frame around the post.
    return Padding(
      // Постуудын хооронд нарийн зай: feed тасралтгүй гүйлгэгдэнэ.
      padding: const EdgeInsets.only(top: 2, bottom: AppSpacing.x2),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        // ── Зохиогч: нэр · хугацаа / газар ──
        Padding(
          padding: const EdgeInsets.fromLTRB(
              AppSpacing.x4, AppSpacing.x2, AppSpacing.x1, AppSpacing.x2),
          child: Row(children: [
            _Press(
              scale: 0.94,
              onTap: openAuthor,
              child: hasStory
                  ? AppAvatar(
                      imageUrl: author?.avatarUrl,
                      initial: author?.initial ?? '?',
                      size: 42,
                      showRing: true,
                    )
                  : DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border:
                            Border.all(color: AppColors.hairline2, width: 1),
                      ),
                      child: AppAvatar(
                        imageUrl: author?.avatarUrl,
                        initial: author?.initial ?? '?',
                        size: 42,
                      ),
                    ),
            ),
            const SizedBox(width: AppSpacing.x3),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: openAuthor,
                      child: Row(children: [
                        // Урт нэр эхэлж таслагдана — хугацаа үргэлж харагдана
                        Flexible(
                          child: Text(UserProfile.labelOf(author),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.labelLg.copyWith(
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.1)),
                        ),
                        if (author?.isVerified ?? false) ...[
                          const SizedBox(width: 3),
                          Icon(Icons.verified_rounded,
                              size: 14, color: AppColors.neonCyan),
                        ],
                      ]),
                    ),
                  ),
                  if (widget.post.userId == SupabaseService.currentUser?.id)
                    ContentReviewNotice(status: widget.post.moderationStatus),
                  const SizedBox(height: 2),
                  MouseRegion(
                    cursor: widget.post.venueRef == null
                        ? MouseCursor.defer
                        : SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.post.venueRef == null
                          ? null
                          : () => context.push(
                              '/place/${Uri.encodeComponent(widget.post.venueRef!)}'),
                      child: Text(
                        venueName == null
                            ? widget.post.timeAgo
                            : '${widget.post.timeAgo} · $venueName',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodyXs.copyWith(
                            fontSize: 12, color: AppColors.textSecondary),
                      ),
                    ),
                  ),
                  // The post's music; a tap turns the feed's sound on/off.
                  if (song != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child:
                          PostMusicLabel(song: song, onTap: _toggleFeedSound),
                    ),
                ],
              ),
            ),
            Tooltip(
              message: tr('Бусад'),
              child: _Press(
                onTap: () => showPostOptionsSheet(
                  context,
                  postId: widget.post.id,
                  authorId: widget.post.userId,
                  authorUsername:
                      (author?.username ?? 'user').replaceAll('@', ''),
                  isOwn: widget.post.userId == SupabaseService.currentUser?.id,
                  currentCaption: widget.post.caption,
                  onHide: () {
                    final undo = [
                      for (final feed in [feedProvider, followingFeedProvider])
                        if (ref.exists(feed))
                          ref.read(feed.notifier).hide(widget.post.id)
                    ];
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar() // its button is for the one before
                      ..showSnackBar(SnackBar(
                          content: Text(tr('Постыг нуулаа')),
                          persist: MediaQuery.accessibleNavigationOf(context),
                          action: SnackBarAction(
                              label: tr('Буцаах'),
                              onPressed: () {
                                for (final back in undo) {
                                  back();
                                }
                              })));
                  },
                  onBlocked: () {
                    if (!mounted) return;
                    setState(() => _hidden = true);
                    // Блоклосон хүний бүх пост feed-ээс тэр дор нь алга болно
                    ref
                        .read(feedProvider.notifier)
                        .removeAuthor(widget.post.userId);
                  },
                  onDelete: () async {
                    final ok = await ref
                        .read(feedProvider.notifier)
                        .deletePost(widget.post.id);
                    if (!mounted || !ok) return ok;
                    // Профайлын grid + ПОСТ тоо шинэчлэгдэнэ
                    ref.read(postsVersionProvider.notifier).state++;
                    ref.invalidate(currentProfileProvider);
                    setState(() => _hidden = true);
                    return true;
                  },
                  onEditCaption: (text) => ref
                      .read(feedProvider.notifier)
                      .editCaption(widget.post.id, text),
                ),
                // 44px хүрэх талбай — дүрс нь баруун ирмэгээс ~16px
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: Icon(AppIcons.more,
                        color: AppColors.textSecondary, size: 22),
                  ),
                ),
              ),
            ),
          ]),
        ),

        // ── Rounded media; double-tap retains the real like action. ──
        Padding(
          padding: EdgeInsets.zero,
          child: ClipRRect(
            borderRadius: BorderRadius.zero,
            child: _withMusic(
                song,
                GestureDetector(
                  onDoubleTap: _doubleTapLike,
                  // Tap opens the full-screen viewer at this post; swiping up
                  // shows the following feed posts (Instagram-style).
                  onTap: widget.onOpenFull ?? openPost,
                  child: Stack(children: [
                    if (widget.post.mediaUrls.length > 1)
                      _PostCarousel(urls: widget.post.mediaUrls)
                    else if (mediaUrl != null)
                      isVideo
                          ? _FeedVideo(url: mediaUrl, muted: _feedMuted.value)
                          : _FeedImage(url: mediaUrl)
                    else
                      const SizedBox.shrink(),

                    // Видео тэмдэг — медиа дээр тул цагаан + сүүдэр (хоёр горимд)
                    if (isVideo || song != null)
                      Positioned(
                        right: 10,
                        bottom: 10,
                        child: Semantics(
                          button: true,
                          label: _feedMuted.value ? tr('Дуу асаах') : tr('Дуу хаах'),
                          child: GestureDetector(
                            onTap: _toggleFeedSound,
                            child: Container(
                              width: 30,
                              height: 30,
                              decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  shape: BoxShape.circle),
                              child: Icon(
                                  _feedMuted.value
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                  size: 16,
                                  color: Colors.white),
                            ),
                          ),
                        ),
                      ),

                    // Давхар товшилтын зүрх — неон гэрэлтэй, зөөлөн бүдгэрч алга болно
                    if (_showHeart)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: Center(
                            child: FadeTransition(
                              opacity: Tween(begin: 1.0, end: 0.0).animate(
                                  CurvedAnimation(
                                      parent: _heartCtrl,
                                      curve: const Interval(0.7, 1.0,
                                          curve: Curves.easeIn))),
                              child: ScaleTransition(
                                scale: _heartAnim,
                                child: Icon(Icons.favorite_rounded,
                                    color: Colors.white,
                                    size: 92,
                                    shadows: [
                                      Shadow(
                                          color: AppColors.like
                                              .withValues(alpha: 0.75),
                                          blurRadius: 28),
                                      const Shadow(
                                          color: Color(0x59000000),
                                          blurRadius: 8),
                                    ]),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ]),
                )),
          ),
        ),

        // ── Үйлдлүүд — тод дүрс, 44px талбай, дүрсний ирмэг 16px-т ──
        Padding(
          padding: const EdgeInsets.fromLTRB(7, 7, 7, 0),
          child: LayoutBuilder(builder: (context, constraints) {
            final likes =
                widget.post.likesCount > 0 ? widget.post.formattedLikes : '';
            final comments = widget.post.commentsCount > 0
                ? widget.post.formattedComments
                : '';
            double actionWidth(String label) {
              if (label.isEmpty) return 44;
              final painter = TextPainter(
                text: TextSpan(
                    text: label,
                    style: AppTextStyles.labelLg.copyWith(
                      letterSpacing: 0,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    )),
                textScaler: MediaQuery.textScalerOf(context),
                textDirection: TextDirection.ltr,
                maxLines: 1,
              )..layout();
              final width = painter.width + 46;
              painter.dispose();
              return width < 44 ? 44 : width;
            }

            // Repost is offered on other people's posts when five 44px
            // targets fit; its width counts toward the inline decision.
            final showRepost = constraints.maxWidth >= 220 &&
                widget.post.userId != SupabaseService.currentUser?.id;
            final inlineCounts = actionWidth(likes) +
                    actionWidth(comments) +
                    88 +
                    (showRepost ? 44 : 0) <=
                constraints.maxWidth;
            return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    // Names for screen readers: the two were a bare icon and
                    // a number (a long press on the heart lists who liked, so
                    // no Tooltip here).
                    Semantics(
                      button: true,
                      toggled: liked,
                      enabled: true,
                      label: tr('Таалагдах'),
                      child: _ActionBtn(
                        onTap: () {
                          HapticFeedback.lightImpact();
                          widget.onLike();
                        },
                        onLongPress: _openLikers,
                        icon: liked ? AppIcons.likeActive : AppIcons.like,
                        color: liked ? AppColors.like : AppColors.textPrimary,
                        glow: liked,
                        label: inlineCounts ? likes : '',
                      ),
                    ),
                    Semantics(
                      button: true,
                      label: tr('Сэтгэгдэл'),
                      child: _ActionBtn(
                        onTap: openComments,
                        icon: Icons.chat_bubble_outline_rounded,
                        color: AppColors.textPrimary,
                        label: inlineCounts ? comments : '',
                      ),
                    ),
                    Tooltip(
                      message: tr('Хуваалцах'),
                      child: _ActionBtn(
                        // Чат руу илгээх, Messenger, Facebook, Instagram,
                        // Telegram г.м. руу шууд, эсвэл холбоос хуулах.
                        onTap: _sharePost,
                        icon: Icons.send_outlined,
                        color: AppColors.textPrimary,
                        label: '',
                      ),
                    ),
                    // Repost (not on my own posts), Instagram-style.
                    if (showRepost)
                      Tooltip(
                        message: _reposted ? tr('Repost-ийг болиулах') : 'Repost',
                        child: _ActionBtn(
                          onTap: _toggleRepost,
                          icon: Icons.repeat_rounded,
                          color: _reposted
                              ? const Color(0xFF34C759)
                              : AppColors.textPrimary,
                          label: '',
                        ),
                      ),
                    const Spacer(),
                    // Хадгалах — баруун талд ганцаараа
                    Tooltip(
                      message: _saved ? tr('Хадгалснаас хасах') : tr('Хадгалах'),
                      // Урт даралт цуглуулгын цонхонд — tooltip hover-оор л.
                      triggerMode: TooltipTriggerMode.manual,
                      child: _Press(
                        scale: 0.85,
                        onTap: _toggleSave,
                        // Удаан дарвал цуглуулга сонгох цонх.
                        onLongPress: _openCollections,
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
                            child: AnimatedSwitcher(
                              duration: AppMotion.duration(
                                  context, AppMotion.release),
                              switchInCurve: Curves.easeOutBack,
                              transitionBuilder: (c, a) => ScaleTransition(
                                  scale: Tween(begin: 0.7, end: 1.0).animate(a),
                                  child: c),
                              child: SculptedIcon(
                                  _saved ? AppIcons.saveActive : AppIcons.save,
                                  key: ValueKey(_saved),
                                  color: _saved
                                      ? AppColors.saved
                                      : AppColors.textPrimary,
                                  size: 24),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ]),
                  if (!inlineCounts)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(9, 2, 9, 4),
                      child: Wrap(spacing: 14, runSpacing: 4, children: [
                        if (likes.isNotEmpty)
                          GestureDetector(
                            onLongPress: _openLikers,
                            child: Text(tr('{0} лайк', [likes]),
                                style: AppTextStyles.bodySm),
                          ),
                        if (comments.isNotEmpty)
                          GestureDetector(
                            onTap: openPost,
                            child: Text(tr('{0} сэтгэгдэл', [comments]),
                                style: AppTextStyles.bodySm),
                          ),
                      ]),
                    ),
                ]);
          }),
        ),

        // ── Тайлбар — 14px, #tag/@нэр неон, урт бол "дэлгэрэнгүй" ──
        if (caption.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.x4, AppSpacing.x1, AppSpacing.x4, 0),
            child: LayoutBuilder(builder: (ctx, c) {
              final body = AppTextStyles.bodyMd.copyWith(height: 1.4);
              final span = TextSpan(style: body, children: [
                TextSpan(
                    text: UserProfile.labelOf(author),
                    style: AppTextStyles.labelLg.copyWith(
                        fontWeight: FontWeight.w700, letterSpacing: -0.1)),
                const TextSpan(text: ' '),
                ..._tagLinks.spans(caption, body),
              ]);
              final tp = TextPainter(
                text: span,
                maxLines: 2,
                textDirection: TextDirection.ltr,
                textScaler: MediaQuery.textScalerOf(ctx),
              )..layout(maxWidth: c.maxWidth);
              final over = tp.didExceedMaxLines;
              tp.dispose();
              return MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  // Эхний товшилт тэр дор нь дэлгэнэ, дараа нь пост руу
                  onTap: over && !_captionOpen
                      ? () => setState(() => _captionOpen = true)
                      : openPost,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text.rich(span,
                          maxLines: _captionOpen ? null : 2,
                          overflow: _captionOpen
                              ? TextOverflow.visible
                              : TextOverflow.ellipsis),
                      if (over && !_captionOpen)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(tr('дэлгэрэнгүй'),
                              style: AppTextStyles.bodySm.copyWith(
                                  color: AppColors.textTertiary,
                                  fontWeight: FontWeight.w500)),
                        ),
                    ],
                  ),
                ),
              );
            }),
          ),

        // ── Сэтгэгдэл — зөвхөн байгаа үед ──
        if (widget.post.commentsCount > 0)
          Padding(
            padding:
                const EdgeInsets.fromLTRB(AppSpacing.x4, 2, AppSpacing.x4, 0),
            child: _Press(
              scale: 0.97,
              onTap: openComments,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text(
                    widget.post.commentsCount == 1
                        ? tr('1 сэтгэгдэл харах')
                        : tr('Бүх {0} сэтгэгдлийг харах', [widget.post.formattedComments]),
                    style: AppTextStyles.bodySm
                        .copyWith(color: AppColors.textTertiary)),
              ),
            ),
          ),
      ]),
    );
  }
}

/// One sound choice for the whole feed, like Instagram: videos start muted,
/// tapping one turns sound on for every feed video until tapped again.
/// The feed's one sound switch (videos and post music), shared with the
/// post page.
ValueNotifier<bool> get _feedMuted => feedSoundMuted;

/// Instagram clamps feed media between 4:5 (portrait) and 1.91:1 (landscape).
double _clampFeedRatio(double r) => r.clamp(0.8, 1.91).toDouble();

/// Follows where the video of a post stands while the feed moves. It has a
/// player only near the screen: each one holds a decoder and its next seconds
/// also while it stands still, and a cheap phone has few decoders.
mixin _OnScreen<T extends StatefulWidget> on State<T> {
  ScrollPosition? _position;
  bool _near = false;
  bool _visible = false;

  /// [share] of its height is on the screen, its middle [off] the screen's.
  void _placed(double share, double off);

  /// The feed moved: where that brought the video is known after the frame.
  bool _looks = false;
  void _look() {
    if (_looks) return;
    _looks = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _looks = false;
      _check();
    });
  }

  void _show(bool visible) {
    if (visible != _visible) setState(() => _visible = visible);
  }

  void _check() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return;
    final height = box.size.height;
    if (height <= 0) return;
    final screen = MediaQuery.sizeOf(context).height;
    final top = box.localToGlobal(Offset.zero).dy;
    final bottom = top + height;
    final near = top < screen + 200 && bottom > -200;
    if (near != _near) setState(() => _near = near);
    _placed((bottom.clamp(0.0, screen) - top.clamp(0.0, screen)) / height,
        ((top + bottom - screen) / 2).abs());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Scrollable.maybeOf(context)?.position;
    if (next != _position) {
      _position?.removeListener(_look);
      _position = next?..addListener(_look);
    }
    _look();
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _look();
  }

  @override
  void dispose() {
    _position?.removeListener(_look);
    super.dispose();
  }
}

/// Feed photo at its own shape (clamped like Instagram), never cropped to 4:3.
class _FeedImage extends StatefulWidget {
  final String url;
  const _FeedImage({required this.url});
  @override
  State<_FeedImage> createState() => _FeedImageState();
}

class _FeedImageState extends State<_FeedImage> {
  double? _shape; // as it is drawn

  @override
  Widget build(BuildContext context) {
    final ratio = _clampFeedRatio((_shape = photoShapes[widget.url]) ?? 0.8);
    return AspectRatio(
      aspectRatio: ratio,
      // Two fingers pull the photo larger, above the page.
      child: PinchZoom(
          child: AuthorizedImage(
        imageUrl: widget.url,
        width: double.infinity,
        fit: BoxFit.cover,
        memCacheWidth: 1080,
        fadeInDuration: const Duration(milliseconds: 180),
        onSize: (size) {
          learnShape(widget.url, size);
          if (mounted && photoShapes[widget.url] != _shape) setState(() {});
        },
        placeholder: (_, __) => Container(color: AppColors.bgSurface),
        // The same mark a picture of a carousel gets when it does not load.
        errorWidget: (_, __, ___) => Container(
          color: AppColors.bgSurface,
          child: Center(
              child: Icon(AppIcons.imageBroken,
                  size: 34, color: AppColors.textTertiary)),
        ),
      )),
    );
  }
}

/// Feed video: whole, in its own shape; only one taller than 4:5 is cut there,
/// as a tall photo is, and a tap shows all of it. Plays silently while mostly
/// on screen and nearest to its middle (Instagram).
class _FeedVideo extends StatefulWidget {
  final String url;
  final bool muted;
  const _FeedVideo({required this.url, required this.muted});
  @override
  State<_FeedVideo> createState() => _FeedVideoState();
}

class _FeedVideoState extends State<_FeedVideo> with _OnScreen {
  /// The ones mostly on the screen, by how far they are off its middle. Two
  /// wide videos fit there, and both would be heard.
  static final _shown = <_FeedVideoState, double>{};
  double? _shape; // as it is drawn

  void _learn(Size size) {
    learnShape(widget.url, size);
    if (!mounted || photoShapes[widget.url] == _shape) return;
    setState(() {});
    // A smaller frame may stand on the screen as a whole now.
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The first post is laid out before images above it settle; look again
    // so the top video starts without needing a scroll.
    Future<void>.delayed(const Duration(milliseconds: 400), _check);
  }

  @override
  void _placed(double share, double off) {
    if (share >= .6) {
      _shown[this] = off;
    } else {
      _shown.remove(this);
      _show(false);
    }
    _FeedVideoState? first;
    for (final video in _shown.keys) {
      if (first == null || _shown[video]! < _shown[first]!) first = video;
    }
    for (final video in _shown.keys) {
      video._show(video == first);
    }
  }

  @override
  void dispose() {
    _shown.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Its still picture comes long before it and has the same shape: the
    // posts below do not move when the video starts.
    final still = PostGridThumbnail(
        url: widget.url,
        onSize: _learn,
        fallback: Container(color: AppColors.bgSurface));
    return AspectRatio(
      aspectRatio: math.max(4 / 5, (_shape = photoShapes[widget.url]) ?? 0),
      // The video keeps playing while two fingers hold it larger.
      child: PinchZoom(
          child: !_near
              ? still
              : NetworkVideo(
                  url: widget.url,
                  cover: true,
                  onSize: _learn,
                  placeholder: still,
                  autoplay: true,
                  active: _visible,
                  muted: widget.muted,
                  showControls: false,
                  showPlayBadge: false,
                )),
    );
  }
}

// ─── Олон зурагтай пост carousel ───
class _PostCarousel extends StatefulWidget {
  final List<String> urls;
  const _PostCarousel({required this.urls});
  @override
  State<_PostCarousel> createState() => _PostCarouselState();
}

class _PostCarouselState extends State<_PostCarousel> with _OnScreen {
  final _ctrl = PageController();
  int _page = 0;

  /// As long as the button of its video can be pressed.
  @override
  void _placed(double share, double off) => _show(share >= .15);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Instagram carousels use one fixed portrait frame.
    return AspectRatio(
      aspectRatio: 4 / 5,
      child: Stack(children: [
        // Веб дээр хулганаар чирж гүйлгэнэ (анхдагч нь зөвхөн touch —
        // desktop дээр 2 дахь зураг руу хүрэх боломжгүй байсан)
        ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(dragDevices: {
            PointerDeviceKind.touch,
            PointerDeviceKind.mouse,
            PointerDeviceKind.trackpad,
            PointerDeviceKind.stylus,
          }),
          child: PageView.builder(
            controller: _ctrl,
            itemCount: widget.urls.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (_, i) {
              final url = widget.urls[i];
              if (_isVideoUrl(url)) {
                return !_near
                    ? const SizedBox.shrink()
                    : PinchZoom(
                        child: NetworkVideo(url: url, active: _visible));
              }
              return PinchZoom(
                  child: AuthorizedImage(
                imageUrl: url,
                width: double.infinity,
                fit: BoxFit.cover,
                memCacheWidth: 900,
                fadeInDuration: const Duration(milliseconds: 180),
                placeholder: (_, __) => Container(color: AppColors.bgSurface),
                errorWidget: (_, __, ___) => Container(
                  color: AppColors.bgSurface,
                  child: Center(
                      child: Icon(AppIcons.imageBroken,
                          size: 34, color: AppColors.textTertiary)),
                ),
              ));
            },
          ),
        ),
        // Тоо (1/3) — медиа дээр тул үргэлж харанхуй шил
        Positioned(
          top: 12,
          right: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: AppRadii.pillR,
              border: Border.all(
                  color: Colors.white.withValues(alpha: 0.18), width: 0.8),
            ),
            child: Text('${_page + 1}/${widget.urls.length}',
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()])),
          ),
        ),
        // Цэгүүд — гэрэлтэй зураг дээр ч уншигдахаар бараан pill дотор,
        // идэвхтэй нь неон капсул
        Positioned(
          bottom: 12,
          left: 0,
          right: 0,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.35),
                borderRadius: AppRadii.pillR,
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < widget.urls.length; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOut,
                    width: i == _page ? 14 : 6,
                    height: 6,
                    margin: const EdgeInsets.symmetric(horizontal: 2.5),
                    decoration: BoxDecoration(
                      borderRadius: AppRadii.pillR,
                      color: i == _page
                          ? AppColors.neonCyanDark
                          : Colors.white.withValues(alpha: 0.5),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ]),
    );
  }
}

class _ActionBtn extends StatelessWidget {
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final IconData icon;
  final Color color;
  final String label;

  /// Лайкласан зүрх — харанхуй горимд неон ягаан гэрэлтэнэ
  final bool glow;

  const _ActionBtn({
    required this.onTap,
    this.onLongPress,
    required this.icon,
    required this.color,
    required this.label,
    this.glow = false,
  });

  @override
  Widget build(BuildContext context) => _Press(
        scale: 0.88,
        onTap: onTap,
        onLongPress: onLongPress,
        // 44×44 хүрэх талбай; дүрс солигдоход (лайк) нэг удаа "pop"
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AnimatedSwitcher(
                  duration: AppMotion.duration(context, AppMotion.release),
                  switchInCurve: Curves.easeOutBack,
                  transitionBuilder: (c, a) => ScaleTransition(
                      scale: Tween(begin: 0.7, end: 1.0).animate(a), child: c),
                  child: SculptedIcon(icon,
                      key: ValueKey(icon),
                      color: color,
                      size: 24,
                      active: glow),
                ),
                // Тоо байхгүй бол дүрс ганцаараа (хоосон зай үлдээхгүй)
                if (label.isNotEmpty) ...[
                  const SizedBox(width: AppSpacing.x1),
                  Text(label,
                      style: AppTextStyles.labelLg.copyWith(
                          color: AppColors.textPrimary,
                          letterSpacing: 0,
                          fontFeatures: const [FontFeature.tabularFigures()])),
                ],
              ],
            ),
          ),
        ),
      );
}

// ─── Feed footer: spinner / retry / төгсгөл ───
class _FeedFooter extends StatelessWidget {
  final FeedNotifier notifier;
  final bool hasPosts;
  const _FeedFooter({required this.notifier, required this.hasPosts});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: notifier.pageError,
        builder: (_, err, __) {
          if (err) {
            // Хуудас ачаалж чадсангүй — retry товч
            return Padding(
              padding: const EdgeInsets.all(20),
              child: OwlLoading(
                  size: 36,
                  state: OwlLoadingState.error,
                  message: tr('Нийтлэлүүдийг ачаалж чадсангүй'),
                  onRetry: () => notifier.loadFeed()),
            );
          }
          return ValueListenableBuilder<bool>(
            valueListenable: notifier.hasMore,
            builder: (_, more, __) {
              if (more) {
                return ValueListenableBuilder<bool>(
                  valueListenable: notifier.isFetching,
                  builder: (_, fetching, __) => Padding(
                    padding: const EdgeInsets.all(24),
                    child: Center(
                        child: fetching
                            ? OwlLoading(
                                size: 32,
                                message: tr('Дараагийн нийтлэлүүдийг ачаалж байна'))
                            : TextButton.icon(
                                onPressed: () => notifier.loadFeed(),
                                icon: const Icon(Icons.expand_more_rounded),
                                label: Text(
                                    tr('Дараагийн нийтлэлүүдийг ачаалах')))),
                  ),
                );
              }
              if (!hasPosts) return const SizedBox.shrink();
              // Фийдийн төгсгөл
              return Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
                child: Center(
                  child: Text(tr('Одоогийн нийтлэлүүдийг бүгдийг үзлээ.'),
                      style: AppTextStyles.bodySm
                          .copyWith(color: AppColors.textTertiary)),
                ),
              );
            },
          );
        },
      );
}

// ─── Empty feed ───
class _EmptyFeed extends StatelessWidget {
  final VoidCallback onPost, onBrowse;
  final bool followingOnly;
  const _EmptyFeed(
      {required this.onPost,
      required this.onBrowse,
      this.followingOnly = false});

  @override
  Widget build(BuildContext context) => EmptyState(
        illustration: 'assets/images/illustrations/empty_feed.svg',
        title: followingOnly
            ? tr('Дагаж буй хүмүүсийн нийтлэл')
            : tr('Нийтлэл алга байна'),
        subtitle: followingOnly
            ? tr('Таны дагадаг хүмүүсийн шинэ нийтлэл энд харагдана. Бүх нийтлэлээс сонирхол нэгтэй хүмүүсээ олоорой.')
            : tr('Өнөө шөнийн мөчөө хамгийн түрүүнд хуваалцаарай.'),
        action: followingOnly
            ? TextButton.icon(
                onPressed: onBrowse,
                icon: const Icon(Icons.explore_outlined),
                label: Text(tr('Бүх нийтлэл үзэх')))
            // Хоосон төлвийн primary CTA — нэг GradientButton (DS-03)
            : GradientButton(
                label: tr('Зураг оруулах'),
                icon: const Icon(AppIcons.add, size: 18),
                size: GradientButtonSize.md,
                fullWidth: false,
                onPressed: onPost,
              ),
      );
}

// ─── Error view ───
class _ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _ErrorView({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: OwlLoading(
              size: 56,
              state: OwlLoadingState.error,
              message: tr('Нийтлэлүүдийг ачаалж чадсангүй'),
              detail: tr('Холболтоо шалгаад дахин оролдоорой.'),
              onRetry: onRetry),
        ),
      );
}

// Skeleton uses the same media geometry as loaded posts.
class _SkeletonCard extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.x2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(children: [
                _box(w: 36, h: 36, r: 18),
                const SizedBox(width: 12),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _box(w: 140, h: 12),
                  const SizedBox(height: 6),
                  _box(w: 80, h: 9),
                ]),
              ]),
            ),
            Padding(
              padding: EdgeInsets.zero,
              child: AspectRatio(aspectRatio: 4 / 5, child: _box(r: 0)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
              child: Row(children: [
                _box(w: 26, h: 26, r: 8),
                const SizedBox(width: 18),
                _box(w: 26, h: 26, r: 8),
                const SizedBox(width: 18),
                _box(w: 26, h: 26, r: 8),
                const Spacer(),
                _box(w: 26, h: 26, r: 8),
              ]),
            ),
          ],
        ),
      );

  Widget _box({double? w, double? h, double r = 8}) => Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
          color: AppColors.bgSurface,
          borderRadius: BorderRadius.circular(r),
        ),
      );
}
