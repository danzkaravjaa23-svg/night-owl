import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/content_review_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/bare_input.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/pinch_zoom.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/router/app_router.dart' show AppRoutes;
import '../../../models/post.dart';
import '../../../models/comment.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';
import '../providers/comment_provider.dart';
import '../providers/feed_provider.dart';
import '../../../core/services/screen_cache.dart';
import '../providers/saved_provider.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../../post/widgets/post_music.dart';
import '../services/post_story_card.dart' show sharePostToStory;
import '../../profile/utils/app_links.dart'
    show postChatMessage, postLink, postShareTitle;
import '../../../core/share/share_sheet.dart';
import '../services/saved_collections_service.dart';
import '../widgets/comments_sheet.dart'
    show
        CommentsClosed,
        PinnedCommentLabel,
        confirmDeleteComment,
        editComment,
        pinComment;
import '../widgets/likers_sheet.dart';
import '../widgets/tag_suggestions.dart';
import '../widgets/tagged_text.dart';
import '../widgets/saved_collections_widgets.dart';
import '../../../models/user_profile.dart';
import '../../../core/l10n/tr.dart';

/// Сэтгэгдлийн input-д харуулах өөрийн mini профайл (avatar + username)
final _myMiniProfileProvider =
    FutureProvider<Map<String, dynamic>?>((ref) async {
  final me = ref.watch(sessionUserIdProvider);
  if (me == null) return null;
  try {
    return await SupabaseService.client
        .from('profiles')
        .select('username, avatar_url')
        .eq('id', me)
        .maybeSingle();
  } catch (_) {
    return null;
  }
});

/// Алдааны snackbar (DS-01): [AppColors.dangerFill] дээр цагаан бичиг —
/// хоёр горимд ≈5:1. Theme-ийн snackbar бичиг Day горимд бараан тул
/// өнгийг энд тодорхой өгнө.
SnackBar _errorSnack(String message) => SnackBar(
    content: Text(message, style: const TextStyle(color: Colors.white)),
    backgroundColor: AppColors.dangerFill);

class PostDetailScreen extends ConsumerStatefulWidget {
  final String postId;
  const PostDetailScreen({super.key, required this.postId});

  @override
  ConsumerState<PostDetailScreen> createState() => _PostDetailScreenState();
}

class _PostDetailScreenState extends ConsumerState<PostDetailScreen> {
  final _commentCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final _focusNode = FocusNode();
  bool _sending = false;
  bool _liking = false;
  Post? _post;
  bool _postLoading = true;
  bool _postError = false; // сүлжээний алдаа ≠ пост олдсонгүй
  Comment? _replyTo;
  (String?, String, int)? _scope;
  int _postRequest = 0;

  @override
  void initState() {
    super.initState();
    _fetchPost(notify: false);
  }

  /// Posts opened earlier in this session: opening one again (or one the
  /// feed already holds) shows it at once and refreshes it quietly.
  static final _seen = ScreenCache<Post>(capacity: 60);

  Post? _seenPost((String?, String, int) scope) {
    final seen = _seen.get(ScreenCache.key(scope.$1, scope.$2, scope.$3));
    if (seen != null) return seen;
    if (scope.$1 == null) return null;
    for (final post in ref.read(feedProvider).valueOrNull ?? const <Post>[]) {
      if (post.id == scope.$2) return post;
    }
    return null;
  }

  void _rememberSeen() {
    final post = _post;
    final scope = _scope;
    if (post == null || scope == null || _postLoading || _postError) return;
    _seen.put(ScreenCache.key(scope.$1, scope.$2, scope.$3), post);
  }

