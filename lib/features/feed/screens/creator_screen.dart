import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/widgets/authorized_media.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_text_styles.dart';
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
import '../../profile/services/people_service.dart';
import '../../profile/utils/app_links.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../../profile/widgets/profile_header.dart';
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
import '../../../core/router/zoom_page.dart';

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
  bool _followsMe = false;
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
    _followsMe = seen.followsMe;
    _followRequested = seen.requested;
    _canView = seen.canView;
    _isBlocked = seen.blocked;
    _known = seen.known;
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
            followsMe: _followsMe,
            requested: _followRequested,
            canView: _canView,
            blocked: _isBlocked,
            known: _known,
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
      _followsMe = false;
      _known = const [];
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
    _loadKnown();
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
              .eq('follower_id', widget.creatorId)
              .eq('following_id', me)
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
        _followsMe = results[1] != null;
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

  /// The people I follow who follow them too, newest first.
  List<String> _known = const [];

  Future<void> _loadKnown() async {
    final me = SupabaseService.currentUser?.id;
    if (me == null || _isMe) return;
    final epoch = _scopeEpoch;
    try {
      final people = await ref
          .read(peopleServiceProvider)
          .followedBy(widget.creatorId, me);
      if (_current(epoch)) {
        setState(() => _known = [
              for (final person in people)
                UserProfile.nameToShow(person['username'] as String?,
                    person['full_name'] as String?)
            ]);
      }
    } catch (_) {}
  }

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

  /// The ring of the picture. Without an answer it stays as it is.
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
      return Scaffold(
          backgroundColor: AppColors.bgBase,
          body: ProfileSkeleton(onBack: _goBack));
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

    final row = _profile!;
    final handle = (row['username'] as String? ?? 'User').replaceAll('@', '');
    final isMe = _isMe;
    final person = UserProfile.fromJson({
      ...row,
      'id': widget.creatorId,
      // Kept by a trigger; never less than what is on the page.
      'posts_count': math.max((row['posts_count'] as num?)?.toInt() ?? 0,
          _postsPager.items.length),
    });

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      body: ProfileScroll(name: handle, onBack: _goBack, child: RefreshIndicator(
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
              SliverToBoxAdapter(
                  child: ProfileHeader(
                profile: person,
                avatar: Semantics(
                  button: _stories != null,
                  label: _stories == null ? null : tr('Story үзэх'),
                  child: GestureDetector(
                    key: const ValueKey('creator-story'),
                    onTap: _stories == null ? null : _openStories,
                    child: AppAvatar(
                        imageUrl: person.avatarUrl,
                        initial: person.initial,
                        size: 96,
                        showRing: _stories != null),
                  ),
                ),
                onBack: _goBack,
                actions: [
                  if (!isMe && !_isBlocked)
                    GlassIconButton(
                        icon: AppIcons.share,
                        onMedia: true,
                        tooltip: tr('Хуваалцах'),
                        onTap: () => _share(handle)),
                  if (isMe)
                    GlassIconButton(
                        icon: Icons.settings_outlined,
                        onMedia: true,
                        tooltip: tr('Тохиргоо'),
                        onTap: () => context.push(AppRoutes.settings))
                  else
                    GlassIconButton(
                        icon: AppIcons.more,
                        onMedia: true,
                        tooltip: tr('Бусад'),
                        onTap: () => showUserOptionsSheet(context,
                            userId: widget.creatorId,
                            username: handle,
                            onBlocked: _onBlocked)),
                ],
                note: _known.isEmpty || _isBlocked ? null : _knownLine(),
                buttons: [
                  if (isMe) ...[
                    ProfileButton(
                        icon: Icons.edit_outlined,
                        label: tr('Профайл засах'),
                        // /auth/setup биш — router бүртгэлтэйг feed рүү
                        // шиддэг. Буцахад шинэ bio/avatar-ыг чимээгүй ачаална.
                        onPressed: () async {
                          await context.push(AppRoutes.editProfile);
                          if (mounted) _load(silent: true);
                        }),
                    ProfileButton(
                        icon: AppIcons.share,
                        label: tr('Хуваалцах'),
                        onPressed: () => _share(handle)),
                  ] else if (_isBlocked)
                    _BlockedNotice(busy: _unblocking, onUnblock: _unblock)
                  else ...[
                    if (_isFollowing || _followRequested)
                      ProfileButton(
                          icon: _isFollowing
                              ? Icons.check
                              : Icons.person_add_alt_1,
                          label:
                              _isFollowing ? tr('Дагасан') : tr('Хүсэлттэй'),
                          busy: _followLoading,
                          onPressed: _toggleFollow)
                    else
                      GradientButton(
                          label:
                              _followsMe ? tr('Буцааж дагах') : tr('Дагах'),
                          size: GradientButtonSize.sm,
                          busy: _followLoading,
                          onPressed: _toggleFollow),
                    ProfileButton(
                        icon: AppIcons.message,
                        label: tr('Мессеж##Message'),
                        onPressed: () =>
                            context.push('/dm/${widget.creatorId}')),
                  ],
                ],
                // My own are a button on my profile's tab.
                extra: _hasCollections && !isMe && !_isBlocked
                    ? ProfileButton(
                        icon: AppIcons.collection,
                        tooltip: tr('Газрын цуглуулга'),
                        onPressed: () =>
                            context.push('/collections/${widget.creatorId}'))
                    : null,
                onFollowers: () => _openFollows('followers'),
                onFollowing: () => _openFollows('following'),
              )),
              if (_canView || isMe)
                SliverToBoxAdapter(
                    child: HighlightsRow(person: person, mine: isMe)),
              SliverToBoxAdapter(
                  child: ProfileContentTabs(
                      selected: _tab,
                      saved: false,
                      onChanged: (tab) => setState(() => _tab = tab))),
              const SliverToBoxAdapter(child: SizedBox(height: 2)),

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
      )),
    );
  }

  void _share(String handle) => showShareSheet(
      context,
      ShareContent(
          url: profileLink(widget.creatorId), title: profileShareTitle(handle)),
      chatMessage: profileChatMessage(widget.creatorId));

  Future<void> _openFollows(String tab) async {
    await context.push('/follows/${widget.creatorId}?tab=$tab');
    // Жагсаалтаас буцахад тоог серверээс дахин уншина
    if (mounted) _refreshCounts();
  }

  /// "yumi_24, navch дагадаг": the people I know who follow them.
  Widget _knownLine() => InkWell(
        key: const ValueKey('creator-known'),
        borderRadius: BorderRadius.circular(AppRadii.sm),
        onTap: () => _openFollows('followers'),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
              switch (_known) {
                [final one] => tr('{0} дагадаг', [one]),
                [final one, final two] => tr('{0}, {1} дагадаг', [one, two]),
                [final one, final two, ...final more] => tr(
                    '{0}, {1} болон өөр {2} хүн дагадаг',
                    [one, two, more.length]),
                _ => '',
              },
              style: AppTextStyles.bodySm
                  .copyWith(color: AppColors.textSecondary)),
        ),
      );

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
      SliverGrid(
        delegate: SliverChildBuilderDelegate((_, i) => _tile(shown[i]),
            // Builder нь shown[i]-г уншдаг тул тоо нь ч shown-оос
            childCount: shown.length),
        // The same shapes as on my own profile.
        gridDelegate: postGrid(shape: _tab == 1 ? 9 / 16 : 3 / 4),
      ),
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
    if (pg.items.isEmpty) {
      return PostGridSkeleton(shape: pg == _reelsPager ? 9 / 16 : 3 / 4);
    }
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
      child: Builder(builder: (tile) => GestureDetector(
        onTap: () async {
          await openPostFrom(tile, id, photo: isVid ? null : url);
          // Буцахад устгасан/like өөрчлөгдсөн эсэхийг тусгана
          if (mounted) _syncTile(id);
        },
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
      )),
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
  final bool following, followsMe, requested, canView, blocked;
  final List<String> known;
  final List<Map<String, dynamic>> posts;
  final String? cursor;
  final bool hasMore;
  const _CreatorSeen(
      {required this.profile,
      required this.following,
      required this.followsMe,
      required this.requested,
      required this.canView,
      required this.blocked,
      required this.known,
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
