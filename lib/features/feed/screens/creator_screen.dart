import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/authorized_media.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/services/screen_cache.dart';
import '../../../core/share/share_sheet.dart';
import '../../../core/router/app_router.dart' show AppRoutes;
import '../../auth/providers/auth_provider.dart'
    show currentProfileProvider, sessionUserIdProvider;
import '../../post/services/content_publication.dart';
import '../../profile/screens/profile_screen.dart' show RepostsGrid;
import '../../profile/services/block_report_service.dart';
import '../../profile/utils/app_links.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../providers/feed_provider.dart';
import '../providers/follow_refresh.dart';
import '../services/profile_grid.dart';
import '../../discovery/services/discovery_service.dart';
import '../../../core/widgets/post_grid_thumbnail.dart';
import '../../../models/story.dart';
import '../../../models/user_profile.dart';
import '../providers/stories_provider.dart';
import '../widgets/highlights_row.dart';
import 'story_viewer_screen.dart';
import '../../../core/widgets/tab_swipe.dart';
import '../../../core/l10n/tr.dart';

class CreatorScreen extends ConsumerStatefulWidget {
  final String creatorId;
  const CreatorScreen({super.key, required this.creatorId});
  @override
  ConsumerState<CreatorScreen> createState() => _CreatorScreenState();
}

class _CreatorScreenState extends ConsumerState<CreatorScreen> {
  static const _pageSize = 30;
  static const _cols = 'id, media_url, media_type, likes_count, created_at';
  // Reels таб — сервер талд шүүнэ. Live replay нь media_type='image' тул
  // өргөтгөлөөр ч шалгана (профайлын isVideoUrl-тай ижил дүрэм)
  static const _videoFilter = 'media_type.eq.video,'
      'media_url.ilike.%.mp4,media_url.ilike.%.webm,'
      'media_url.ilike.%.mov,media_url.ilike.%.m4v';

  Map<String, dynamic>? _profile;
  bool _loading = true;
  bool _error = false; // профайл татаж чадсангүй — retry харуулна
  int _loadGen = 0; // давхар _load-ийн хуучин хариуг хаяна
  bool _isFollowing = false;
  bool _followRequested = false;
  bool _canView = false;
  bool _followLoading = false;
  bool _isBlocked = false;
  bool _unblocking = false;

  /// Their stories of now; null while there are none for me.
  StoryRing? _stories;
  late (String?, int, String) _scope;
  int _scopeEpoch = 0;
  int _tab = 0; // 0 = Posts, 1 = Reels, 2 = Reposts (профайлтай ижил icon таб)

  // Таб тус бүр өөрийн cursor хуудаслалттай (Reels нь анх нээхэд л татагдана)
  final _postsPager = _Pager();
  final _reelsPager = _Pager(reelsOnly: true);

  bool get _isMe => SupabaseService.currentUser?.id == widget.creatorId;

  bool _isVid(Map<String, dynamic> p) =>
      p['media_type'] == 'video' ||
      isVideoUrl((p['media_url'] as String?)?.split('?').first);

  /// Profiles opened earlier in this session: opening one again shows it
  /// at once and refreshes it quietly.
  static final _seen = ScreenCache<_CreatorSeen>();

  String? get _seenKey => ScreenCache.key(_scope.$1, widget.creatorId, _scope.$2);

  bool _restoreSeen() {
    final seen = _seen.get(_seenKey);
    if (seen == null) return false;
    _profile = seen.profile;
    _isFollowing = seen.following;
    _followRequested = seen.requested;
    _canView = seen.canView;
    _isBlocked = seen.blocked;
    _loading = false;
    _postsPager
      ..items.addAll(seen.posts)
      ..cursor = seen.cursor
      ..hasMore = seen.hasMore
      ..touched = true;
    return true;
  }

  void _rememberSeen() {
    final profile = _profile;
    if (profile == null || _error || _loading) return;
    _seen.put(
        _seenKey,
        _CreatorSeen(
            profile: profile,
            following: _isFollowing,
            requested: _followRequested,
            canView: _canView,
            blocked: _isBlocked,
            posts: List.of(_postsPager.items),
            cursor: _postsPager.cursor,
            hasMore: _postsPager.hasMore));
  }

  @override
  void initState() {
    super.initState();
    _scope = _readScope();
    _load(silent: _restoreSeen());
  }

  @override
  void dispose() {
    // With what was on screen last (a follow, more posts loaded).
    _rememberSeen();
    super.dispose();
  }

  (String?, int, String) _readScope() => (
        ref.read(sessionUserIdProvider),
        ref.read(socialVersionProvider),
        widget.creatorId,
      );

  bool _current(int epoch) =>
      mounted &&
      epoch == _scopeEpoch &&
      _scope == _readScope() &&
      _scope.$1 == SupabaseService.currentUser?.id;

  void _scopeChanged() {
    final next = _readScope();
    if (next == _scope) return;
    setState(() {
      _scope = next;
      _scopeEpoch++;
      _loadGen++;
      _profile = null;
      _stories = null;
      _loading = true;
      _error = false;
      _canView = false;
      _isFollowing = false;
      _followRequested = false;
      _isBlocked = false;
      _followLoading = false;
      _unblocking = false;
      for (final pager in [_postsPager, _reelsPager]) {
        pager.gen++;
        pager.items.clear();
        pager.cursor = null;
        pager.hasMore = true;
        pager.loading = false;
        pager.error = false;
      }
    });
    _load();
  }