  @override
  void dispose() {
    // With the like and the counts as they were on screen last.
    _rememberSeen();
    _commentCtrl.dispose();
    _scrollCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool _isCurrent(int request) =>
      mounted &&
      request == _postRequest &&
      _scope ==
          (
            ref.read(sessionUserIdProvider),
            widget.postId,
            ref.read(socialVersionProvider)
          );

  Future<void> _fetchPost({bool notify = true}) async {
    if (!mounted) return;
    final scope = (
      ref.read(sessionUserIdProvider),
      widget.postId,
      ref.read(socialVersionProvider)
    );
    final changed = _scope != null && _scope != scope;
    _scope = scope;
    final request = ++_postRequest;
    void reset() {
      // What was seen last shows while the fresh copy loads; never after
      // the account or a follow/block/privacy state changed.
      _post = changed ? null : _seenPost(scope);
      _postLoading = _post == null;
      _postError = false;
      if (changed) {
        _commentCtrl.clear();
        _replyTo = null;
        _liking = false;
        _sending = false;
      }
    }

    if (notify) {
      setState(reset);
    } else {
      reset();
    }
    try {
      final me = scope.$1;
      final postId = scope.$2;
      // Постыг id-аар шууд татна (хуучин get_feed_posts(limit 1)-ийн оронд)
      final raw = await SupabaseService.client
          .from('posts')
          .select(
              '*, profiles!user_id (id, username, full_name, avatar_url, is_verified)')
          .eq('id', postId)
          .maybeSingle();
      if (!_isCurrent(request)) return;
      if (raw == null) {
        // Deleted or hidden since: not shown from memory either.
        _seen.remove(ScreenCache.key(scope.$1, scope.$2, scope.$3));
        if (mounted) {
          setState(() {
            _post = null;
            _postLoading = false;
          });
        }
        return;
      }
      // isLikedByMe — нэг индекстэй query (likes unique(user_id,post_id))
      bool liked = false;
      if (me != null) {
        final l = await SupabaseService.client
            .from('likes')
            .select('post_id')
            .eq('post_id', postId)
            .eq('user_id', me)
            .maybeSingle();
        liked = l != null;
      }
      if (!_isCurrent(request)) return;
      final map = Map<String, dynamic>.from(raw as Map);
      map['is_liked_by_me'] = liked;
      if (mounted) {
        setState(() {
          _post = Post.fromJson(map);
          _postLoading = false;
        });
        _rememberSeen();
      }
    } catch (_) {
      // Сүлжээний алдаа — "олдсонгүй" гэж хуурахгүй, retry харуулна.
      // A post already on screen from memory stays; only an empty page
      // turns into the retry box.
      if (_isCurrent(request)) {
        setState(() {
          _postLoading = false;
          _postError = _post == null;
        });
      }
    }
  }

  /// Like — фийдэд байгаа эсэхээс үл хамааран DB-д бичигдэнэ
  Future<void> _toggleLike() async {
    if (!_requireAccount()) return;
    final post = _post;
    if (post == null || _postLoading || _postError || _liking) return;
    final request = _postRequest;
    final was = post.isLikedByMe;
    final count = post.likesCount + (was ? -1 : 1);
    HapticFeedback.lightImpact();
    setState(() {
      _liking = true;
      _post = post.copyWith(
        isLikedByMe: !was,
        likesCount: count < 0 ? 0 : count,
      );
    });
    final ok =
        await ref.read(feedProvider.notifier).toggleLikeById(post.id, was);
    if (!_isCurrent(request)) return;
    if (mounted) {
      setState(() => _liking = false);
      if (ok) {
        for (final provider in [feedProvider, followingFeedProvider]) {
          if (ref.exists(provider)) {
            ref.read(provider.notifier).syncLike(_post!);
          }
        }
      }
    }
    if (!ok && mounted) {
      // Rollback + мэдэгдэнэ
      setState(() {
        _post = _post!.copyWith(
          isLikedByMe: was,
          likesCount: post.likesCount,
        );
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(_errorSnack(tr('Лайк илгээж чадсангүй')));
    }
  }

  Future<void> _sendComment() async {
    if (_post == null || _postLoading || _postError) return;
    if (!_requireAccount()) return;
    final text = _commentCtrl.text;
    if (text.trim().isEmpty || _sending) return;
    final request = _postRequest;
    // The feed is told also when this page is left before the answer.
    final container = ProviderScope.containerOf(context, listen: false);
    final postId = widget.postId;

    setState(() => _sending = true);
    // Reply бол эх сэтгэгдэлд (нэг түвшний thread): reply-д хариулбал эхэнд нь
    final parentId =
        _replyTo == null ? null : (_replyTo!.parentId ?? _replyTo!.id);
    final result = await CommentService.addComment(
      postId: postId,
      body: text,
      parentId: parentId,
    );
    if (result.status == 'approved') syncFeedComments(container, postId, 1);
    if (!mounted || !_isCurrent(request)) return;
    setState(() {
      _sending = false;
      if (result.error == null) _replyTo = null;
    });

    final err = result.error;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(_errorSnack(err));
      return;
    }

    _commentCtrl.clear();
    showPublicationFeedback(context, SavedContentKind.comment, result.status);
    HapticFeedback.lightImpact();
    // Scroll to bottom after new comment
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isCurrent(request) && _scrollCtrl.hasClients) {
        _scrollCtrl.animateTo(
          _scrollCtrl.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _startReply(Comment c) {
    if (!_requireAccount()) return;
    _setReply(c);
    _focusNode.requestFocus();
  }

  /// An answer begins with "@name": a thread has one level, so the server
  /// tells the person answered by that name. The words typed so far stay.
  void _setReply(Comment? c) {
    final was = _replyTo?.author?.username;
    final name = c?.author?.username;
    var words = _commentCtrl.text;
    if (was != null && words.startsWith('@$was ')) {
      words = words.substring(was.length + 2);
    }
    if (name != null) words = '@$name $words';
    _commentCtrl.value = TextEditingValue(
        text: words, selection: TextSelection.collapsed(offset: words.length));
    setState(() => _replyTo = c);
  }

  bool _requireAccount() {
    final account = ref.read(sessionUserIdProvider);
    if (account != null && account == SupabaseService.currentUser?.id) {
      return true;
    }
    context.push('/auth?next=${Uri.encodeComponent('/post/${widget.postId}')}');
    return false;
  }

  Future<void> _deleteComment(Comment c) async {
    // Asked here: the row is built anew when another answer comes in.
    if (!await confirmDeleteComment(context, c) || !mounted) return;
    final request = _postRequest;
    final err = (await deleteMyComment(
            ProviderScope.containerOf(context, listen: false), c))
        .error;
    if (err != null && mounted && _isCurrent(request)) {
      ScaffoldMessenger.of(context).showSnackBar(_errorSnack(err));
    }
  }

  Future<void> _changeComment(Future<String?> change) async {
    final error = await change;
    if (error != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(_errorSnack(error));
    }
  }

  /// Сэтгэгдлийг thread болгон бүлэглэх: эх сэтгэгдэл + доор нь reply-ууд
  Widget _buildCommentSliver(
      List<Comment> comments, String? me, String? pinned) {
    final flat = orderedComments(comments, pinned: pinned);
    final ids = {for (final c in comments) c.id};
    final myPost = me != null && _post?.userId == me;

    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (ctx, i) {
          final comment = flat[i];
          final isReply = ids.contains(comment.parentId);
          return _CommentTile(
            // Its own like state: a row above may come or go.
            key: ValueKey('comment-${comment.id}'),
            comment: comment,
            isOwn: comment.userId == me,
            canDelete: comment.userId == me || myPost,
            pinned: comment.id == pinned,
            onPin: !myPost || comment.parentId != null
                ? null
                : () => _changeComment(pinComment(context, comment,
                    pinned: comment.id != pinned)),
            onEdit: comment.userId == me && comment.canEdit
                ? () => _changeComment(editComment(context, comment))
                : null,
            isReply: isReply,
            onDelete: () => _deleteComment(comment),
            onReply: () => _startReply(comment),
          );
        },
        childCount: flat.length,
      ),
    );
  }

  /// Өөрийн постыг засах/устгах, бусдынхыг мэдээлэх/дуугүй болгох/блоклох sheet
  void _openOptions() {
    final post = _post;
    if (post == null || !_requireAccount()) return;
    final request = _postRequest;
    showPostOptionsSheet(
      context,
      postId: post.id,
      authorId: post.userId,
      authorUsername: (post.author?.username ?? 'user').replaceAll('@', ''),
      isOwn: post.userId == ref.read(sessionUserIdProvider),
      currentCaption: post.caption,
      onBlocked: () {
        if (!mounted) return;
        ref.read(feedProvider.notifier).removeAuthor(post.userId);
        AppHeader.goBack(context);
      },
      onEditCaption: (text) async {
        if (!_isCurrent(request)) throw StateError(tr('Пост өөрчлөгдсөн байна'));
        final status =
            await ref.read(feedProvider.notifier).editCaption(post.id, text);
        if (_isCurrent(request)) {
          setState(() =>
              _post = _post!.copyWith(caption: text, moderationStatus: status));
        }
      },
      onDelete: () async {
        if (!_isCurrent(request)) return false;
        final ok = await ref.read(feedProvider.notifier).deletePost(post.id);
        if (!mounted || !_isCurrent(request)) return ok;
        if (ok) {
          // Профайлын ПОСТ тоо + grid шинэчлэгдэнэ (posts_count trigger ажилласан)
          ref.read(postsVersionProvider.notifier).state++;
          ref.invalidate(currentProfileProvider);
          // Линкээр/reload-оор нээгдсэн бол доор нь хуудас байхгүй — профайл руу
          context.canPop() ? context.pop() : context.go(AppRoutes.profile);
        }
        return ok;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final me = ref.watch(sessionUserIdProvider);
    final scope = (me, widget.postId, ref.watch(socialVersionProvider));
    if (scope != _scope) _fetchPost(notify: false);
    final canInteract = !_postLoading && !_postError && _post != null;
    final commentsAsync = canInteract
        ? ref.watch(commentsProvider(widget.postId))
        : const AsyncValue<List<Comment>>.data([]);
    final rules = canInteract
        ? ref.watch(commentRulesProvider(widget.postId)).valueOrNull
        : null;
    final profileAsync = ref.watch(_myMiniProfileProvider);
    final myProfile = profileAsync.isLoading ? null : profileAsync.valueOrNull;

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      body: Stack(children: [
        Column(children: [
          Expanded(
            child: CustomScrollView(
              controller: _scrollCtrl,
              // Reading the comments above the input: a drag puts the
              // keyboard away, as in the comments sheet.
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                // ── Post media (full-bleed) + sheet контент ──
                SliverToBoxAdapter(
                  child: _postLoading
                      ? const _PostHeaderSkeleton()
                      : _postError
                          ? Padding(
                              padding: const EdgeInsets.only(top: 72),
                              child: _PostErrorBox(onRetry: _fetchPost))
                          : _post == null
                              ? SizedBox(
                                  height: 260,
                                  child: Center(child: Text(tr('Пост олдсонгүй'))))
                              : _PostHeader(
                                  post: _post!,
                                  // Header тоолуур realtime сэтгэгдлийн урсгалаас
                                  // (the newest 200: a longer list is counted
                                  // by the post itself).
                                  commentCount: commentsAsync.isLoading ||
                                          (commentsAsync.valueOrNull?.length ??
                                                  0) >=
                                              200
                                      ? null
                                      : commentsAsync.valueOrNull?.length,
                                  onLike: _toggleLike,
                                  onComment: () => _focusNode.requestFocus(),
                                ),
                ),

                if (_post != null && _post!.userId == me)
                  SliverToBoxAdapter(
                      child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: ContentReviewNotice(
                              status: _post!.moderationStatus))),

                // ── Comments header — жижиг том үсэг, tertiary (нэгдсэн хэв маяг) ──
                if (canInteract) ...[
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                      child: Row(children: [
                        Text(tr('СЭТГЭГДЛҮҮД'), style: AppTextStyles.sectionLabel),
                        const SizedBox(width: 8),
                        commentsAsync.when(
                          skipLoadingOnRefresh: commentsAsync.hasValue,
                          data: (c) => _CountBadge(count: c.length),
                          loading: () => const SizedBox.shrink(),
                          error: (_, __) => const SizedBox.shrink(),
                        ),
                      ]),
                    ),
                  ),

                  // ── Comments list ──
                  // Read again after a deletion: the page must not jump.
                  commentsAsync.when(
                    skipLoadingOnRefresh: commentsAsync.hasValue,
                    loading: () =>
                        const SliverToBoxAdapter(child: _CommentsSkeleton()),
                    error: (e, _) => SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(children: [
                          Text(discoveryError(e),
                              textAlign: TextAlign.center,
                              style: AppTextStyles.bodyXs
                                  .copyWith(color: AppColors.textTertiary)),
                          TextButton(
                              key: const ValueKey('post-comments-retry'),
                              onPressed: () => ref
                                  .invalidate(commentsProvider(widget.postId)),
                              child: Text(tr('Дахин оролдох'))),
                        ]),
                      ),
                    ),
                    data: (comments) => comments.isEmpty
                        ? SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  vertical: 32, horizontal: 24),
                              child: Column(children: [
                                Icon(AppIcons.comment,
                                    size: 36, color: AppColors.textTertiary),
                                const SizedBox(height: 12),
                                Text(tr('Эхний сэтгэгдлийг үлдээгээрэй'),
                                    style: AppTextStyles.bodyMd.copyWith(
                                        color: AppColors.textSecondary)),
                              ]),
                            ),
                          )
                        : _buildCommentSliver(comments, me, rules?.pinned),
                  ),
                ],

                const SliverToBoxAdapter(child: SizedBox(height: 16)),
              ],
            ),
          ),

