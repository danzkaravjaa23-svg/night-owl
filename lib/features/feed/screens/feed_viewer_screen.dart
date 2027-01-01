import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/post_grid_thumbnail.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/photo_viewer.dart' show ZoomPhoto;
import '../../../core/widgets/pinch_zoom.dart';
import '../../../core/widgets/swipe_back.dart';
import '../../../models/post.dart';
import '../widgets/comments_sheet.dart';
import '../widgets/likers_sheet.dart';
import '../widgets/tagged_text.dart';
import '../../post/widgets/post_music.dart';
import '../../../models/user_profile.dart';
import '../../../core/l10n/tr.dart';

/// Full-screen viewer for the feed: opens at the tapped post and swipes up
/// through the following posts (photos and videos), like Instagram.
class FeedViewerScreen extends StatefulWidget {
  final List<Post> posts;
  final int initialIndex;

  /// Opens a post's detail page (comments, likes) from the feed's context.
  final void Function(Post post) onOpenPost;

  /// Opens an author's profile from the feed's context.
  final void Function(Post post) onOpenAuthor;

  /// Likes or unlikes a post in place; returns true when the server accepted.
  final Future<bool> Function(Post post, bool wasLiked)? onLike;

  const FeedViewerScreen({
    super.key,
    required this.posts,
    required this.initialIndex,
    required this.onOpenPost,
    required this.onOpenAuthor,
    this.onLike,
  });

  @override
  State<FeedViewerScreen> createState() => _FeedViewerScreenState();
}

class _FeedViewerScreenState extends State<FeedViewerScreen> {
  late final PageController _pages =
      PageController(initialPage: widget.initialIndex);
  late int _current = widget.initialIndex;
  bool _muted = false;

  /// The photo in front is zoomed: a finger moves it, not the pages.
  bool _zoomed = false;

  /// The posts with what was done here: a page that was swiped away is built
  /// again from them.
  late final _posts = [...widget.posts];

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<bool> _like(int i, bool wasLiked) async {
    final ok = await widget.onLike!(_posts[i], wasLiked);
    if (ok) {
      _posts[i] = _posts[i].copyWith(
          isLikedByMe: !wasLiked,
          likesCount: _posts[i].likesCount + (wasLiked ? -1 : 1));
    }
    return ok;
  }

  void _commented(int i, int by) {
    if (!mounted) return;
    setState(() => _posts[i] =
        _posts[i].copyWith(commentsCount: _posts[i].commentsCount + by));
  }

  void _leaveThen(void Function(Post) action, Post post) {
    Navigator.of(context).pop();
    action(post);
  }

  /// Who liked [post]; a chosen person's profile replaces this viewer, like
  /// the author's does.
  Future<void> _openLikers(Post post) async {
    final router = GoRouter.maybeOf(context);
    final person =
        await showLikersSheet(context, LikeTarget.post, post.id, dark: true);
    if (person == null || !mounted || router == null) return;
    Navigator.of(context).pop();
    router.push('/creator/$person');
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    // A swipe to the right anywhere goes back, like Reels (tester request:
    // the screen edge alone was easy to miss). A photo carousel keeps its
    // own sideways swipes; pulling right past its first photo goes back.
    return Scaffold(
      backgroundColor: Colors.black,
      body: SwipeBack(
        key: const ValueKey('viewer-swipe-back'),
        enabled: !_zoomed && Navigator.of(context).canPop(),
        onBack: () => Navigator.of(context).maybePop(),
        child: Stack(children: [
          PageView.builder(
            controller: _pages,
            physics: _zoomed ? const NeverScrollableScrollPhysics() : null,
            scrollDirection: Axis.vertical,
            itemCount: _posts.length,
            onPageChanged: (i) => setState(() => _current = i),
            itemBuilder: (_, i) => _ViewerPage(
              key: ValueKey(_posts[i].id),
              post: _posts[i],
              active: i == _current,
              muted: _muted,
              onOpenPost: () => _leaveThen(widget.onOpenPost, _posts[i]),
              onOpenAuthor: () => _leaveThen(widget.onOpenAuthor, _posts[i]),
              onLike: widget.onLike == null
                  ? null
                  : (wasLiked) => _like(i, wasLiked),
              onLikers: () => _openLikers(_posts[i]),
              onCommented: (by) => _commented(i, by),
              onSwipeBack: () => Navigator.of(context).maybePop(),
              zoomed: _zoomed,
              onZoomed: (zoomed) => setState(() => _zoomed = zoomed),
            ),
          ),
          // 2 px less on each side: the 40 px circle keeps its place inside
          // a 44 px target.
          Positioned(
            top: top + 4,
            left: 6,
            child: _RoundButton(
              icon: Icons.close_rounded,
              label: tr('Хаах'),
              onTap: () => Navigator.of(context).pop(),
            ),
          ),
          Positioned(
            top: top + 4,
            right: 6,
            child: _RoundButton(
              icon: _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              label: _muted ? tr('Дуу асаах') : tr('Дуу хаах'),
              onTap: () => setState(() => _muted = !_muted),
            ),
          ),
        ]),
      ),
    );
  }
}

