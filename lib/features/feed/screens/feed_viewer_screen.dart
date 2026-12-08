import 'package:flutter/material.dart';

import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/network_video.dart';
import '../../../models/post.dart';

/// Full-screen viewer for the feed: opens at the tapped post and swipes up
/// through the following posts (photos and videos), like Instagram.
class FeedViewerScreen extends StatefulWidget {
  final List<Post> posts;
  final int initialIndex;

  /// Opens a post's detail page (comments, likes) from the feed's context.
  final void Function(Post post) onOpenPost;

  /// Opens an author's profile from the feed's context.
  final void Function(Post post) onOpenAuthor;

  const FeedViewerScreen({
    super.key,
    required this.posts,
    required this.initialIndex,
    required this.onOpenPost,
    required this.onOpenAuthor,
  });

  @override
  State<FeedViewerScreen> createState() => _FeedViewerScreenState();
}

class _FeedViewerScreenState extends State<FeedViewerScreen> {
  late final PageController _pages =
      PageController(initialPage: widget.initialIndex);
  late int _current = widget.initialIndex;
  bool _muted = false;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _leaveThen(void Function(Post) action, Post post) {
    Navigator.of(context).pop();
    action(post);
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(children: [
        PageView.builder(
          controller: _pages,
          scrollDirection: Axis.vertical,
          itemCount: widget.posts.length,
          onPageChanged: (i) => setState(() => _current = i),
          itemBuilder: (_, i) => _ViewerPage(
            key: ValueKey(widget.posts[i].id),
            post: widget.posts[i],
            active: i == _current,
            muted: _muted,
            onOpenPost: () => _leaveThen(widget.onOpenPost, widget.posts[i]),
            onOpenAuthor: () =>
                _leaveThen(widget.onOpenAuthor, widget.posts[i]),
          ),
        ),
        Positioned(
          top: top + 6,
          left: 8,
          child: _RoundButton(
            icon: Icons.close_rounded,
            label: 'Хаах',
            onTap: () => Navigator.of(context).pop(),
          ),
        ),
        Positioned(
          top: top + 6,
          right: 8,
          child: _RoundButton(
            icon: _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
            label: _muted ? 'Дуу асаах' : 'Дуу хаах',
            onTap: () => setState(() => _muted = !_muted),
          ),
        ),
      ]),
    );
  }
}

class _ViewerPage extends StatefulWidget {
  final Post post;
  final bool active;
  final bool muted;
  final VoidCallback onOpenPost;
  final VoidCallback onOpenAuthor;
  const _ViewerPage({
    super.key,
    required this.post,
    required this.active,
    required this.muted,
    required this.onOpenPost,
    required this.onOpenAuthor,
  });

  @override
  State<_ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<_ViewerPage> {
  bool _captionOpen = false;

  @override
  Widget build(BuildContext context) {
    final post = widget.post;
    final urls = post.mediaUrls.isNotEmpty
        ? post.mediaUrls
        : [if (post.mediaUrl != null) post.mediaUrl!];
    final caption = (post.caption ?? '').trim();
    final bottom = MediaQuery.paddingOf(context).bottom;
    final author = post.author;

    Widget media(String url) => isVideoUrl(url.split('?').first)
        ? NetworkVideo(
            url: url,
            autoplay: true,
            active: widget.active,
            muted: widget.muted,
            showControls: false,
          )
        : InteractiveViewer(
            minScale: 1,
            maxScale: 4,
            child: Center(
              child: AuthorizedImage(
                imageUrl: url,
                width: double.infinity,
                fit: BoxFit.contain,
                memCacheWidth: 1440,
              ),
            ),
          );

    return Stack(fit: StackFit.expand, children: [
      if (urls.isEmpty)
        const SizedBox.shrink()
      else if (urls.length == 1)
        media(urls.first)
      else
        PageView(children: [for (final u in urls) media(u)]),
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
                  child: Text(author?.username ?? 'Хэрэглэгч',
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
            if (caption.isNotEmpty) ...[
              const SizedBox(height: 8),
              GestureDetector(
                onTap: () => setState(() => _captionOpen = !_captionOpen),
                child: Text(caption,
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
        right: 10,
        bottom: bottom + 24,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          _SideAction(
            icon: post.isLikedByMe
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            label: post.likesCount > 0 ? post.formattedLikes : 'Лайк',
            onTap: widget.onOpenPost,
          ),
          const SizedBox(height: 18),
          _SideAction(
            icon: Icons.chat_bubble_outline_rounded,
            label:
                post.commentsCount > 0 ? post.formattedComments : 'Сэтгэгдэл',
            onTap: widget.onOpenPost,
          ),
        ]),
      ),
    ]);
  }
}

class _SideAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _SideAction(
      {required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: SizedBox(
            width: 56,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, color: Colors.white, size: 30, shadows: const [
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
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.45),
                shape: BoxShape.circle),
            child: Icon(icon, color: Colors.white, size: 22),
          ),
        ),
      );
}