          // ── Comment input ──
          if (me == null)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(16),
                // Зочны үндсэн CTA — primary товч (DS-03)
                child: GradientButton(
                  label: tr('Нэвтэрч оролцох'),
                  icon: const Icon(Icons.login),
                  fullWidth: false,
                  onPressed: _requireAccount,
                ),
              ),
            )
          else if (rules?.off == true)
            const CommentsClosed()
          else if (canInteract)
            _CommentInput(
              controller: _commentCtrl,
              focusNode: _focusNode,
              sending: _sending,
              onSend: _sendComment,
              replyingTo: _replyTo == null
                  ? null
                  : UserProfile.labelOf(_replyTo!.author),
              onCancelReply: () => _setReply(null),
              avatarUrl: myProfile?['avatar_url'] as String?,
              initial:
                  ((myProfile?['username'] as String?)?.trim().isNotEmpty ==
                              true
                          ? (myProfile!['username'] as String).trim()[0]
                          : SupabaseService.currentUser?.email?[0] ?? 'U')
                      .toUpperCase(),
            ),
        ]),

        // ── Хөвөгч толгой (DS-06) — медиа дээгүүр давхарлана ──
        // Status bar-ын зайг AppHeader өөрөө авна.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: AppHeader.media(
            // Линк/reload-оор нээгдсэн бол pop хийх хуудас байхгүй
            fallbackLocation: AppRoutes.feed,
            actions: [
              if (_post != null)
                GlassIconButton(
                  icon: AppIcons.more,
                  onMedia: true,
                  tooltip: tr('Постын үйлдлүүд'),
                  onTap: _openOptions,
                ),
            ],
          ),
        ),
      ]),
    );
  }
}

