import 'package:flutter/material.dart';
import '../../../core/theme/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/post_grid_thumbnail.dart';
import '../../auth/providers/auth_provider.dart';
import '../services/hashtags.dart';
import '../../../core/l10n/tr.dart';

/// The posts of one #hashtag, newest first.
class HashtagScreen extends ConsumerWidget {
  final String tag;
  const HashtagScreen({super.key, required this.tag});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Another account may see other posts: it starts over.
    final me = ref.watch(sessionUserIdProvider);
    final clean = tag.replaceAll('#', '').trim();
    return _HashtagPosts(key: ValueKey('$me/$clean'), tag: clean);
  }
}

class _HashtagPosts extends ConsumerStatefulWidget {
  final String tag;
  const _HashtagPosts({super.key, required this.tag});

  @override
  ConsumerState<_HashtagPosts> createState() => _HashtagPostsState();
}

class _HashtagPostsState extends ConsumerState<_HashtagPosts> {
  final _posts = <Map<String, dynamic>>[];
  final _scroll = ScrollController();
  String? _next;
  bool _loading = true, _failed = false, _done = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 600) _more();
    });
    _load(fresh: true);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool fresh = false}) async {
    try {
      final page = await ref
          .read(hashtagServiceProvider)
          .posts(widget.tag, before: fresh ? null : _next);
      if (!mounted) return;
      setState(() {
        if (fresh) _posts.clear();
        _posts.addAll(page.posts);
        _next = page.next;
        _done = page.next == null;
        _failed = false;
        _loading = false;
      });
      // A page may hold few posts with exactly this tag: go on until the
      // screen is full or there is nothing more.
      if (!_done) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              (!_scroll.hasClients || _scroll.position.extentAfter < 600)) {
            _more();
          }
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  void _more() {
    if (_loading || _done || _failed) return;
    _loading = true;
    _load();
  }

  void _retry() {
    setState(() {
      _failed = false;
      _loading = true;
    });
    _load(fresh: _posts.isEmpty);
  }

  Widget _tile(Map<String, dynamic> post) {
    final url = post['media_url'] as String?;
    final video = isVideoUrl(url);
    return Semantics(
      button: true,
      label: tr('Пост нээх'),
      child: GestureDetector(
        key: ValueKey('tag-post-${post['id']}'),
        onTap: () => context.push('/post/${post['id']}'),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: url == null
              ? ColoredBox(color: AppColors.bgSurface)
              : PostGridThumbnail(
                  url: url,
                  playIcon: video,
                  fallback: video
                      ? NetworkVideo(url: url, posterOnly: true)
                      : AuthorizedImage(
                          imageUrl: url,
                          fit: BoxFit.cover,
                          memCacheWidth: 400,
                          placeholder: (_, __) =>
                              ColoredBox(color: AppColors.bgSurface),
                          // The mark the other grids show, not an empty
                          // square that looks like it is still loading.
                          errorWidget: (_, __, ___) => ColoredBox(
                              color: AppColors.bgSurface,
                              child: Icon(AppIcons.imageBroken,
                                  color: AppColors.textTertiary)))),
        ),
      ),
    );
  }

  Widget _body() {
    if (_posts.isEmpty && _failed) {
      return Center(
          child: EmptyState(
              icon: Icons.wifi_off_rounded,
              title: tr('Ачаалж чадсангүй'),
              subtitle: tr('Холболтоо шалгаад дахин оролдоно уу.'),
              action: GradientButton(
                  label: tr('Дахин оролдох'),
                  size: GradientButtonSize.md,
                  fullWidth: false,
                  onPressed: _retry)));
    }
    if (_posts.isEmpty && !_done) {
      return Center(child: OwlLoading(message: tr('Постуудыг ачаалж байна')));
    }
    if (_posts.isEmpty) {
      return Center(
          child: EmptyState(
              icon: Icons.tag_rounded,
              title: tr('Пост алга байна'),
              subtitle: tr('Энэ hashtag-тай пост одоохондоо алга.')));
    }
    return RefreshIndicator(
      color: AppColors.accentText,
      backgroundColor: AppColors.bgElevated,
      onRefresh: () => _load(fresh: true),
      child: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.all(AppSpacing.x1 / 2),
            sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: AppSpacing.x1 / 2,
                    mainAxisSpacing: AppSpacing.x1 / 2),
                itemCount: _posts.length,
                itemBuilder: (_, index) => _tile(_posts[index])),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.x6),
              child: _failed
                  ? Center(
                      child: TextButton(
                          onPressed: _retry,
                          child: Text(tr('Дахин оролдох'))))
                  : _done
                      ? const SizedBox.shrink()
                      : const Center(child: OwlLoading(size: 28)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: AppColors.bgBase,
        body: SafeArea(
          bottom: false,
          child: Column(children: [
            AppHeader.title(
                title: '#${widget.tag}',
                subtitle: _done && _posts.isNotEmpty
                    ? tr('{0} пост', [_posts.length])
                    : null),
            Expanded(child: _body()),
          ]),
        ),
      );
}
