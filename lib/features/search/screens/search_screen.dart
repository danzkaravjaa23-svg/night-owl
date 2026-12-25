import 'dart:async';
import '../../discovery/services/discovery_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../auth/providers/auth_provider.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/services/supabase_service.dart';
// Хайлтын талбар нь DM-тэй нэг л хувилбар байхаар хуваалцсан widget
import '../../dm/widgets/search_field.dart';
import '../../feed/services/hashtags.dart';
import '../../profile/widgets/follow_button.dart';
import '../../profile/services/people_service.dart';
import '../../profile/widgets/suggested_people.dart';
import '../../../core/widgets/post_grid_thumbnail.dart';
import '../../../core/l10n/tr.dart';

class SearchScreen extends ConsumerWidget {
  /// Opens with the keyboard up: the person tapped a search field.
  final bool typing;
  const SearchScreen({super.key, this.typing = false});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ownerId = ref.watch(sessionUserIdProvider);
    return _AccountSearch(
        key: ValueKey(ownerId), ownerId: ownerId, typing: typing);
  }
}

class _AccountSearch extends ConsumerStatefulWidget {
  final String? ownerId;
  final bool typing;
  const _AccountSearch(
      {super.key, required this.ownerId, required this.typing});
  @override
  ConsumerState<_AccountSearch> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<_AccountSearch> {
  bool get _active =>
      mounted && SupabaseService.currentUser?.id == widget.ownerId;
  int _searchVersion = 0;
  bool _exploreInFlight = false;
  final _ctrl = TextEditingController();
  // Query results start at the top, independent of the scrolled recovery state.
  final _resultsScroll = ScrollController(keepScrollOffset: false);
  String _q = '';
  List<Map<String, dynamic>> _users = [];
  List<Map<String, dynamic>> _venues = [];
  List<TagCount> _tags = [];

  /// Hashtags in use now, offered before anything is typed.
  List<TagCount> _popularTags = [];
  List<Map<String, dynamic>> _explore = [];
  bool _loading = false;
  bool _searchError = false;
  bool _exploreLoading = true;
  bool _exploreError = false;
  Timer? _debounce;

  // Тренд chip-үүд — статик түгээмэл хайлтын үгс (талбарыг л бөглөнө)
  static const _trends = [
    'Караоке',
    'Клуб',
    'Lounge',
    'Live хөгжим',
    'Pub',
    'Коктейль',
    'DJ',
  ];

  String get _myId => widget.ownerId ?? '';

  /// What this account looked for last, newest first; on this phone only.
  List<String> _recent = [];
  String get _recentKey => 'search.recent.$_myId';

  Future<void> _loadRecent() async {
    final prefs = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() => _recent = prefs.getStringList(_recentKey) ?? []);
    }
  }

  /// Kept once a result of it was opened: half-typed words are not.
  void _remember() {
    final q = _q.trim();
    if (q.isEmpty) return;
    _saveRecent([q, ..._recent.where((r) => r != q)].take(8).toList());
  }

  void _saveRecent(List<String> recent) {
    setState(() => _recent = recent);
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setStringList(_recentKey, recent))
        .ignore();
  }

  @override
  void initState() {
    super.initState();
    _loadExplore();
    _loadPopularTags();
    _loadRecent();
  }

  Future<void> _loadPopularTags() async {
    if (!_active) return;
    try {
      final tags = await ref.read(hashtagServiceProvider).popular(limit: 10);
      if (_active) setState(() => _popularTags = tags);
    } catch (_) {
      // The page has enough without them.
    }
  }

  Future<void> _loadExplore() async {
    if (!_active || _exploreInFlight) return;
    _exploreInFlight = true;
    setState(() {
      _exploreLoading = _explore.isEmpty;
      _exploreError = false;
    });
    try {
      final data = await SupabaseService.client
          .from('posts')
          .select('id, media_url, likes_count')
          .order('created_at', ascending: false)
          .limit(30);
      if (_active) {
        setState(() {
          _explore = (data as List).cast<Map<String, dynamic>>();
          _exploreLoading = false;
        });
      }
    } catch (_) {
      // Чимээгүй алга болгохгүй — алдааны төлөв + дахин оролдох товч
      if (!_active) return;
      setState(() {
        _exploreLoading = false;
        _exploreError = _explore.isEmpty;
      });
    } finally {
      _exploreInFlight = false;
    }
  }

  // Товчлуур дарах бүрт query явуулахгүй — 300мс хүлээж debounce хийнэ
  void _search(String q) {
    if (!_active) return;
    final version = ++_searchVersion;
    setState(() {
      _q = q;
      _users = [];
      _venues = [];
      _tags = [];
    });
    _debounce?.cancel();
    if (q.trim().isEmpty) {
      setState(() {
        _users = [];
        _venues = [];
        _tags = [];
        _loading = false;
        _searchError = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _searchError = false;
    });
    _debounce =
        Timer(const Duration(milliseconds: 300), () => _runSearch(q, version));
  }

  // Тренд chip — талбарын текстийг л бөглөж, хэвийн хайлтын урсгалыг ажиллуулна
  void _applyTrend(String t) {
    _ctrl.text = t;
    _ctrl.selection = TextSelection.collapsed(offset: t.length);
    _search(t);
  }

  Future<void> _runSearch(String q, int version) async {
    if (!_active || version != _searchVersion) return;
    // PostgREST .or() filter-т таслал/хаалт орвол syntax эвдэрнэ — цэвэрлэнэ
    final cleaned = q.trim().replaceAll(RegExp(r'[,()%*\\]'), ' ').trim();
    final safe = cleaned.replaceAll('_', r'\_');
    if (cleaned.replaceAll('_', '').trim().isEmpty) {
      setState(() {
        _loading = false;
        _searchError = false;
      });
      return;
    }
    try {
      // "#…" looks for hashtags only.
      final onlyTags = q.trim().startsWith('#');
      final prefix = hashtagsIn('#${q.trim().replaceFirst('#', '')}');
      final tags = prefix.isEmpty
          ? const <TagCount>[]
          : await ref
              .read(hashtagServiceProvider)
              .popular(prefix: prefix.first, limit: onlyTags ? 30 : 5)
              .catchError((Object error) =>
                  onlyTags ? throw error : const <TagCount>[]);
      if (!_active || version != _searchVersion) return;
      if (onlyTags) {
        setState(() {
          _tags = tags;
          _loading = false;
          _searchError = false;
        });
        return;
      }
      final u =
          await ref.read(peopleServiceProvider).search(q, _myId, limit: 20);
      if (!_active || version != _searchVersion) return;
      final v = await DiscoveryService().catalog(query: safe);
      // Race guard — хариу ирэхэд query өөрчлөгдсөн бол хуучин үр дүнг хаяна
      if (!_active || version != _searchVersion) return;
      setState(() {
        _tags = tags;
        _users = u.where((p) => p['id'] != _myId).toList();
        _venues = v.map((row) => {...row, 'id': row['ref']}).toList();
        _loading = false;
        _searchError = false;
      });
    } catch (_) {
      if (!_active || version != _searchVersion) return;
      setState(() {
        _loading = false;
        _searchError = true;
      });
    }
  }

  // Лайкийн тоог товчилно: 1200 → 1.2k
  String _fmtLikes(int n) =>
      n >= 1000 ? '${(n / 1000).toStringAsFixed(1)}k' : '$n';

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    _resultsScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final searching = _q.trim().isNotEmpty;
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      // top: false — AppHeader (primary) status bar-ын зайг өөрөө авч, гэрэл
      // нь status bar-ын доогуур тасралтгүй үргэлжилнэ (DM жагсаалттай ижил).
      body: SafeArea(
          top: false,
          child: Column(children: [
        // ── Header — AppHeader.title: буцах + "Хайх" (DS-06).
        // Deep link-ээр шууд орж ирсэн үед pop хийх юмгүй — feed рүү буцна.
        // Гар нээлттэй үед дэд мөрийг нууж зай хэмнэнэ.
        AppHeader.title(
          title: tr('Хайх'),
          subtitle: MediaQuery.viewInsetsOf(context).bottom == 0
              ? tr('Хүн, газар, шинэ мэдрэмж')
              : null,
          atmosphere: true,
        ),

        // ── Search — апп даяарх нэгдсэн шилэн pill талбар (48) ──
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          // No keyboard on arrival: the suggestions and new posts below are
          // the page, and the keyboard covered them. Tap the field to type.
          child: SearchField(
              controller: _ctrl,
              onChanged: _search,
              autofocus: widget.typing,
              hint: tr('Хүн, газар, #hashtag хайх...')),
        ),

        // The header took the status bar; the lists below must not add it
        // again (a ListView or GridView without padding would). The Builder's
        // context is inside this SafeArea, so only the top inset changes.
        Expanded(
            child: Builder(
          builder: (context) => MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 200),
              switchInCurve: Curves.easeOut,
              child: searching
                  ? KeyedSubtree(
                      key: const ValueKey('results'), child: _results())
                  : KeyedSubtree(
                      key: const ValueKey('discover'), child: _discover()),
            ),
          ),
        )),
      ])),
    );
  }

  // Trends and content share one scroll surface, including with the keyboard open.
  Widget _discover() => RefreshIndicator(
      color: AppColors.accentText,
      backgroundColor: AppColors.bgElevated,
      // The same two requests the page opens with.
      onRefresh: () => Future.wait([_loadExplore(), _loadPopularTags()]),
      child: CustomScrollView(
          // Pulls even when the content is shorter than the page.
          physics: const AlwaysScrollableScrollPhysics(),
          // Looking through what is below puts the keyboard away.
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
        SliverToBoxAdapter(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_recent.isNotEmpty) ...[
            Row(children: [
              Expanded(child: _sectionLabel(tr('Сүүлд хайсан'))),
              TextButton(
                  onPressed: () => _saveRecent([]),
                  child: Text(tr('Цэвэрлэх'))),
              const SizedBox(width: 8),
            ]),
            for (final q in _recent)
              ListTile(
                  key: ValueKey('recent-$q'),
                  dense: true,
                  contentPadding: const EdgeInsets.only(left: 20, right: 8),
                  leading: Icon(Icons.history_rounded,
                      size: 20, color: AppColors.textSecondary),
                  title: Text(q,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodyMd),
                  trailing: IconButton(
                      tooltip: tr('Хасах'),
                      onPressed: () => _saveRecent(
                          _recent.where((r) => r != q).toList()),
                      icon: Icon(AppIcons.close,
                          size: 18, color: AppColors.textTertiary)),
                  onTap: () => _applyTrend(q)),
          ],
          _sectionLabel(tr('Санал болгох хайлт')),
          Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                for (final t in _trends)
                  _Pressable(
                      onTap: () => _applyTrend(tr(t)),
                      borderRadius: 999,
                      child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          decoration: BoxDecoration(
                              color: AppColors.bgSurface,
                              borderRadius: BorderRadius.circular(AppRadii.pill)),
                          // Галын icon — тренд мэдрэмж
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.north_east_rounded,
                                size: 16, color: AppColors.neonCyan),
                            const SizedBox(width: 6),
                            Flexible(
                                child: Text(tr(t),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyles.labelMd.copyWith(
                                        color: AppColors.textSecondary))),
                          ]))),
              ])),
          if (_popularTags.isNotEmpty) ...[
            _sectionLabel(tr('Hashtag')),
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final tag in _popularTags)
                    _Pressable(
                        key: ValueKey('popular-tag-${tag.tag}'),
                        onTap: () => _openHashtag(tag.tag),
                        borderRadius: 999,
                        child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 12),
                            decoration: BoxDecoration(
                                color: AppColors.bgSurface,
                                borderRadius:
                                    BorderRadius.circular(AppRadii.pill)),
                            child: Text('#${tag.tag}',
                                style: AppTextStyles.labelMd.copyWith(
                                    color: AppColors.textSecondary)))),
                ])),
          ],
          const SizedBox(height: 10),
          const SuggestedPeople(),
          _sectionLabel(tr('Шинэ нийтлэлүүд')),
        ])),
        _exploreGrid(),
      ]));

  void _openHashtag(String tag) =>
      context.push('/tag/${Uri.encodeComponent(tag)}');

  Widget _tagTile(TagCount tag) => ListTile(
      key: ValueKey('tag-result-${tag.tag}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 20),
      leading: CircleAvatar(
          radius: 25,
          backgroundColor: AppColors.bgSurface,
          child: Icon(Icons.tag_rounded, color: AppColors.neonCyan)),
      title: Text('#${tag.tag}', style: AppTextStyles.labelLg),
      subtitle: Text(tr('{0} пост', [tag.posts]),
          style:
              AppTextStyles.bodySm.copyWith(color: AppColors.textSecondary)),
      onTap: () {
        _remember();
        _openHashtag(tag.tag);
      });

  Widget _results() {
    // A new query owns its rows; old results cannot be tapped while loading.
    if (_loading && _users.isEmpty && _venues.isEmpty) {
      return Center(child: OwlLoading(message: tr('Илэрц хайж байна')));
    }
    if (_searchError) {
      return SingleChildScrollView(
          key: const PageStorageKey('search-error'),
          child: EmptyState(
              icon: Icons.wifi_off_rounded,
              title: tr('Хайж чадсангүй'),
              subtitle: tr('Холболтоо шалгаад дахин оролдоно уу.'),
              action: GradientButton(
                  label: tr('Дахин оролдох'),
                  size: GradientButtonSize.md,
                  fullWidth: false,
                  onPressed: () => _search(_ctrl.text))));
    }
    if (_users.isEmpty && _venues.isEmpty && _tags.isEmpty) {
      // Хоосон төлөв — апп даяарх нэгдсэн EmptyState (icon хувилбар)
      return SingleChildScrollView(
          child: EmptyState(
              icon: Icons.search_off_rounded,
              title: tr('Илэрц олдсонгүй'),
              subtitle: tr('Нэрээ шалгах эсвэл илүү богино үгээр хайж үзээрэй.'),
              action: TextButton.icon(
                onPressed: () {
                  _ctrl.clear();
                  _search('');
                },
                icon: const Icon(AppIcons.close, size: 18),
                label: Text(tr('Хайлтыг цэвэрлэх')),
              )));
    }
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 150),
      opacity: _loading ? 0.55 : 1,
      child: ListView(
          controller: _resultsScroll,
          // The keyboard covers half of the results: a drag puts it away,
          // also when the few results there are would not scroll.
          physics: const AlwaysScrollableScrollPhysics(),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
        Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 2),
            child: Text(
                tr('{0} илэрц', [_users.length + _venues.length + _tags.length]),
                style: AppTextStyles.bodySm)),
        if (_tags.isNotEmpty) ...[
          _sectionLabel(tr('Hashtag')),
          for (final tag in _tags) _tagTile(tag),
        ],
        if (_users.isNotEmpty) ...[
          _sectionLabel(tr('Хүмүүс')),
          for (final u in _users) _userTile(u),
        ],
        if (_venues.isNotEmpty) ...[
          _sectionLabel(tr('Газрууд')),
          for (final v in _venues) _venueTile(v),
        ],
        const SizedBox(height: 20),
      ]),
    );
  }

  Widget _sectionLabel(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
      child: Text(t, style: AppTextStyles.h3));

  // Мөрүүд — DM жагсаалтын мөртэй ижил хэмнэлтэй (20/12, avatar 46)
  Widget _userTile(Map<String, dynamic> u) {
    final uname = (u['username'] as String? ?? 'User').replaceAll('@', '');
    return InkWell(
      onTap: () {
        _remember();
        context.push('/creator/${u['id']}');
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        child: Row(children: [
          AppAvatar(
              imageUrl: u['avatar_url'] as String?,
              initial: uname.isNotEmpty ? uname[0].toUpperCase() : '?',
              size: 50),
          const SizedBox(width: 12),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                Row(children: [
                  Flexible(
                      child: Text('@$uname',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.labelLg.copyWith(
                              fontSize: 15,
                              color: AppColors.textPrimary,
                              fontWeight: FontWeight.w700))),
                  if (u['is_verified'] == true) ...[
                    const SizedBox(width: 4),
                    Icon(Icons.verified, color: AppColors.neonCyan, size: 14),
                  ],
                ]),
                if ((u['full_name'] as String?)?.isNotEmpty == true) ...[
                  const SizedBox(height: 2),
                  Text(u['full_name'] as String,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySm
                          .copyWith(color: AppColors.textSecondary)),
                ],
              ])),
          const SizedBox(width: 8),
          FollowButton(u['id'] as String, key: ValueKey('follow-${u['id']}')),
        ]),
      ),
    );
  }

  Widget _venueTile(Map<String, dynamic> v) => InkWell(
        onTap: () {
          _remember();
          context.push('/place/${Uri.encodeComponent(v['id'] as String)}');
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          child: Row(children: [
            // Газрын icon — зөөлөн amber glass дугуй
            Container(
                width: 50,
                height: 50,
                decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppRadii.md),
                    color: AppColors.accentStart.withValues(alpha: 0.10)),
                child: Center(
                    child: Icon(AppIcons.venue,
                        color: AppColors.neonCyan, size: 23))),
            const SizedBox(width: 12),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                  Text(v['name'] as String? ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.labelLg.copyWith(
                          fontSize: 15,
                          color: AppColors.textPrimary,
                          fontWeight: FontWeight.w700)),
                  if ((v['district'] as String?)?.isNotEmpty == true) ...[
                    const SizedBox(height: 2),
                    Text(v['district'] as String,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodySm
                            .copyWith(color: AppColors.textSecondary)),
                  ],
                ])),
            Icon(AppIcons.forward, color: AppColors.textTertiary, size: 18),
          ]),
        ),
      );

  /// A sliver of the discover page. The posts are a real grid sliver: a
  /// shrink-wrapped GridView built all thirty tiles (and started thirty
  /// downloads) the moment the page opened.
  Widget _exploreGrid() {
    if (_exploreLoading && _explore.isEmpty) {
      // Skeleton grid — bare spinner-ээс илүү зөөлөн
      return SliverToBoxAdapter(child: _SkeletonGrid());
    }
    if (_exploreError) {
      return SliverToBoxAdapter(
          child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.wifi_off_rounded, size: 44, color: AppColors.textTertiary),
        const SizedBox(height: 10),
        Text(tr('Алдаа гарлаа — дахин оролдоно уу'),
            textAlign: TextAlign.center,
            style:
                AppTextStyles.bodyMd.copyWith(color: AppColors.textSecondary)),
        const SizedBox(height: 12),
        // Нэгдсэн primary CTA — GradientButton (md)
        GradientButton(
            label: tr('Дахин оролдох'),
            size: GradientButtonSize.md,
            fullWidth: false,
            onPressed: _loadExplore),
      ])));
    }
    if (_explore.isEmpty) {
      // Хоосон төлөв — апп даяарх нэгдсэн EmptyState (icon хувилбар)
      return SliverToBoxAdapter(
          child: EmptyState(
              icon: Icons.photo_library_outlined,
              title: tr('Пост алга байна'),
              subtitle: tr('Одоохондоо нээж үзэх контент алга.')));
    }
    return SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        sliver: SliverGrid.builder(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3, crossAxisSpacing: 8, mainAxisSpacing: 8),
      itemCount: _explore.length,
      itemBuilder: (_, i) {
        final p = _explore[i];
        final url = p['media_url'] as String?;
        final isVideo = isVideoUrl(url);
        final likes = p['likes_count'] as int? ?? 0;
        return _Pressable(
          key: ValueKey('explore-post-${p['id']}'),
          label: tr('Пост нээх'),
          onTap: () => context.push('/post/${p['id']}'),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.md),
            child: Stack(fit: StackFit.expand, children: [
              if (url != null && !isVideo)
                PostGridThumbnail(
                    url: url,
                    fallback: AuthorizedImage(
                        imageUrl: url,
                        fit: BoxFit.cover,
                        memCacheWidth:
                            400, // grid thumbnail — жижиг decode, хурдан
                        fadeInDuration: const Duration(milliseconds: 150),
                        placeholder: (_, __) =>
                            Container(color: AppColors.bgSurface),
                        errorWidget: (_, __, ___) => Container(
                            color: AppColors.bgSurface,
                            child: Icon(AppIcons.imageBroken,
                                color: AppColors.textTertiary))))
              else if (isVideo && url != null)
                // Видеоны эхний кадрыг cover болгож харуулна (+ play icon)
                PostGridThumbnail(
                    url: url,
                    playIcon: true,
                    fallback: NetworkVideo(url: url, posterOnly: true))
              else
                Container(color: AppColors.bgSurface),
              // Доод scrim + лайкийн тоолуур (татсан likes_count-оо ашиглана)
              if (likes > 0)
                Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: IgnorePointer(
                        child: Container(
                            padding: const EdgeInsets.fromLTRB(8, 20, 8, 6),
                            decoration: const BoxDecoration(
                                gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                  Colors.transparent,
                                  Colors.black54
                                ])),
                            child: Row(children: [
                              const Icon(AppIcons.likeActive,
                                  size: 12, color: Colors.white),
                              const SizedBox(width: 4),
                              Text(_fmtLikes(likes),
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600)),
                            ])))),
            ]),
          ),
        );
      },
    ));
  }
}