// ─── Дарахад жижигрэх + hover cursor (веб мэдрэмж) ───
class _Press extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  const _Press(
      {required this.child, this.onTap, this.onLongPress, this.scale = 0.92});

  @override
  State<_Press> createState() => _PressState();
}

class _PressState extends State<_Press> {
  bool _down = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: widget.onTap == null
            ? SystemMouseCursors.basic
            : SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown:
              widget.onTap == null ? null : (_) => setState(() => _down = true),
          onTapUp: (_) => setState(() => _down = false),
          onTapCancel: () => setState(() => _down = false),
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: AnimatedScale(
            scale: _down ? widget.scale : 1.0,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            child: widget.child,
          ),
        ),
      );
}

// ─── 44px доод хүрэлтийн талбай — жижиг текст/icon товчийг тэлнэ ──────────────
// Текстийн хэмжээ өөрчлөгдөхгүй, зөвхөн эргэн тойрны дарах талбай томордог.
class _TapTarget extends StatelessWidget {
  final Widget child;
  const _TapTarget({required this.child});

  @override
  Widget build(BuildContext context) => ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          // widthFactor/heightFactor — мөрийг сунгахгүй, контентоороо багтана
          child: Center(widthFactor: 1, heightFactor: 1, child: child),
        ),
      );
}

// ─── Пост ачаалах skeleton ────────────────────────────────────────────────────
class _PostHeaderSkeleton extends StatelessWidget {
  const _PostHeaderSkeleton();

  @override
  Widget build(BuildContext context) => Semantics(
        label: tr('Пост ачаалж байна'),
        liveRegion: true,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // As high as the photo that comes, so the sheet under it stays.
          Stack(children: [
            AspectRatio(
                aspectRatio: _DetailPhoto.tallest,
                child: ColoredBox(color: AppColors.bgSurface)),
            const Positioned(left: 0, right: 0, bottom: 0, child: _SheetCap()),
          ]),
          SkeletonPulse(
              child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
            child: Row(children: [
              Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                      color: AppColors.bgSurface, shape: BoxShape.circle)),
              const SizedBox(width: 12),
              Container(
                  width: 120,
                  height: 12,
                  decoration: BoxDecoration(
                      color: AppColors.bgSurface,
                      borderRadius: BorderRadius.circular(6))),
            ]),
          )),
          SkeletonPulse(
              child: Container(
                  height: 52,
                  margin: const EdgeInsets.symmetric(horizontal: 20),
                  decoration: BoxDecoration(
                      color: AppColors.bgSurface,
                      borderRadius: BorderRadius.circular(AppRadii.lg)))),
        ]),
      );
}

/// Photos whose shape is known, so one opened again has its height at once.
final _photoShapes = <String, double>{};

/// The photo of a post at its own shape, a tall one cut at 3:4 as in the
/// feeds people know, so its buttons and words are on the first screen too.
/// Until its shape is known it stands as tall as the page's skeleton, and
/// then settles softly.
class _DetailPhoto extends StatefulWidget {
  static const tallest = 3 / 4;
  final String url;
  const _DetailPhoto({required this.url});
  @override
  State<_DetailPhoto> createState() => _DetailPhotoState();
}

class _DetailPhotoState extends State<_DetailPhoto> {
  @override
  Widget build(BuildContext context) => AnimatedSize(
        duration: AppMotion.duration(context, const Duration(milliseconds: 200)),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: AspectRatio(
          aspectRatio: _photoShapes[widget.url] ?? _DetailPhoto.tallest,
          child: AuthorizedImage(
            imageUrl: widget.url,
            width: double.infinity,
            fit: BoxFit.cover,
            memCacheWidth: 1440,
            onSize: (size) {
              final shape = (size.width / size.height)
                  .clamp(_DetailPhoto.tallest, 1.91)
                  .toDouble();
              if (_photoShapes[widget.url] == shape) return;
              _photoShapes[widget.url] = shape;
              if (mounted) setState(() {});
            },
            placeholder: (_, __) => ColoredBox(color: AppColors.bgSurface),
            errorWidget: (_, __, ___) => ColoredBox(
              color: AppColors.bgSurface,
              child: Center(
                  child: Icon(AppIcons.imageBroken,
                      size: 34, color: AppColors.textTertiary)),
            ),
          ),
        ),
      );
}

/// The comments while they come: two of their rows.
class _CommentsSkeleton extends StatelessWidget {
  const _CommentsSkeleton();

  @override
  Widget build(BuildContext context) {
    Widget bar(double width) => Container(
        width: width,
        height: 10,
        decoration: BoxDecoration(
            color: AppColors.bgSurface, borderRadius: AppRadii.pillR));
    return Semantics(
      label: tr('Сэтгэгдэл ачаалж байна'),
      liveRegion: true,
      child: SkeletonPulse(
        child: Column(children: [
          for (final width in const [170.0, 120.0])
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: Row(children: [
                Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                        color: AppColors.bgSurface, shape: BoxShape.circle)),
                const SizedBox(width: 12),
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  bar(80),
                  const SizedBox(height: 8),
                  bar(width),
                ]),
              ]),
            ),
        ]),
      ),
    );
  }
}