  @override
  void didUpdateWidget(CreatorScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.creatorId != widget.creatorId) _scopeChanged();
  }

  // Буцах — shared линк / refresh-ээр орсон бол pop хийх юм байхгүй
  // (AppHeader-ийн нийтлэг дүрэм, DS-06)
  void _goBack() {
    if (!mounted) return;
    AppHeader.goBack(context,
        fallbackLocation: _isMe ? AppRoutes.profile : AppRoutes.feed);
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    // Алдаа: dangerFill дээр цагаан бичиг (DS-01) — theme-ийн snackbar
    // бичиг Day горимд бараан тул улаан дээр өнгийг тодорхой өгнө.
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(msg,
            style: error ? const TextStyle(color: Colors.white) : null),
        backgroundColor: error ? AppColors.dangerFill : null));
  }

  /// Профайл + дагалт + блок + постын эхний хуудас.
  /// [silent] — дахин ачааллахад алдааны toast гаргахгүй (буцаж ирэх үед).
  Future<void> _load({bool silent = false}) async {
    _loadStories();
    _loadCollections();
    final epoch = _scopeEpoch;
    final gen = ++_loadGen;
    final me = SupabaseService.currentUser?.id;
    // Постын эхний хуудас профайлтай зэрэг татагдана — өөрийн retry-тэй
    final pages = Future.wait([
      _reloadPager(_postsPager),
      if (_reelsPager.touched) _reloadPager(_reelsPager),
    ]);
    try {
      final results = await Future.wait(<Future<dynamic>>[
        SupabaseService.client
            .from('profiles')
            // By name: a guest may not read every column (202612230107).
            .select('id, username, full_name, avatar_url, cover_url, bio, '
                'is_private, is_verified, is_business, '
                'followers_count, following_count, posts_count')
            .eq('id', widget.creatorId)
            .maybeSingle(),
        if (me != null && me != widget.creatorId)
          SupabaseService.client
              .from('follows')
              .select('follower_id')
              .eq('follower_id', me)
              .eq('following_id', widget.creatorId)
              .maybeSingle()
        else
          Future<dynamic>.value(null),
        if (me != null && me != widget.creatorId)
          BlockReportService.isBlocked(widget.creatorId)
        else
          Future<dynamic>.value(false),
        DiscoveryService().relationship(widget.creatorId),
      ]);
      await pages;
      if (!_current(epoch) || gen != _loadGen) return;
      DiscoveryService().activity('profile_view', target: widget.creatorId);
      setState(() {
        _profile = results[0] as Map<String, dynamic>?;
        _isFollowing = results[1] != null;
        _isBlocked = results[2] == true;
        final relation = results[3] as SocialRelationship;
        _isBlocked = _isBlocked || relation.blocked;
        _isFollowing = relation.following;
        _followRequested = relation.requested;
        _canView = relation.canView;
        _loading = false;
        _error = false;
      });
      // Gone, or they blocked me since: not shown from memory either.
      if (_profile == null) _seen.remove(_seenKey);
      _rememberSeen();
    } catch (_) {
      await pages; // _reloadPager өөрөө алдаагаа барьдаг
      if (!_current(epoch) || gen != _loadGen) return;
      if (_profile != null) {
        // Шинэчлэл бүтэлгүйтвэл байгаа өгөгдлөө хэвээр үлдээнэ
        setState(() => _loading = false);
        if (!silent) _toast(tr('Шинэчилж чадсангүй'));
      } else {
        // Хуурамч "User 0/0/0" биш — алдаа + "Дахин оролдох"
        setState(() {
          _loading = false;
          _error = true;
        });
      }
    }
  }

  /// The ring of the picture. Without an answer it stays as it is.
  /// Whether they have places to show: a button to an empty page helps nobody.
  bool _hasCollections = false;

  Future<void> _loadCollections() async {
    final epoch = _scopeEpoch;
    try {
      final count = await SupabaseService.client
          .from('place_collections')
          .count()
          .eq('user_id', widget.creatorId);
      if (_current(epoch)) setState(() => _hasCollections = count > 0);
    } catch (_) {}
  }

  Future<void> _loadStories() async {
    final epoch = _scopeEpoch;
    try {
      final stories = await StoryService.ringOf(widget.creatorId);
      if (_current(epoch)) setState(() => _stories = stories);
    } catch (_) {}
  }

  /// Also a person I muted or do not follow: their stories are only here.
  Future<void> _openStories() async {
    final rings = unexpiredRings([if (_stories case final ring?) ring]);
    if (rings.isNotEmpty) {
      await Navigator.of(context, rootNavigator: true).push(PageRouteBuilder(
          opaque: false,
          pageBuilder: (_, __, ___) => StoryViewerScreen(rings: rings),
          transitionsBuilder: (_, a, __, c) =>
              FadeTransition(opacity: a, child: c)));
    }
    if (!mounted) return;
    ref.invalidate(storiesProvider);
    _loadStories();
  }

  /// Зөвхөн тоонуудыг серверээс дахин унших (дагах/жагсаалтаас буцах үед)
  Future<void> _refreshCounts() async {
    final epoch = _scopeEpoch;
    try {
      final row = await SupabaseService.client
          .from('profiles')
          .select('followers_count, following_count, posts_count')
          .eq('id', widget.creatorId)
          .maybeSingle();
      if (!_current(epoch) || row == null) return;
      setState(() => _profile = {...?_profile, ...row});
    } catch (_) {}
  }

  Future<List<Map<String, dynamic>>> _fetchPage(
      _Pager pg, String? before) async {
    var q = SupabaseService.client
        .from('posts')
        .select(_cols)
        .eq('user_id', widget.creatorId);
    if (pg.reelsOnly) q = q.or(_videoFilter);
    if (before != null) q = q.lt('created_at', before);
    final data = await q.order('created_at', ascending: false).limit(_pageSize);
    return (data as List).cast<Map<String, dynamic>>();
  }

  /// Эхний хуудсыг дахин татна — хуучин мөрүүд шинэ нь ирэх хүртэл харагдана
  Future<void> _reloadPager(_Pager pg) async {
    final epoch = _scopeEpoch;
    final gen = ++pg.gen;
    pg.touched = true;
    pg.loading = true;
    pg.error = false;
    try {
      // Asked for along with the page, so the profile opens as fast as before.
      final arranged = pg.reelsOnly ? null : ProfileGrid.of(widget.creatorId);
      final rows = await _fetchPage(pg, null);
      final grid = await arranged;
      final shown = await grid?.pinnedFirst(rows, _cols) ?? rows;
      if (!_current(epoch) || gen != pg.gen) return;
      pg.hidden = grid?.hidden ?? const {};
      pg.items
        ..clear()
        ..addAll([
          for (final row in shown)
            if (!pg.hidden.contains(row['id']))
              {...row, 'pinned': grid?.pinned.contains(row['id'])}
        ]);
      pg.cursor = rows.isNotEmpty ? rows.last['created_at'] as String? : null;
      pg.hasMore = rows.length == _pageSize;
    } catch (_) {
      // Мөр байхгүй үед л алдаа (retry) — байвал хуучнаа хэвээр үлдээнэ
      if (_current(epoch) && gen == pg.gen && pg.items.isEmpty) pg.error = true;
    } finally {
      if (_current(epoch) && gen == pg.gen) {
        pg.loading = false;
        if (mounted) setState(() {});
      }
    }
  }

  /// Дараагийн хуудас (cursor = сүүлийн мөрийн created_at)
  Future<void> _loadMore(_Pager pg) async {
    if (pg.loading || !pg.hasMore || pg.error) return;
    final epoch = _scopeEpoch;
    final gen = pg.gen;
    pg.touched = true;
    pg.loading = true;
    try {
      final rows = await _fetchPage(pg, pg.cursor);
      if (!_current(epoch) || gen != pg.gen) return;
      if (rows.isNotEmpty) pg.cursor = rows.last['created_at'] as String?;
      pg.hasMore = rows.length == _pageSize;
      // A pinned post is in front already.
      final have = {for (final p in pg.items) p['id']};
      pg.items.addAll(rows.where((row) =>
          !have.contains(row['id']) && !pg.hidden.contains(row['id'])));
    } catch (_) {
      // Түр алдааг "дууссан" мэт харуулахгүй — footer-т retry
      if (_current(epoch) && gen == pg.gen) pg.error = true;
    } finally {
      if (_current(epoch) && gen == pg.gen) {
        pg.loading = false;
        if (mounted) setState(() {});
      }
    }
  }

  /// Post detail-аас буцахад — тухайн tile-г л шинэчилнэ (устгасан бол
  /// хасна, like тоо). Grid-ийг page1 болгож богиносгохгүй тул гулгалт хадгалагдана.
  Future<void> _syncTile(String id) async {
    final epoch = _scopeEpoch;
    try {
      final row = await SupabaseService.client
          .from('posts')
          .select('id, likes_count')
          .eq('id', id)
          .maybeSingle();
      if (!_current(epoch)) return;
      setState(() {
        for (final pg in [_postsPager, _reelsPager]) {
          if (row == null) {
            pg.items.removeWhere((p) => '${p['id']}' == id);
          } else {
            for (var i = 0; i < pg.items.length; i++) {
              if ('${pg.items[i]['id']}' == id) {
                pg.items[i] = {
                  ...pg.items[i],
                  'likes_count': row['likes_count']
                };
              }
            }
          }
        }
      });
      if (row == null) {
        ref.read(feedProvider.notifier).removeLocal(id);
        _refreshCounts();
      }
    } catch (_) {}
  }

  Future<void> _toggleFollow() async {
    final epoch = _scopeEpoch;
    final me = SupabaseService.currentUser?.id;
    if (me == null) {
      // Shared линкээр нэвтрээгүй орсон — чимээгүй биш, нэвтрэхийг санал болгоно
      _toast(tr('Дагахын тулд нэвтэрнэ үү'));
      context.push(
          '/auth?next=${Uri.encodeComponent('/creator/${widget.creatorId}')}');
      return;
    }
    if (_followLoading) return;
    final was = _isFollowing;
    HapticFeedback.lightImpact();
    setState(() => _followLoading = true);
    try {
      final result = await DiscoveryService()
          .follow(widget.creatorId, !(was || _followRequested));
      if (!_current(epoch)) return;
      _loadGen++; // a refresh asked for before this tap is older than it
      // Шууд ±1 харуулаад, серверийн яг тоогоор солино (trigger аль хэдийн ажилласан)
      final c = (_profile?['followers_count'] as num?)?.toInt() ?? 0;
      setState(() {
        _isFollowing = result == 'following';
        _followRequested = result == 'requested';
        _profile = {
          ...?_profile,
          'followers_count': was
              ? math.max(0, c - 1)
              : result == 'following'
                  ? c + 1
                  : c,
        };
      });
      ref.invalidate(currentProfileProvider); // миний "ДАГАЖ БУЙ" тоо
      if (_followRequested) _toast(tr('Дагах хүсэлт илгээлээ'));
      if (was && _profile?['is_private'] != false) {
        ref.read(socialVersionProvider.notifier).state++;
      } else {
        refreshAfterFollow(ref.invalidate);
        _refreshCounts();
      }
    } on PostgrestException catch (e) {
      if (!_current(epoch)) return;
      if (e.code == '23505') {
        // Аль хэдийн дагасан (эхний шалгалт алдаа өгсөн байж болно) — төлөвөө засна
        setState(() => _isFollowing = true);
        await _refreshCounts();
      } else {
        _toast(was ? tr('Дагахаа болиулж чадсангүй') : tr('Дагаж чадсангүй'),
            error: true);
      }
    } catch (_) {
      if (!_current(epoch)) return;
      _toast(was ? tr('Дагахаа болиулж чадсангүй') : tr('Дагаж чадсангүй'),
          error: true);
    } finally {
      if (_current(epoch)) setState(() => _followLoading = false);
    }
  }

  Future<void> _unblock() async {
    if (_unblocking) return;
    final epoch = _scopeEpoch;
    final service = ref.read(blockMutationServiceProvider);
    final session = service.captureSession();
    setState(() => _unblocking = true);
    try {
      await service.setBlocked(session, widget.creatorId, blocked: false);
      if (!_current(epoch) || !session.isCurrent) return;
      ref.invalidate(blockedIdsProvider);
      _toast(tr('Блок цуцлагдлаа'));
      ref.read(socialVersionProvider.notifier).state++;
    } catch (error) {
      if (_current(epoch)) {
        _toast(
            error is PublicationFailure
                ? error.message
                : tr('Блок цуцалж чадсангүй'),
            error: true);
      }
    } finally {
      session.close();
      if (_current(epoch)) setState(() => _unblocking = false);
    }
  }

  // Блоклосны дараа — feed-ээс түүний бүх постыг шууд арилгаад буцна
  void _onBlocked() {
    if (!mounted) return;
    ref.read(feedProvider.notifier).removeAuthor(widget.creatorId);
    ref.invalidate(blockedIdsProvider);
    setState(() => _isBlocked = true);
    _goBack();
  }

  /// Ачаалж буй / алдааны төлөв — буцах товч үргэлж харагдана
  Widget _shell(Widget body) => Scaffold(
        backgroundColor: AppColors.bgBase,
        body: Stack(children: [
          Positioned.fill(child: body),
          // Зөвхөн буцах товчтой толгой (DS-06); status bar-ыг өөрөө тооцно
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: AppHeader.title(title: '', onBack: _goBack),
          ),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    ref.listen(sessionUserIdProvider, (_, __) => _scopeChanged());
    ref.listen(socialVersionProvider, (_, __) => _scopeChanged());
    if (_loading) {
      return _shell(
          Center(child: OwlLoading(message: tr('Профайл ачаалж байна'))));
    }
    if (_error || _profile == null) {
      // Сүлжээний алдаа эсвэл устсан/байхгүй хэрэглэгч (хуучин shared линк)
      return _shell(Center(
        child: SingleChildScrollView(
          child: EmptyState(
            icon: _error ? Icons.cloud_off_outlined : Icons.person_off_outlined,
            title: _error ? tr('Ачаалж чадсангүй') : tr('Хэрэглэгч олдсонгүй##User not found'),
            subtitle: _error
                ? tr('Интернэт холболтоо шалгаад дахин оролдоно уу')
                : tr('Энэ хэрэглэгч устсан эсвэл холбоос буруу байна'),
            action: _error
                ? GradientButton(
                    label: tr('Дахин оролдох'),
                    size: GradientButtonSize.md,
                    fullWidth: false,
                    onPressed: () {
                      setState(() {
                        _loading = true;
                        _error = false;
                      });
                      _load();
                    })
                : null,
          ),
        ),
      ));
    }

    final username = _profile?['username'] as String? ?? 'User';
    final handle = username.replaceAll('@', '');
    final bio = _profile?['bio'] as String?;
    final avatarUrl = _profile?['avatar_url'] as String?;
    final coverUrl = _profile?['cover_url'] as String?;
    final initial = handle.isNotEmpty ? handle[0].toUpperCase() : '?';
    final followers = (_profile?['followers_count'] as num?)?.toInt() ?? 0;
    final following = (_profile?['following_count'] as num?)?.toInt() ?? 0;
    // posts_count (trigger-ээр шинэчлэгддэг) — ачаалсан хуудсаас бага байж болохгүй
    final postsCount = math.max(
        (_profile?['posts_count'] as num?)?.toInt() ?? 0,
        _postsPager.items.length);
    final isMe = _isMe;

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      body: RefreshIndicator(
        onRefresh: () => _load(),
        color: AppColors.accentText,
        backgroundColor: AppColors.bgElevated,
        // Pulling sideways goes between the tabs below.
        child: TabSwipe(
          index: _tab,
          count: 3,
          onChanged: (tab) => setState(() => _tab = tab),
          child: CustomScrollView(
            // Агуулга богино үед ч pull-to-refresh ажиллана
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              // ── Hero: бүтэн өргөн cover + голд давхарласан avatar (профайлтай ижил) ──
              SliverToBoxAdapter(
                child: Column(children: [
                  Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.bottomCenter,
                    children: [
                      // Room for the lower half of the picture, which would
                      // not feel a tap outside of this box.
                      Padding(
                          padding: const EdgeInsets.only(bottom: 48),
                          child: DarkSystemUi(child: _CreatorCover(url: coverUrl))),
                      // Дээд толгой (DS-06) — буцах + options, cover дээгүүр
                      // медиа горимын шилэн товч; status bar-ыг өөрөө тооцно
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: AppHeader.media(
                          scrim: true,
                          onBack: _goBack,
                          actions: [
                            if (!isMe && !_isBlocked)
                              GlassIconButton(
                                icon: AppIcons.share,
                                onMedia: true,
                                tooltip: tr('Хуваалцах'),
                                onTap: () => showShareSheet(
                                    context,
                                    ShareContent(
                                        url: profileLink(widget.creatorId),
                                        title: profileShareTitle(handle)),
                                    chatMessage:
                                        profileChatMessage(widget.creatorId)),
                              ),
                            if (isMe)
                              GlassIconButton(
                                icon: Icons.settings_outlined,
                                onMedia: true,
                                tooltip: tr('Тохиргоо'),
                                onTap: () => context.push(AppRoutes.settings),
                              )
                            else
                              GlassIconButton(
                                icon: AppIcons.more,
                                onMedia: true,
                                tooltip: tr('Бусад'),
                                onTap: () => showUserOptionsSheet(
                                  context,
                                  userId: widget.creatorId,
                                  username: handle,
                                  onBlocked: _onBlocked,
                                ),
                              ),
                          ],
                        ),
                      ),
                      // Avatar 96 — cover-ийг -48 давхарлан голд, неон glow
                      Positioned(
                        bottom: 0,
                        child: Container(
                          width: 96,
                          height: 96,
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.bgBase,
                            boxShadow: [
                              BoxShadow(
                                  color: AppColors.neonCyan
                                      .withValues(alpha: 0.30),
                                  blurRadius: 24,
                                  spreadRadius: -2),
                              BoxShadow(
                                  color:
                                      AppColors.magenta.withValues(alpha: 0.22),
                                  blurRadius: 28,
                                  spreadRadius: -4),
                            ],
                          ),
                          child: Semantics(
                            button: _stories != null,
                            label: _stories == null ? null : tr('Story үзэх'),
                            child: GestureDetector(
                              key: const ValueKey('creator-story'),
                              onTap: _stories == null ? null : _openStories,
                              child: AppAvatar(
                                  imageUrl: avatarUrl,
                                  initial: initial,
                                  size: 88,
                                  showRing: _stories != null),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.x3),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          // ── Нэр (голд, h2) + @handle eyebrow ──
                          // The same name as on their stories and posts.
                          Text(
                              UserProfile.nameToShow(
                                  handle, _profile?['full_name'] as String?),
                              textAlign: TextAlign.center,
                              style: AppTextStyles.h2),
                          const SizedBox(height: 4),
                          Text('@$handle',
                              textAlign: TextAlign.center,
                              style: AppTextStyles.labelSm.copyWith(
                                  color: AppColors.neonCyan,
                                  letterSpacing: 1.2)),

                          // ── Bio (голд, 2 мөр) ──
                          if (bio != null && bio.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 300),
                              child: Text(bio,
                                  textAlign: TextAlign.center,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTextStyles.bodySm.copyWith(
                                      color: AppColors.textSecondary,
                                      height: 1.45)),
                            ),
                          ],
                          const SizedBox(height: 20),

                          // ── Stats — нэг glass card, hairline хуваагчтай (профайлтай ижил) ──
                          Container(
                            decoration: BoxDecoration(
                              color:
                                  AppColors.bgElevated.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(AppRadii.lg),
                              boxShadow: AppColors.shadowCard,
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 18),
                            child: Row(children: [
                              Expanded(
                                  child: _Stat(
                                      label: postsCount == 1
                                          ? tr('Пост##Post')
                                          : tr('Пост'),
                                      value: postsCount)),
                              Container(
                                  width: 1,
                                  height: 36,
                                  color: AppColors.hairline),
                              // The two counts open the lists: said to a
                              // screen reader as buttons.
                              Expanded(
                                  child: Semantics(
                                button: true,
                                child: MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    // Жагсаалтаас буцахад тоог серверээс дахин уншина
                                    onTap: () async {
                                      await context.push(
                                          '/follows/${widget.creatorId}?tab=followers');
                                      if (mounted) _refreshCounts();
                                    },
                                    child: _Stat(
                                        label: followers == 1
                                            ? tr('Дагагч##one')
                                            : tr('Дагагч'),
                                        value: followers,
                                        gradient: true)),
                              ))),
                              Container(
                                  width: 1,
                                  height: 36,
                                  color: AppColors.hairline),
                              Expanded(
                                  child: Semantics(
                                button: true,
                                child: MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () async {
                                      await context.push(
                                          '/follows/${widget.creatorId}?tab=following');
                                      if (mounted) _refreshCounts();
                                    },
                                    child: _Stat(
                                        label: tr('Дагаж буй'), value: following)),
                              ))),
                            ]),
                          ),
                          const SizedBox(height: 16),

                          // ── Action мөр — бүтэн өргөн pill товчнууд ──
                          if (isMe)
                            GradientButton(
                              label: tr('Профайл засах'),
                              height: 48,
                              icon: const Icon(Icons.edit_outlined,
                                  color: Colors.white, size: 16),
                              // /auth/setup биш — router бүртгэлтэйг feed рүү
                              // шиддэг. Буцахад шинэ bio/avatar-ыг чимээгүй ачаална.
                              onPressed: () async {
                                await context.push(AppRoutes.editProfile);
                                if (mounted) _load(silent: true);
                              },
                            )
                          else if (_isBlocked)
                            _BlockedNotice(
                                busy: _unblocking, onUnblock: _unblock)
                          else
                            // Нарийн дэлгэц эсвэл томруулсан бичвэрт хоёр товч
                            // дээр-доороо бүтэн өргөнөөр: хагас өргөнд "Мессеж",
                            // "Хүсэлттэй" үгийн дундуур тасардаг.
                            LayoutBuilder(builder: (context, constraints) {
                              // Дагах (primary) ↔ Дагасан / Хүсэлттэй (secondary)
                              final follow = _FollowBtn(
                                  isFollowing: _isFollowing,
                                  requested: _followRequested,
                                  loading: _followLoading,
                                  onTap: _toggleFollow);
                              // Мессеж — secondary pill (DS-03)
                              final message = OutlineButton(
                                label: tr('Мессеж##Message'),
                                height: 48,
                                icon: const Icon(AppIcons.message, size: 16),
                                onPressed: () =>
                                    context.push('/dm/${widget.creatorId}'),
                              );
                              final stack = constraints.maxWidth < 300 ||
                                  MediaQuery.textScalerOf(context).scale(15) >
                                      16.5;
                              return stack
                                  ? Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        follow,
                                        const SizedBox(height: AppSpacing.x3),
                                        message,
                                      ],
                                    )
                                  : Row(children: [
                                      Expanded(child: follow),
                                      const SizedBox(width: 12),
                                      Expanded(child: message),
                                    ]);
                            }),
                          // Above the tabs, as on my own profile: under
                          // them it read as part of the grid.
                          // Secondary pill (DS-03), Мессеж товчтой ижил өндөр.
                          if (isMe || _hasCollections) ...[
                          const SizedBox(height: 12),
                          OutlineButton(
                              label: tr('Газрын цуглуулга'),
                              height: 48,
                              icon: const Icon(AppIcons.collection, size: 16),
                              onPressed: () => context
                                  .push('/collections/${widget.creatorId}')),
                          ],
                          const SizedBox(height: 20),
                          if (_canView || isMe)
                            HighlightsRow(
                                person: UserProfile.fromJson(
                                    {..._profile!, 'id': widget.creatorId}),
                                mine: isMe),

                          // ── Icon-only таб (grid / reels) — профайлтай ижил underline ──
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              _IconTab(
                                  icon: Icons.grid_on,
                                  label: tr('Нийтлэл'),
                                  selected: _tab == 0,
                                  onTap: () => setState(() => _tab = 0)),
                              const SizedBox(width: AppSpacing.x8),
                              // Богино видео: идэвхгүй = outline, идэвхтэй = filled
                              _IconTab(
                                  icon: _tab == 1
                                      ? AppIcons.shortVideoActive
                                      : AppIcons.shortVideo,
                                  label: tr('Бичлэг'),
                                  selected: _tab == 1,
                                  onTap: () => setState(() => _tab = 1)),
                              const SizedBox(width: AppSpacing.x8),
                              _IconTab(
                                  icon: Icons.repeat_rounded,
                                  label: tr('Repost##many'),
                                  selected: _tab == 2,
                                  onTap: () => setState(() => _tab = 2)),
                            ],
                          ),
                          const SizedBox(height: 10),
                        ]),
                  ),
                ]),
              ),

              // ── Posts grid — нягт 2px завсартай, cursor хуудаслалттай ──
              if (!_canView && !isMe)
                SliverToBoxAdapter(
                    child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Column(children: [
                          Icon(Icons.lock_outline,
                              size: 40, color: AppColors.textTertiary),
                          const SizedBox(height: 12),
                          // Centred when it wraps on a narrow phone, in the
                          // app's own text style.
                          Text(tr('Хувийн профайл · Дагах хүсэлт илгээгээрэй'),
                              textAlign: TextAlign.center,
                              style: AppTextStyles.bodyMd
                                  .copyWith(color: AppColors.textSecondary))
                        ]))),
              if (_canView || isMe) ..._gridSlivers(isMe),
            ])),
      ),
    );
  }

  List<Widget> _gridSlivers(bool isMe) {
    if (_tab == 2) return [RepostsGrid(userId: widget.creatorId)];
    final pg = _tab == 1 ? _reelsPager : _postsPager;
    final shown = pg.items;

    // Эхний хуудас алдаа өгсөн — хоосон төлөвтэй андуурахгүй, retry
    if (shown.isEmpty && pg.error && !pg.loading) {
      return [SliverToBoxAdapter(child: _retryBlock(pg))];
    }

    // Бүгд ачаалагдсан ч хоосон — өөрийнх бол хуваалцах CTA
    if (shown.isEmpty && !pg.hasMore && !pg.loading) {
      return [
        // Not SliverFillRemaining: it asks for an intrinsic height, which
        // EmptyState's LayoutBuilder cannot give, and the page stayed empty.
        SliverToBoxAdapter(
            child: EmptyState(
              illustration: _tab == 1
                  ? 'assets/images/illustrations/empty_creator.svg'
                  : 'assets/images/illustrations/empty_profile.svg',
              title: _tab == 1 ? tr('Бичлэг алга байна') : tr('Пост алга байна'),
              action: isMe
                  ? GradientButton(
                      label: _tab == 1 ? tr('Бичлэг хуваалцах') : tr('Пост хуваалцах'),
                      size: GradientButtonSize.md,
                      fullWidth: false,
                      onPressed: () async {
                        await context.push(_tab == 1
                            ? AppRoutes.createReel
                            : AppRoutes.createPost);
                        if (mounted) _load(silent: true);
                      })
                  : null,
            )),
      ];
    }

    return [
      SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          sliver: SliverGrid(
            delegate: SliverChildBuilderDelegate((_, i) => _tile(shown[i]),
                // Builder нь shown[i]-г уншдаг тул тоо нь ч shown-оос
                childCount: shown.length),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3, mainAxisSpacing: 2, crossAxisSpacing: 2),
          )),
      // Footer — SliverList дотор тул дэлгэцэнд ойртоход л build хийгдэнэ,
      // дараагийн хуудас гүйлгэж хүрэхэд татагдана (бүгдийг нэг дор биш)
      SliverList(
          delegate: SliverChildBuilderDelegate((_, __) => _footer(pg),
              childCount: 1)),
    ];
  }

  Widget _footer(_Pager pg) {
    if (pg.error) return _retryBlock(pg);
    if (!pg.hasMore) return const SizedBox(height: 24);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadMore(pg);
    });
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Center(
          child: CircularProgressIndicator(
              color: AppColors.accentText, strokeWidth: 2)),
    );
  }

  // Татах алдааны retry — footer болон эхний хуудсанд
  Widget _retryBlock(_Pager pg) => Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.cloud_off_outlined,
                color: AppColors.textTertiary, size: 36),
            const SizedBox(height: 10),
            Text(tr('Ачаалж чадсангүй'),
                style: AppTextStyles.bodySm
                    .copyWith(color: AppColors.textSecondary)),
            const SizedBox(height: 12),
            GradientButton(
              label: tr('Дахин оролдох'),
              size: GradientButtonSize.md,
              fullWidth: false,
              onPressed: () {
                setState(() => pg.error = false);
                pg.items.isEmpty ? _reloadPager(pg) : _loadMore(pg);
              },
            ),
          ]),
        ),
      );

  Widget _tile(Map<String, dynamic> p) {
    final id = '${p['id']}';
    final url = p['media_url'] as String?;
    final likes = (p['likes_count'] as num?)?.toInt() ?? 0;
    final isVid = url != null && _isVid(p);
    return MouseRegion(
      key: ValueKey('creator-post-$id'),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () async {
          await context.push('/post/$id');
          // Буцахад устгасан/like өөрчлөгдсөн эсэхийг тусгана
          if (mounted) _syncTile(id);
        },
        child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Stack(fit: StackFit.expand, children: [
            if (isVid)
              // Видеоны эхний кадрыг cover болгож харуулна
              // (профайлын grid-тэй ижил — posterOnly дарагдана)
              PostGridThumbnail(
                  url: url,
                  fallback: NetworkVideo(
                      url: url, posterOnly: true, showPosterIcon: false))
            else if (url != null)
              PostGridThumbnail(
                  url: url,
                  fallback: AuthorizedImage(
                      imageUrl: url,
                      fit: BoxFit.cover,
                      memCacheWidth: 400,
                      fadeInDuration: const Duration(milliseconds: 150),
                      placeholder: (_, __) =>
                          Container(color: AppColors.bgSurface),
                      errorWidget: (_, __, ___) =>
                          Container(color: AppColors.bgSurface)))
            else
              Container(color: AppColors.bgSurface),
            if (p['pinned'] == true)
              const Positioned(
                top: 6,
                left: 6,
                child: IgnorePointer(
                  child: Icon(Icons.push_pin_rounded,
                      color: Colors.white,
                      size: 16,
                      shadows: [Shadow(color: Colors.black54, blurRadius: 6)]),
                ),
              ),
            // Видео badge — баруун дээд (профайлтай ижил)
            // Медиа дээр тул горимоос үл хамааран харанхуй
            if (isVid)
              Positioned(
                top: 6,
                right: 6,
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadii.sm),
                    color: AppColors.bgBaseDark.withValues(alpha: 0.5),
                  ),
                  child: const Icon(Icons.videocam_rounded,
                      color: AppColors.neonCyanDark, size: 14),
                ),
              ),
            // Like тоо — 0 бол харуулахгүй (профайлтай ижил)
            if (likes > 0)
              Positioned(
                  bottom: 6,
                  left: 6,
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(AppIcons.likeActive,
                        color: Colors.white, size: 13),
                    const SizedBox(width: 3),
                    Text(_fmt(likes),
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            shadows: [
                              Shadow(blurRadius: 4, color: Colors.black)
                            ])),
                  ])),
          ]),
        ),
      ),
    );
  }

  String _fmt(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }
}