// ─── Дарахад агшдаг + web дээр hover cursor-той tappable wrapper ───
class _Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final double borderRadius;

  /// For a child without words of its own (a picture).
  final String? label;
  const _Pressable({
    super.key,
    required this.child,
    required this.onTap,
    this.borderRadius = 14,
    this.label,
  });
  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _down = false;
  bool _focused = false;
  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: widget.label,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: widget.onTap,
            onHighlightChanged: (value) => setState(() => _down = value),
            onFocusChange: (value) => setState(() => _focused = value),
            borderRadius: BorderRadius.circular(widget.borderRadius),
            child: AnimatedScale(
                scale: _down ? .98 : 1,
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 120),
                curve: Curves.easeOut,
                // Paint above chip surfaces and media, which can cover ink.
                child: Container(
                  foregroundDecoration: _focused
                      ? BoxDecoration(
                          borderRadius:
                              BorderRadius.circular(widget.borderRadius),
                          border:
                              Border.all(color: AppColors.neonCyan, width: 2),
                        )
                      : null,
                  child: widget.child,
                )),
          ),
        ),
      );
}

// ─── Explore grid-ийн skeleton ───
class _SkeletonGrid extends StatelessWidget {
  @override
  Widget build(BuildContext context) => CustomScrollView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
              child: Padding(
                  padding: const EdgeInsets.only(bottom: 20),
                  child:
                      OwlLoading(size: 40, message: tr('Постуудыг ачаалж байна')))),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3, crossAxisSpacing: 8, mainAxisSpacing: 8),
              itemCount: 12,
              itemBuilder: (_, __) => Container(
                  decoration: BoxDecoration(
                      color: AppColors.isDarkMode
                          ? AppColors.bgElevated
                          : AppColors.bgSurface,
                      borderRadius: BorderRadius.circular(AppRadii.md))),
            ),
          ),
        ],
      );
}