// ─── Пост татахад алдаа гарсан (олдсонгүйгээс тусдаа) ─────────────────────────
class _PostErrorBox extends StatelessWidget {
  final VoidCallback onRetry;
  const _PostErrorBox({required this.onRetry});

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 240,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.wifi_off_outlined,
                color: AppColors.textTertiary, size: 40),
            const SizedBox(height: 12),
            Text(tr('Алдаа гарлаа'), style: AppTextStyles.labelLg),
            const SizedBox(height: 6),
            Text(tr('Пост ачаалж чадсангүй'),
                style: AppTextStyles.bodySm
                    .copyWith(color: AppColors.textTertiary)),
            const SizedBox(height: 16),
            // Алдааны төлөвийн цорын ганц үйлдэл — primary (creator-тай ижил)
            GradientButton(
              label: tr('Дахин оролдох'),
              size: GradientButtonSize.md,
              fullWidth: false,
              onPressed: onRetry,
            ),
          ]),
        ),
      );
}

// ─── Sheet-ийн дээд булан — медиаг 28px давхарлан бүрхэж "хуудас" мэдрэмж өгнө ─
class _SheetCap extends StatelessWidget {
  const _SheetCap();

  @override
  Widget build(BuildContext context) => Container(
        height: 28,
        decoration: BoxDecoration(
          color: AppColors.bgBase,
          borderRadius:
              const BorderRadius.vertical(top: Radius.circular(AppRadii.xl)),
        ),
        child: Center(
          child: Container(
              width: 44,
              height: 4,
              decoration: BoxDecoration(
                  color: AppColors.hairline2,
                  borderRadius: BorderRadius.circular(2))),
        ),
      );
}

// ─── Post header (media + actions + caption) ──────────────────────────────────
class _PostHeader extends ConsumerStatefulWidget {
  final Post post;
  final int? commentCount; // realtime тоолуур (null бол snapshot-оос)
  final VoidCallback onLike;
  final VoidCallback onComment;
  const _PostHeader({
    required this.post,
    this.commentCount,
    required this.onLike,
    required this.onComment,
  });

  @override
  ConsumerState<_PostHeader> createState() => _PostHeaderState();
}

class _PostHeaderState extends ConsumerState<_PostHeader> {
  bool? _savedOverride;
  bool _saving = false;

  bool get _saved {
    final saves = ref.watch(savedPostIdsProvider);
    if (!_saving && !saves.isLoading && !saves.hasError && saves.hasValue) {
      return saves.value!.contains(widget.post.id);
    }
    return _savedOverride ??
        saves.valueOrNull?.contains(widget.post.id) ??
        false;
  }

  void _openCollections() {
    if (SupabaseService.currentUser == null) {
      context
          .push('/auth?next=${Uri.encodeComponent('/post/${widget.post.id}')}');
      return;
    }
    HapticFeedback.mediumImpact();
    showSaveToCollectionSheet(context, postId: widget.post.id);
  }