class _ViewerPage extends StatefulWidget {
  final Post post;
  final bool active;
  final bool muted;
  final VoidCallback onOpenPost;
  final VoidCallback onOpenAuthor;
  final Future<bool> Function(bool wasLiked)? onLike;
  final VoidCallback onLikers;
  final void Function(int by) onCommented;

  /// A carousel keeps its sideways swipes; pulling right past its first
  /// photo goes back like the rest of the viewer.
  final VoidCallback? onSwipeBack;
  final bool zoomed;
  final ValueChanged<bool> onZoomed;
  const _ViewerPage({
    super.key,
    required this.post,
    required this.active,
    required this.muted,
    required this.onOpenPost,
    required this.onOpenAuthor,
    this.onLike,
    required this.onLikers,
    required this.onCommented,
    this.onSwipeBack,
    required this.zoomed,
    required this.onZoomed,
  });

  @override
  State<_ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<_ViewerPage> {
  bool _captionOpen = false;
  late bool _liked = widget.post.isLikedByMe;
  late int _likes = widget.post.likesCount;
  bool _heart = false;
  bool _liking = false;

  /// How far a finger has pulled right past the carousel's first photo.
  double _edgePull = 0;
  bool _wentBack = false;

  bool _onCarouselScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.horizontal) return false;
    if (n is OverscrollNotification &&
        n.dragDetails != null &&
        n.overscroll < 0 &&
        n.metrics.pixels <= n.metrics.minScrollExtent) {
      _edgePull -= n.overscroll;
      if (_edgePull > 56 && !_wentBack) {
        _wentBack = true;
        HapticFeedback.selectionClick();
        widget.onSwipeBack?.call();
      }
    } else if (n is ScrollStartNotification || n is ScrollEndNotification) {
      _edgePull = 0;
    }
    return false;
  }

  Future<void> _like({bool onlyLike = false}) async {
    final onLike = widget.onLike;
    if (onLike == null) return widget.onOpenPost();
    if (onlyLike && _liked) return _burst();
    // One answer at a time: a like and its undo sent together could land in
    // either order.
    if (_liking) return;
    _liking = true;
    final was = _liked;
    HapticFeedback.lightImpact();
    setState(() {
      _liked = !was;
      _likes += was ? -1 : 1;
    });
    if (!was) _burst();
    final bool ok;
    try {
      ok = await onLike(was);
    } finally {
      _liking = false;
    }
    if (!ok && mounted) {
      setState(() {
        _liked = was;
        _likes += was ? 1 : -1;
      });
    }
  }

  void _burst() {
    setState(() => _heart = true);
    Future.delayed(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _heart = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final post = widget.post;
    final urls = post.mediaUrls.isNotEmpty
        ? post.mediaUrls
        : [if (post.mediaUrl != null) post.mediaUrl!];
    final caption = (post.caption ?? '').trim();
    final bottom = MediaQuery.paddingOf(context).bottom;
    final author = post.author;
    final song = postSong(post);

    Widget media(String url) => isVideoUrl(url.split('?').first)
        // A photo here is zoomed and stays zoomed; a video is pulled
        // larger with two fingers and goes back, as in the feed.
        ? PinchZoom(
            child: NetworkVideo(
            url: url,
            autoplay: true,
            active: widget.active,
            muted: widget.muted,
            showControls: false,
            showPlayBadge: false,
            fullPage: true,
            placeholder: PostGridThumbnail(
                url: url,
                fit: BoxFit.contain,
                fallback: const SizedBox.shrink()),
          ))
        : ZoomPhoto(
            onZoomed: widget.onZoomed,
            child: Center(
              child: AuthorizedImage(
                imageUrl: url,
                width: double.infinity,
                fit: BoxFit.contain,
                memCacheWidth: 1440,
                // Not a black page with nothing on it.
                errorWidget: (_, __, ___) => const Center(
                    child: Icon(AppIcons.imageBroken,
                        size: 34, color: Colors.white54)),
              ),
            ),
          );

    final page = Stack(fit: StackFit.expand, children: [
      GestureDetector(
        onDoubleTap: () => _like(onlyLike: true),
        child: urls.isEmpty
            ? const SizedBox.shrink()
            : urls.length == 1
                ? media(urls.first)
                : NotificationListener<ScrollNotification>(
                    onNotification: _onCarouselScroll,
                    // Clamped, so a pull past the first photo is reported
                    // instead of bouncing.
                    child: PageView(
                        physics: widget.zoomed
                            ? const NeverScrollableScrollPhysics()
                            : const PageScrollPhysics(
                                parent: ClampingScrollPhysics()),
                        children: [for (final u in urls) media(u)]),
                  ),
      ),
      IgnorePointer(
        child: Center(
          child: AnimatedScale(
            scale: _heart ? 1 : 0,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutBack,
            child: const Icon(Icons.favorite_rounded,
                color: Colors.white,
                size: 96,
                shadows: [Shadow(color: Color(0x66000000), blurRadius: 12)]),
          ),
        ),
      ),
      // Readable text over any media.
      const Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        height: 260,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Color(0xCC000000), Color(0x00000000)],
              ),
            ),
          ),
        ),
      ),
      Positioned(
        left: 16,
        right: 72,
        bottom: bottom + 20,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(
              onTap: widget.onOpenAuthor,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                AppAvatar(
                    imageUrl: author?.avatarUrl,
                    initial: author?.initial ?? '?',
                    size: 32),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(UserProfile.labelOf(author),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.labelLg.copyWith(
                          color: Colors.white, fontWeight: FontWeight.w700)),
                ),
                const SizedBox(width: 8),
                Text(post.timeAgo,
                    style:
                        AppTextStyles.bodySm.copyWith(color: Colors.white70)),
              ]),
            ),
            if (song != null) ...[
              const SizedBox(height: 6),
              PostMusicLabel(song: song, onDark: true),
            ],
            if (caption.isNotEmpty) ...[
              const SizedBox(height: 8),
              GestureDetector(
                onTap: () => setState(() => _captionOpen = !_captionOpen),
                child: TaggedText(caption,
                    tagColor: Colors.white,
                    maxLines: _captionOpen ? 12 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyMd
                        .copyWith(color: Colors.white, height: 1.4)),
              ),
            ],
          ],
        ),
      ),
      Positioned(
        // The column is 72 wide for the word under the icon; 2 from the edge
        // keeps the icons where they were.
        right: 2,
        bottom: bottom + 24,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _SideAction(
            icon:
                _liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            color: _liked ? const Color(0xFFFF3B5C) : Colors.white,
            label: _likes > 0 ? '$_likes' : tr('Лайк'),
            onTap: _like,
            onLongPress: widget.onLikers,
          ),
          const SizedBox(height: 18),
          _SideAction(
            icon: Icons.chat_bubble_outline_rounded,
            label:
                post.commentsCount > 0 ? post.formattedComments : tr('Сэтгэгдэл##Comment'),
            onTap: () => showCommentsSheet(context, post.id,
                myPost: post.userId == SupabaseService.currentUser?.id,
                onCount: widget.onCommented),
          ),
          const SizedBox(height: 18),
          // The post's own page: share, save, edit, delete, report.
          _SideAction(
            icon: AppIcons.more,
            label: tr('Бусад'),
            onTap: widget.onOpenPost,
          ),
        ]),
      ),
    ]);
    // The whole screen is this post: its music plays while it is the page
    // in front and the sound is on (the speaker at the top right).
    return song == null
        ? page
        : PostMusic(
            song: song,
            muted: widget.muted,
            active: widget.active,
            measure: false,
            child: page);
  }
}

class _SideAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Color color;
  const _SideAction(
      {required this.icon,
      required this.label,
      required this.onTap,
      this.onLongPress,
      this.color = Colors.white});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          onTap: onTap,
          onLongPress: onLongPress,
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            // Wide enough for "Сэтгэгдэл": at 56 it was cut to "Сэтгэгд…".
            width: 72,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, color: color, size: 30, shadows: const [
                Shadow(color: Color(0x99000000), blurRadius: 6)
              ]),
              const SizedBox(height: 4),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodyXs.copyWith(color: Colors.white)),
            ]),
          ),
        ),
      );
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _RoundButton(
      {required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    shape: BoxShape.circle),
                child: Icon(icon, color: Colors.white, size: 22),
              ),
            ),
          ),
        ),
      );
}