/// Нэг табын cursor хуудаслалтын төлөв (Постууд / Reels тус тусдаа)
/// What a profile showed last time (see [ScreenCache]).
class _CreatorSeen {
  final Map<String, dynamic> profile;
  final bool following, requested, canView, blocked;
  final List<Map<String, dynamic>> posts;
  final String? cursor;
  final bool hasMore;
  const _CreatorSeen(
      {required this.profile,
      required this.following,
      required this.requested,
      required this.canView,
      required this.blocked,
      required this.posts,
      required this.cursor,
      required this.hasMore});
}

class _Pager {
  final bool reelsOnly;
  _Pager({this.reelsOnly = false});

  final List<Map<String, dynamic>> items = [];
  Set<String> hidden = const {}; // эзэн нь зөвхөн Reels табд үлдээсэн бичлэг
  String? cursor; // сүүлийн мөрийн created_at
  bool hasMore = true;
  bool loading = false;
  bool error = false;
  bool touched = false; // нэг ч удаа татаж эхэлсэн эсэх (Reels lazy)
  int gen = 0; // reload хийхэд хуучин хүсэлтийн хариуг хаяна
}

/// Блоклосон хэрэглэгчийн профайл дээр — Дагах/Мессежийн оронд
class _BlockedNotice extends StatelessWidget {
  final bool busy;
  final VoidCallback onUnblock;
  const _BlockedNotice({required this.busy, required this.onUnblock});

  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          color: AppColors.bgSurface,
          borderRadius: BorderRadius.circular(AppRadii.lg),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(Icons.block, color: AppColors.danger, size: 16),
            const SizedBox(width: 8),
            Flexible(
              child: Text(tr('Та энэ хэрэглэгчийг блоклосон'),
                  textAlign: TextAlign.center,
                  style: AppTextStyles.bodySm
                      .copyWith(color: AppColors.textSecondary)),
            ),
          ]),
          const SizedBox(height: 12),
          GradientButton(
            label: tr('Блокоо цуцлах'),
            size: GradientButtonSize.md,
            fullWidth: false,
            busy: busy,
            onPressed: onUnblock,
          ),
        ]),
      );
}