  Future<void> _toggleSave() async {
    if (_saving) return;
    if (SupabaseService.currentUser == null) {
      context
          .push('/auth?next=${Uri.encodeComponent('/post/${widget.post.id}')}');
      return;
    }
    _saving = true;
    final owner = SupabaseService.currentUser!.id;
    final postId = widget.post.id;
    var wrote = false;
    try {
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
        setState(() => _savedOverride = was);
        ScaffoldMessenger.of(context).showSnackBar(_errorSnack(err));
        return;
      }
      wrote = true;
      if (was) ref.invalidate(savedCollectionsProvider);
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
        ScaffoldMessenger.of(context).showSnackBar(
            _errorSnack(wrote ? savedPostRefreshError : savedPostReadError));
      }
    } finally {
      _saving = false;
    }
  }

  // Хуваалцах цонх: чат руу илгээх, Messenger, Facebook, Instagram,
  // Telegram г.м. руу шууд, холбоос хуулах, эсвэл Story-доо нэмэх.
  void _share() {
    final post = widget.post;
    showShareSheet(
        context,
        ShareContent(
            url: postLink(post.id),
            title: postShareTitle(post.author?.username,
                video: post.mediaUrls.length <= 1 &&
                    isVideoUrl(post.mediaUrl?.split('?').first))),
        chatMessage: postChatMessage(post.id),
        actions: [
          ShareAction(
              key: const ValueKey('share-to-story'),
              label: tr('Story-доо нэмэх'),
              icon: Icons.add_circle_outline_rounded,
              onSelected: () {
                if (mounted) sharePostToStory(context, ref, post);
              }),
        ]);
  }

  String _fmt(int n) => n >= 1000 ? '${(n / 1000).toStringAsFixed(1)}k' : '$n';

  /// Full-bleed медиа (carousel / видео / зураг)
  Widget _media(Post post) {
    if (post.mediaUrls.length > 1) {
      return _DetailCarousel(urls: post.mediaUrls);
    }
    // Two fingers pull the photo or the video larger, as in the feed.
    if (isVideoUrl(post.mediaUrl?.split('?').first)) {
      return PinchZoom(child: NetworkVideo(url: post.mediaUrl!));
    }
    return PinchZoom(child: _DetailPhoto(url: post.mediaUrl!));
  }

  @override
  Widget build(BuildContext context) {
    final post = widget.post;
    final author = post.author;
    final hasMedia = post.mediaUrls.length > 1 || post.mediaUrl != null;
    final song = postSong(post);

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      // ── Media full-bleed + sheet булангийн давхарга ──
      if (hasMedia)
        // The clock lies on the picture, white in both themes.
        DarkSystemUi(
            child: Stack(children: [
          // Music plays with the feed's sound switch (the song's name below
          // turns it on or off).
          if (song == null)
            _media(post)
          else
            ValueListenableBuilder<bool>(
                valueListenable: feedSoundMuted,
                builder: (_, muted, media) =>
                    PostMusic(song: song, muted: muted, child: media!),
                child: _media(post)),
          // Дээд scrim — хөвөгч glass товчнууд цайвар медиа дээр ч тод харагдана
          Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: IgnorePointer(
                  child: Container(
                      height: 96,
                      decoration: const BoxDecoration(
                          gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [Colors.black54, Colors.transparent]))))),
          const Positioned(left: 0, right: 0, bottom: 0, child: _SheetCap()),
        ]))
      else
        // Медиагүй пост — хөвөгч back товчны зай
        const SizedBox(height: 64),

      // ── Author row (sheet доторх эхний мөр) ──
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 14),
        child: Row(children: [
          _Press(
            scale: 0.94,
            onTap: () => context.push('/creator/${post.userId}'),
            child: AppAvatar(
              imageUrl: author?.avatarUrl,
              initial: author?.initial ?? '?',
              size: 44,
              showRing: true,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
              child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => context.push('/creator/${post.userId}'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Flexible(
                        child: Text(UserProfile.labelOf(author, '—'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.labelLg)),
                    if (author?.isVerified == true) ...[
                      const SizedBox(width: 4),
                      Icon(Icons.verified,
                          color: AppColors.accentText, size: 14),
                    ],
                  ]),
                  if (post.venueName != null)
                    InkWell(
                        onTap: post.venueRef == null
                            ? null
                            : () => context.push(
                                '/place/${Uri.encodeComponent(post.venueRef!)}'),
                        child: Row(children: [
                          Icon(AppIcons.venue,
                              size: 10, color: AppColors.accentText),
                          const SizedBox(width: 2),
                          Flexible(
                              child: Text(post.venueName!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyles.bodyXs.copyWith(
                                      color: AppColors.textSecondary))),
                        ])),
                  if (song != null)
                    ValueListenableBuilder<bool>(
                        valueListenable: feedSoundMuted,
                        builder: (_, muted, __) => Row(children: [
                              Flexible(
                                  child: PostMusicLabel(
                                      song: song,
                                      onTap: () =>
                                          feedSoundMuted.value = !muted)),
                              const SizedBox(width: 4),
                              Icon(
                                  muted
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                  size: 14,
                                  color: AppColors.textSecondary),
                            ])),
                ],
              ),
            ),
          )),
          // Хугацаа — micro pill
          Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                  color: AppColors.bgSurface,
                  borderRadius: BorderRadius.circular(AppRadii.pill)),
              child: Text(post.timeAgo,
                  style: AppTextStyles.bodyXs
                      .copyWith(color: AppColors.textTertiary))),
        ]),
      ),

      // ── Like / comment / share / save, on the page itself as in the feed ──
      // Each has a 44pt hit box; the icons stand on the page's edges.
      Padding(
        padding: const EdgeInsets.only(left: 20, right: 10),
        child: Row(children: [
          Semantics(
            button: true,
            toggled: post.isLikedByMe,
            enabled: true,
            label: tr('Таалагдах'),
            child: _Press(
              scale: 0.85,
              onTap: widget.onLike,
              // Удаан дарвал лайк дарсан хүмүүс.
              onLongPress: () => openLikers(context, LikeTarget.post, post.id),
              child: _ActionHitBox(
                  child: Row(children: [
                Icon(
                  post.isLikedByMe ? AppIcons.likeActive : AppIcons.like,
                  color: post.isLikedByMe
                      ? AppColors.like
                      : AppColors.textSecondary,
                  size: 24,
                ),
                const SizedBox(width: 6),
                Text(post.formattedLikes,
                    style: AppTextStyles.labelSm
                        .copyWith(color: AppColors.textSecondary)),
              ])),
            ),
          ),
          const SizedBox(width: 20),
          Semantics(
            button: true,
            label: tr('Сэтгэгдэл'),
            child: _Press(
              scale: 0.88,
              onTap: widget.onComment,
              child: _ActionHitBox(
                  child: Row(children: [
                Icon(Icons.chat_bubble_outline,
                    color: AppColors.textSecondary, size: 24),
                const SizedBox(width: 6),
                Text(_fmt(widget.commentCount ?? post.commentsCount),
                    style: AppTextStyles.labelSm
                        .copyWith(color: AppColors.textSecondary)),
              ])),
            ),
          ),
          const Spacer(),
          Semantics(
            button: true,
            child: Tooltip(
              message: tr('Хуваалцах'),
              child: _Press(
                scale: 0.85,
                onTap: _share,
                child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                        child: Icon(Icons.send_outlined,
                            color: AppColors.textSecondary, size: 24))),
              ),
            ),
          ),
          Semantics(
            button: true,
            toggled: _saved,
            enabled: true,
            label: tr('Хадгалах'),
            child: _Press(
              scale: 0.85,
              onTap: _toggleSave,
              // Удаан дарвал цуглуулга сонгох цонх.
              onLongPress: _openCollections,
              child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                      child: Icon(_saved ? AppIcons.saveActive : AppIcons.save,
                          color: _saved
                              ? AppColors.saved
                              : AppColors.textSecondary,
                          size: 24))),
            ),
          ),
        ]),
      ),

      // Caption
      if (post.caption?.isNotEmpty == true)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
          child:
              TaggedText(post.caption!, style: AppTextStyles.bodyMd, prefix: [
            TextSpan(
                text: '${UserProfile.labelOf(author, '')} ',
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ]),
        )
      else
        const SizedBox(height: 14),

      Divider(color: AppColors.hairline, height: 1),
    ]);
  }
}

// ─── Comment tile ─────────────────────────────────────────────────────────────
class _CommentTile extends StatefulWidget {
  final Comment comment;
  final bool isOwn, canDelete;
  final bool isReply, pinned;
  final VoidCallback onDelete;
  final VoidCallback onReply;
  final VoidCallback? onPin, onEdit;
  const _CommentTile({
    super.key,
    required this.comment,
    required this.isOwn,
    required this.canDelete,
    this.isReply = false,
    required this.onDelete,
    required this.onReply,
    this.pinned = false,
    this.onPin,
    this.onEdit,
  });

  @override
  State<_CommentTile> createState() => _CommentTileState();
}

class _CommentTileState extends State<_CommentTile> {
  late bool _liked;
  late int _likes;
  bool _liking = false;

  @override
  void initState() {
    super.initState();
    _liked = widget.comment.isLikedByMe;
    _likes = widget.comment.likesCount;
  }

  @override
  void didUpdateWidget(_CommentTile old) {
    super.didUpdateWidget(old);
    // Stream шинэчлэгдвэл серверийн утгаар дахин тааруулна
    if (old.comment.likesCount != widget.comment.likesCount ||
        old.comment.isLikedByMe != widget.comment.isLikedByMe) {
      _liked = widget.comment.isLikedByMe;
      _likes = widget.comment.likesCount;
    }
  }

  Future<void> _toggleLike() async {
    if (SupabaseService.currentUser == null) {
      context.push(
          '/auth?next=${Uri.encodeComponent('/post/${widget.comment.postId}')}');
      return;
    }
    // A second tap waits for the first answer: two requests at once could
    // land in either order.
    if (_liking) return;
    _liking = true;
    final was = _liked;
    HapticFeedback.selectionClick();
    setState(() {
      _liked = !was;
      _likes += was ? -1 : 1;
    });
    final err = await CommentService.toggleLike(widget.comment.id, was);
    _liking = false;
    if (err != null && mounted) {
      setState(() {
        _liked = was;
        _likes += was ? 1 : -1;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final comment = widget.comment;
    final author = comment.author;
    // Мөрийн хэмнэл: avatar 34 (reply 28), зай 12
    return Padding(
      padding: EdgeInsets.fromLTRB(widget.isReply ? 54 : 20, 10, 20, 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        _Press(
          scale: 0.94,
          onTap: () => context.push('/creator/${comment.userId}'),
          child: AppAvatar(
            imageUrl: author?.avatarUrl,
            initial: author?.initial ?? '?',
            size: widget.isReply ? 28 : 34,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (widget.pinned) const PinnedCommentLabel(),
            Row(children: [
              Flexible(
                  child: Text(UserProfile.labelOf(author, '—'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.labelSm)),
              const SizedBox(width: 6),
              Text(comment.when,
                  style: AppTextStyles.bodyXs
                      .copyWith(color: AppColors.textTertiary)),
            ]),
            const SizedBox(height: 3),
            if (widget.isOwn)
              ContentReviewNotice(status: comment.moderationStatus),
            TaggedText(comment.body,
                style: AppTextStyles.bodyMd.copyWith(height: 1.4)),
            // Үйлдлийн мөр — текст 11px хэвээр, харин хүрэлтийн талбай 44px
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
              _Press(
                scale: 0.95,
                onTap: widget.onReply,
                child: _TapTarget(
                  child: Text(tr('Хариулах'),
                      style: AppTextStyles.bodyXs.copyWith(
                          color: AppColors.textSecondary,
                          fontWeight: FontWeight.w600)),
                ),
              ),
              if (!widget.isOwn)
                TextButton.icon(
                    onPressed: () => showReportSheet(context,
                        targetType: 'comment',
                        targetId: comment.id,
                        authorId: comment.userId,
                        authorName: comment.author?.username),
                    icon: const Icon(Icons.flag_outlined, size: 16),
                    label: Text(tr('Мэдээлэх'))),
              for (final (word, act) in [
                if (widget.onEdit case final act?) (tr('Засах'), act),
                if (widget.onPin case final act?)
                  (
                    widget.pinned ? tr('Бэхэлснийг болих') : tr('Бэхлэх'),
                    act
                  ),
              ])
                _Press(
                  scale: 0.95,
                  onTap: act,
                  child: _TapTarget(
                    child: Text(word,
                        style: AppTextStyles.bodyXs.copyWith(
                            color: AppColors.textSecondary,
                            fontWeight: FontWeight.w600)),
                  ),
                ),
              if (widget.canDelete) ...[
                const SizedBox(width: 8),
                _Press(
                  scale: 0.95,
                  onTap: widget.onDelete,
                  child: _TapTarget(
                    child: Text(tr('Устгах'),
                        style: AppTextStyles.bodyXs
                            .copyWith(color: AppColors.textTertiary)),
                  ),
                ),
              ],
            ]),
          ]),
        ),
        // Like — icon 16px хэвээр, гэхдээ 44×44 хүрэлтийн талбайтай
        Semantics(
          button: true,
          toggled: _liked,
          enabled: true,
          label: tr('Таалагдах'),
          child: _Press(
            scale: 0.8,
            onTap: _toggleLike,
            onLongPress: () =>
                openLikers(context, LikeTarget.comment, comment.id),
            child: SizedBox(
              width: 44,
              height: 44,
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(_liked ? AppIcons.likeActive : AppIcons.like,
                        color: _liked ? AppColors.like : AppColors.textTertiary,
                        size: 16),
                    if (_likes > 0) ...[
                      const SizedBox(height: 2),
                      Text('$_likes',
                          style: AppTextStyles.bodyXs
                              .copyWith(color: AppColors.textTertiary)),
                    ],
                  ]),
            ),
          ),
        ),
      ]),
    );
  }
}