/// Creator cover — бүтэн өргөн 160, доошоо bgBase руу уусна,
/// cover байхгүй бол неон gradient wash fallback.
class _CreatorCover extends StatelessWidget {
  final String? url;
  const _CreatorCover({required this.url});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 160,
      width: double.infinity,
      child: Stack(fit: StackFit.expand, children: [
        if (url != null && url!.isNotEmpty)
          AuthorizedImage(
              imageUrl: url!,
              fit: BoxFit.cover,
              memCacheWidth: 900,
              fadeInDuration: const Duration(milliseconds: 180),
              placeholder: (_, __) => Container(color: AppColors.bgSurface),
              errorWidget: (_, __, ___) => _fallback())
        else
          _fallback(),
        // Доод fade — void bg руу бүрэн уусаж avatar ялгарна
        // (дунд цэг = bgBase 40% — харанхуйд хуучин 0x66050505-тай ижил)
        DecoratedBox(
            decoration: BoxDecoration(
                gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
              Colors.transparent,
              AppColors.bgBase.withValues(alpha: 0.4),
              AppColors.bgBase,
            ],
                    stops: const [
              0.4,
              0.75,
              1.0
            ]))),
      ]),
    );
  }

  // Неон wash — magenta дээрээс void bg руу уусна (хуучин header-ийн өнгө)
  Widget _fallback() => Container(
        decoration: BoxDecoration(
            gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomCenter,
                colors: [
              AppColors.magenta.withValues(alpha: 0.22),
              AppColors.accentPurple.withValues(alpha: 0.10),
              AppColors.bgBase,
            ],
                stops: const [
              0.0,
              0.45,
              1.0
            ])),
      );
}