// ─── Comment input bar ────────────────────────────────────────────────────────
class _CommentInput extends StatelessWidget {
  final TextEditingController controller;
  final FocusNode focusNode;
  final bool sending;
  final VoidCallback onSend;
  final String? replyingTo;
  final VoidCallback onCancelReply;
  final String? avatarUrl;
  final String initial;
  const _CommentInput({
    required this.controller,
    required this.focusNode,
    required this.sending,
    required this.onSend,
    this.replyingTo,
    required this.onCancelReply,
    this.avatarUrl,
    this.initial = 'U',
  });

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    // Шилэн input bar — translucent дэвсгэр + дээшээ зөөлөн сүүдэр.
    // Системийн доод зай (home indicator) БАРНЫ ДОТОР — тунгалаг дэвсгэр
    // болон дээд hairline нь индикаторын доогуур үргэлжилнэ.
    return Container(
      padding: EdgeInsets.only(
        left: 16,
        right: 8,
        top: replyingTo != null ? 0 : 10,
        bottom: mq.viewInsets.bottom + mq.padding.bottom + 10,
      ),
      decoration: BoxDecoration(
        color: AppColors.bgBase,
        border: Border(top: BorderSide(color: AppColors.hairline)),
      ),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        // Reply banner
        if (replyingTo != null)
          Row(children: [
            Icon(Icons.reply, size: 14, color: AppColors.textSecondary),
            const SizedBox(width: 6),
            Expanded(
                child: Text(tr('@{0}-д хариулж байна', [replyingTo]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodyXs
                        .copyWith(color: AppColors.textSecondary))),
            // A 44 px target around the 16 px glyph.
            Semantics(
              button: true,
              label: tr('Хариулахаа болих'),
              child: _Press(
                  onTap: onCancelReply,
                  child: SizedBox(
                      key: const ValueKey('comment-cancel-reply'),
                      width: 44,
                      height: 44,
                      child: Center(
                          child: Icon(AppIcons.close,
                              size: 16, color: AppColors.textTertiary)))),
            ),
          ]),
        TagSuggestions(
            controller: controller,
            maxLength: 500,
            padding: const EdgeInsets.only(bottom: AppSpacing.x2)),
        Row(children: [
          AppAvatar(
            imageUrl: avatarUrl,
            initial: initial,
            size: 32,
          ),
          const SizedBox(width: 10),
          Expanded(
            // Талбарын доод өндөр 48 — хуруугаар оногдоход тухтай
            // Focus-ийг pill өөрөө харуулна (SearchField шиг); талбар нь bare.
            child: ListenableBuilder(
              listenable: focusNode,
              builder: (context, field) => Container(
                constraints: const BoxConstraints(minHeight: 48),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: AppColors.bgSurface,
                  borderRadius: BorderRadius.circular(AppRadii.pill),
                  // Frameless; the ring shows while typing only.
                  border: Border.all(
                    color: focusNode.hasFocus
                        ? AppColors.neonCyan.withValues(alpha: .65)
                        : Colors.transparent,
                    width: 1.5,
                  ),
                ),
                child: field,
              ),
              child: TextField(
                controller: controller,
                focusNode: focusNode,
                maxLines: 4,
                minLines: 1,
                maxLength: 500,
                style: AppTextStyles.bodyMd,
                decoration: bareInput(
                  hintText: tr('Сэтгэгдэл бичих…'),
                  hintStyle: AppTextStyles.bodyMd
                      .copyWith(color: AppColors.textTertiary),
                  hideCounter: true,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            button: true,
            enabled: !sending,
            label: tr('Илгээх'),
            child: _Press(
              scale: 0.88,
              onTap: sending ? null : onSend,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 44, height: 44,
                // Primary CTA — неон glow сүүдэр
                decoration: BoxDecoration(
                  gradient: sending ? null : AppColors.accentGradient,
                  color: sending ? AppColors.bgSurface : null,
                  shape: BoxShape.circle,
                  boxShadow: sending
                      ? null
                      : [
                          BoxShadow(
                              color:
                                  AppColors.accentStart.withValues(alpha: 0.35),
                              blurRadius: 18,
                              spreadRadius: -2),
                        ],
                ),
                child: sending
                    ? Padding(
                        padding: const EdgeInsets.all(13),
                        child: CircularProgressIndicator(
                            color: AppColors.accentText, strokeWidth: 2))
                    : const Icon(AppIcons.send, color: Colors.white, size: 20),
              ),
            ),
          ),
        ]),
      ]),
    );
  }
}

// ─── Count badge ──────────────────────────────────────────────────────────────
class _CountBadge extends StatelessWidget {
  final int count;
  const _CountBadge({required this.count});

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: AppColors.accentStart.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppRadii.md),
        ),
        child: Text('$count',
            style: AppTextStyles.bodyXs.copyWith(
                color: AppColors.accentText, fontWeight: FontWeight.w700)),
      );
}

// ─── Олон зурагтай пост carousel (detail) ───
class _DetailCarousel extends StatefulWidget {
  final List<String> urls;
  const _DetailCarousel({required this.urls});
  @override
  State<_DetailCarousel> createState() => _DetailCarouselState();
}

class _DetailCarouselState extends State<_DetailCarousel> {
  final _ctrl = PageController();
  int _page = 0;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 400,
      child: Stack(children: [
        PageView.builder(
          controller: _ctrl,
          itemCount: widget.urls.length,
          onPageChanged: (i) => setState(() => _page = i),
          itemBuilder: (_, i) {
            final url = widget.urls[i];
            if (isVideoUrl(url.split('?').first)) {
              return PinchZoom(child: NetworkVideo(url: url, height: 400));
            }
            return PinchZoom(
                child: AuthorizedImage(
              imageUrl: url,
              width: double.infinity,
              fit: BoxFit.cover,
              memCacheWidth: 1440,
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
        // Тоолуур — хөвөгч back товчтой давхцахгүй байрлалд
        Positioned(
            top: 64,
            right: 16,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(AppRadii.lg)),
              child: Text('${_page + 1}/${widget.urls.length}',
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600)),
            )),
        // Цэгүүд — sheet булангийн дээгүүр харагдана
        Positioned(
            bottom: 40,
            left: 0,
            right: 0,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < widget.urls.length; i++)
                  Container(
                    width: 6,
                    height: 6,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: i == _page ? Colors.white : Colors.white38),
                  ),
              ],
            )),
      ]),
    );
  }
}

/// A 44pt minimum hit box for an action-bar control whose visual content is
/// smaller. Content stays left-aligned so the icon does not move.
class _ActionHitBox extends StatelessWidget {
  final Widget child;
  const _ActionHitBox({required this.child});

  @override
  Widget build(BuildContext context) => ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      child: Align(
          alignment: Alignment.centerLeft,
          widthFactor: 1,
          heightFactor: 1,
          child: child));
}