// ─── Icon-only таб — сонгогдсон үед cyan underline glow bar 24×3 ───
// (профайлын дэлгэцтэй ижил харагдац — creator mirror)
class _IconTab extends StatelessWidget {
  final IconData icon;

  /// What a screen reader says: the same words as the tabs of my own
  /// profile.
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _IconTab(
      {required this.icon,
      required this.label,
      required this.selected,
      required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
      button: true,
      selected: selected,
      label: label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          behavior: HitTestBehavior.opaque,
          child: Container(
            // 44 px to touch (the icon and its line alone are 41).
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon,
                  size: 24,
                  color:
                      selected ? AppColors.neonCyan : AppColors.textTertiary),
              const SizedBox(height: 6),
              AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOut,
                width: 24,
                height: 3,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(2),
                  color: selected ? AppColors.neonCyan : Colors.transparent,
                  boxShadow: selected
                      ? AppColors.glowShadow(AppColors.neonCyan)
                      : null,
                ),
              ),
            ]),
          ),
        ),
      ));
}

class _Stat extends StatelessWidget {
  final String label;
  final int value;
  final bool gradient;
  const _Stat(
      {required this.label, required this.value, this.gradient = false});
  @override
  Widget build(BuildContext context) {
    final numStyle = AppTextStyles.displaySm.copyWith(fontSize: 22, height: 1);
    final numWidget = gradient
        ? ShaderMask(
            shaderCallback: (r) => AppColors.accentGradient.createShader(r),
            child: Text(_fmt(value),
                style: numStyle.copyWith(color: Colors.white)),
          )
        : Text(_fmt(value), style: numStyle);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      numWidget,
      const SizedBox(height: 6),
      Text(label,
          style: AppTextStyles.bodySm.copyWith(color: AppColors.textSecondary)),
    ]);
  }

  String _fmt(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }
}

/// Дагах / Дагасан — бүтэн өргөн pill (DS-03): "Дагах" нь primary
/// [GradientButton], "Дагасан" / "Хүсэлттэй" нь secondary [OutlineButton].
class _FollowBtn extends StatelessWidget {
  final bool isFollowing;
  final bool requested;
  final bool loading;
  final VoidCallback onTap;
  const _FollowBtn({
    required this.isFollowing,
    this.requested = false,
    required this.loading,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    if (!isFollowing && !requested) {
      return GradientButton(
        label: tr('Дагах'),
        height: 48,
        busy: loading,
        icon: const Icon(Icons.person_add_alt_1, size: 16),
        onPressed: onTap,
      );
    }
    return OutlineButton(
      label: requested ? tr('Хүсэлттэй') : tr('Дагасан'),
      height: 48,
      // Хүсэлт явж байхад товч идэвхгүй, icon-ы оронд owl — "Дагах"-ын busy
      // төлөв ба дагагчдын жагсаалтын follow товчтой ижил.
      icon: loading
          ? const OwlLoading(size: 16, compact: true)
          : Icon(isFollowing ? Icons.check : Icons.person_add_alt_1, size: 16),
      onPressed: loading ? null : onTap,
    );
  }
}
