import '../../../core/widgets/content_review_notice.dart';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import '../../discovery/services/discovery_service.dart';
import '../../auth/providers/auth_provider.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/speed_pill.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/post_grid_thumbnail.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/swipe_back.dart';
import '../../../core/services/supabase_service.dart';
import '../providers/saved_provider.dart';
import '../providers/reels_provider.dart';
import '../providers/feed_provider.dart';
import '../providers/follow_refresh.dart';
import '../widgets/likers_sheet.dart';
import '../widgets/story_video.dart';
import '../widgets/tagged_text.dart';
import '../../profile/utils/app_links.dart'
    show postChatMessage, postLink, postShareTitle;
import '../../../core/share/share_sheet.dart';
import '../services/hidden_posts.dart';
import '../services/reel_taste.dart';
import '../services/saved_collections_service.dart';
import '../../profile/services/safety_controls.dart' show mutesProvider;
import '../widgets/saved_collections_widgets.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../../../models/post.dart';
import '../services/post_story_card.dart' show sharePostToStory;
import '../../../models/user_profile.dart';
import '../../../core/l10n/tr.dart';

class ReelsScreen extends ConsumerStatefulWidget {
  final String? initialReelId;
  const ReelsScreen({super.key, this.initialReelId});
  @override
  ConsumerState<ReelsScreen> createState() => _ReelsScreenState();
}

class _ReelsScreenState extends ConsumerState<ReelsScreen>
    with WidgetsBindingObserver {
  List<Map<String, dynamic>> _reels = [];
  bool _loading = true;
  String? _error;
  bool _canCreate = false;
  final Set<String> _liked = {};
  final Set<String> _liking = {};
  final Set<String> _savedIds = {};
  final Set<String> _saving = {};
  final Set<String> _followingIds = {};
  bool _forYou = true; // Танд / Дагадаг таб

  /// The video that was tapped has been on the screen. From then on it can be
  /// refused, deleted or blocked like any other.
  bool _opened = false;
  final PageController _pageCtrl = PageController();
  int _page = 0; // идэвхтэй (харагдаж буй) reel — зөвхөн энэ дуутай тоглоно
  bool _covered = false; // дээр нь өөр дэлгэц нээгдсэн үед видео зогсоно
  bool _foreground = true;
  int _loadGeneration = 0;
  int _accountGeneration = 0;
  bool _metadataFailed = false;
  final Set<String> _changedLikes = {};
  // Browser autoplay бодлого — muted эхэлж, эхний товшилтоор дуу нээгдэнэ
  final ValueNotifier<bool> _muted = ValueNotifier<bool>(true);

  /// The speed chosen in a reel's "..." menu, for every reel while this
  /// screen is open. A held press plays at 2x on top of it.
  final ValueNotifier<double> _speed = ValueNotifier<double>(1);

  String get _myId => SupabaseService.currentUser?.id ?? '';

  List<Map<String, dynamic>> get _visible => _reels;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    _checkOwner();
    _loadSaves();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pageCtrl.dispose();
    _muted.dispose();
    _speed.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) {
      setState(() => _foreground = state == AppLifecycleState.resumed);
    }
  }

  @override
  void didUpdateWidget(covariant ReelsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialReelId != widget.initialReelId) {
      _covered = false; // one was posted: the composer does not come back
      _forYou = true;
      _loading = true;
      _load();
    }
  }

  Future<void> _checkOwner() async {
    if (mounted) setState(() => _canCreate = _myId.isNotEmpty);
  }

  Future<void> _loadSaves() async {
    final account = _myId;
    try {
      final ids = await ref.read(savedPostIdsProvider.future);
      if (mounted &&
          account == _myId &&
          ref.read(sessionUserIdProvider) == account) {
        setState(() => _savedIds
          ..clear()
          ..addAll(ids));
      }
    } catch (_) {}
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    _liking.clear();
    final forYou = _forYou;
    final account = _myId;
    try {
      final hidden = await HiddenPosts.of(account);
      final watched = await ReelHistory.of(account);
      if (!mounted || generation != _loadGeneration) return;
      final tapped = widget.initialReelId;
      final selectedId =
          !forYou || (_opened && hidden.contains(tapped)) ? null : tapped;
      final list = ref.read(reelsProvider);
      final old =
          forYou && (reelsAreOld || list.hasError && !list.isLoading);
      if (old && selectedId == null) _renew();
      final taste = forYou ? ref.read(reelTasteProvider.future) : null;
      final mutes = ref
          .read(mutesProvider.future)
          .timeout(const Duration(seconds: 3), onTimeout: () => const {});
      final provider = forYou ? reelsProvider : followingReelsProvider;
      var reels =
          (await ref.read(provider.future).timeout(const Duration(seconds: 15)))
              .map((row) => Map<String, dynamic>.from(row))
              .toList();
      final opened = reels.where((r) => r['id'] == selectedId).toList();
      final muted = await mutes;
      reels.removeWhere((r) =>
          hidden.contains(r['id']) || muted[r['user_id']]?.posts == true);
      if (taste != null) {
        reels = rankReels(reels,
            me: account,
            taste: await taste,
            watched: watched,
            now: DateTime.now());
      }
      if (!mounted || generation != _loadGeneration) return;
      // The one that was tapped comes first; what is recommended follows it.
      if (opened.isNotEmpty) {
        reels
          ..removeWhere((r) => r['id'] == selectedId)
          ..insert(0, opened.first);
      } else if (selectedId != null) {
        final selected =
            await ReelsRepository(SupabaseService.client).find(selectedId);
        // Gone since it was on the screen: the others go on without it.
        if (selected == null && (!_opened || reels.isEmpty)) {
          if (mounted && generation == _loadGeneration) {
            setState(() {
              _loading = false;
              _error = tr('Энэ бичлэг устгагдсан эсвэл харах боломжгүй байна.');
            });
          }
          return;
        }
        if (selected != null) reels.insert(0, selected);
      }
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _reels = reels;
        _page = 0;
        _opened |= forYou;
        _loading = false;
        _error = null;
        _metadataFailed = false;
        _changedLikes.clear();
      });
      // A tapped one started at once, from the list it was tapped in. The next
      // time there are newer ones.
      if (old && selectedId != null) {
        _renew();
        // Asked for now, so that the next opening does not wait for it.
        unawaited(ref.read(reelTasteProvider.future));
      }
      unawaited(_hydrateMetadata(generation, account));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && generation == _loadGeneration && _pageCtrl.hasClients) {
          _pageCtrl.jumpToPage(_page);
        }
      });
    } catch (error) {
      // Сүлжээний алдааг "контент алга" гэж худал харуулахгүй
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _loading = false;
          _error = discoveryError(error);
        });
      }
    }
  }

  void _renew() {
    ref.invalidate(reelsProvider);
    ref.invalidate(reelTasteProvider);
    ref.invalidate(mutesProvider); // empty while no request has worked
  }

  Future<void> _hydrateMetadata(int generation, String account) async {
    if (account.isEmpty) return;
    bool current() =>
        mounted &&
        generation == _loadGeneration &&
        account == _myId &&
        ref.read(sessionUserIdProvider) == account;
    Future<void> hydrate(bool likes) async {
      final before = {..._followingIds};
      try {
        final rows = likes
            ? await SupabaseService.client
                .from('likes')
                .select('post_id')
                .eq('user_id', account)
                .inFilter(
                    'post_id', _reels.map((r) => r['id'] as String).toList())
                .timeout(const Duration(seconds: 10))
            : await SupabaseService.client
                .from('follows')
                .select('following_id')
                .eq('follower_id', account)
                .timeout(const Duration(seconds: 10));
        if (!current()) return;
        setState(() {
          if (likes) {
            final changed = {
              for (final id in _changedLikes) id: _liked.contains(id)
            };
            _liked
              ..clear()
              ..addAll(rows.map((r) => r['post_id'] as String));
            for (final entry in changed.entries) {
              entry.value ? _liked.add(entry.key) : _liked.remove(entry.key);
            }
          } else {
            final tapped = _followingIds.difference(before); // meanwhile
            _followingIds
              ..clear()
              ..addAll(rows.map((r) => r['following_id'] as String))
              ..addAll(tapped);
          }
        });
      } catch (_) {
        if (current()) setState(() => _metadataFailed = true);
      }
    }

    await Future.wait([hydrate(false), if (_reels.isNotEmpty) hydrate(true)]);
  }

  void _retryMetadata() {
    setState(() => _metadataFailed = false);
    unawaited(_hydrateMetadata(_loadGeneration, _myId));
  }

  void _retry() {
    setState(() {
      _loading = true;
      _error = null;
    });
    _forYou ? _renew() : ref.invalidate(followingReelsProvider);
    _load();
  }

  void _switchTab(bool forYou) {
    if (_forYou == forYou) return;
    setState(() {
      _forYou = forYou;
      _page = 0;
      _loading = true;
      _error = null;
    });
    // Recheck accepted follows before the server applies its video limit.
    if (!forYou) ref.invalidate(followingReelsProvider);
    _load();
  }

  // Дээр нь дэлгэц нээхдээ идэвхтэй видеог зогсооно (дуу нь цааш явахгүй)
  Future<void> _pushCovered(String route) async {
    final posts = ref.read(postsVersionProvider);
    setState(() => _covered = true);
    try {
      await context.push(route);
      if (!mounted) return;
      // A video was deleted or posted there; or perhaps somebody was followed,
      // and the button on the reel has to know.
      posts == ref.read(postsVersionProvider) ? _retryMetadata() : _retry();
    } finally {
      if (mounted) setState(() => _covered = false);
    }
  }

  Future<void> _toggleLike(Map<String, dynamic> reel) async {
    final id = reel['id'] as String;
    final user = _myId;
    final accountGeneration = _accountGeneration;
    final generation = _loadGeneration;
    bool current() =>
        mounted &&
        accountGeneration == _accountGeneration &&
        generation == _loadGeneration &&
        user == _myId &&
        ref.read(sessionUserIdProvider) == user;
    if (user.isEmpty || !current() || !_liking.add(id)) return;
    // The same tick as a like in the feed.
    HapticFeedback.lightImpact();
    _changedLikes.add(id);
    final wasLiked = _liked.contains(id);
    setState(() {
      if (wasLiked) {
        _liked.remove(id);
        reel['likes_count'] = (reel['likes_count'] as int? ?? 1) - 1;
      } else {
        _liked.add(id);
        reel['likes_count'] = (reel['likes_count'] as int? ?? 0) + 1;
      }
    });
    try {
      if (wasLiked) {
        await SupabaseService.client
            .from('likes')
            .delete()
            .eq('user_id', user)
            .eq('post_id', id);
      } else {
        await SupabaseService.client
            .from('likes')
            .insert({'user_id': user, 'post_id': id});
      }
      if (current()) {
        for (final provider in [feedProvider, followingFeedProvider]) {
          if (ref.exists(provider)) {
            ref
                .read(provider.notifier)
                .syncLikeState(id, !wasLiked, reel['likes_count'] as int? ?? 0);
          }
        }
      }
    } catch (_) {
      // Алдаа гарвал optimistic төлөвийг буцаана
      if (current()) {
        setState(() {
          if (wasLiked) {
            _liked.add(id);
            reel['likes_count'] = (reel['likes_count'] as int? ?? 0) + 1;
          } else {
            _liked.remove(id);
            reel['likes_count'] = (reel['likes_count'] as int? ?? 1) - 1;
          }
        });
      }
    } finally {
      if (current()) _liking.remove(id);
    }
  }

  /// Who liked this reel (a long press on the heart or its count). The video
  /// waits behind the sheet.
  Future<void> _openLikers(String id) async {
    if (_covered) return;
    setState(() => _covered = true);
    String? person;
    try {
      person = await showLikersSheet(context, LikeTarget.post, id, dark: true);
    } finally {
      if (mounted) setState(() => _covered = false);
    }
    if (person != null && mounted) await _pushCovered('/creator/$person');
  }

  Future<void> _openCollections(String id) async {
    if (_myId.isEmpty || _covered) return;
    HapticFeedback.mediumImpact();
    setState(() => _covered = true);
    try {
      await showSaveToCollectionSheet(context, postId: id);
    } finally {
      if (mounted) setState(() => _covered = false);
    }
  }

  Future<void> _toggleSave(String id) async {
    final account = _myId;
    if (account.isEmpty ||
        ref.read(sessionUserIdProvider) != account ||
        !_saving.add(id)) {
      return;
    }
    var wrote = false;
    try {
      if (ref.read(savedPostIdsProvider).hasError) {
        ref.invalidate(savedPostIdsProvider);
      }
      final saves = await ref.read(savedPostIdsProvider.future);
      if (!mounted ||
          account != _myId ||
          ref.read(sessionUserIdProvider) != account) {
        return;
      }
      final was = saves.contains(id);
      HapticFeedback.lightImpact();
      setState(() {
        was ? _savedIds.remove(id) : _savedIds.add(id);
      });
      final error = await SavedService.toggle(id, was);
      if (!mounted ||
          account != _myId ||
          ref.read(sessionUserIdProvider) != account) {
        return;
      }
      if (error != null) {
        setState(() {
          was ? _savedIds.add(id) : _savedIds.remove(id);
        });
        // dangerFill дээр цагаан текст (Day-ийн SnackBar текст бараан тул).
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(error, style: const TextStyle(color: Colors.white)),
            backgroundColor: AppColors.dangerFill));
        return;
      }
      wrote = true;
      if (was) ref.invalidate(savedCollectionsProvider);
      ref.invalidate(savedPostIdsProvider);
      final refreshed = await ref.read(savedPostIdsProvider.future);
      if (!mounted ||
          account != _myId ||
          ref.read(sessionUserIdProvider) != account) {
        return;
      }
      setState(() {
        refreshed.contains(id) ? _savedIds.add(id) : _savedIds.remove(id);
      });
      if (!was && refreshed.contains(id)) {
        showSavedSnack(context, ref, id, floating: true, onAdd: () {
          if (mounted) _openCollections(id);
        });
      }
    } catch (_) {
      if (mounted &&
          account == _myId &&
          ref.read(sessionUserIdProvider) == account) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(wrote ? savedPostRefreshError : savedPostReadError,
                style: const TextStyle(color: Colors.white)),
            backgroundColor: AppColors.dangerFill));
      }
    } finally {
      _saving.remove(id);
    }
  }

  Future<void> _follow(String userId) async {
    if (_myId.isEmpty || userId == _myId || _followingIds.contains(userId)) {
      return;
    }
    HapticFeedback.lightImpact();
    setState(() => _followingIds.add(userId));
    try {
      final result = await DiscoveryService().follow(userId, true);
      if (mounted && result != 'following') {
        setState(() => _followingIds.remove(userId));
        // A private account: the button going back to "Дагах" without a
        // word looked like the tap had been lost.
        if (result == 'requested') {
          ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(tr('Дагах хүсэлт илгээлээ'))));
        }
      }
      if (mounted) {
        refreshAfterFollow(ref.invalidate);
        // It threw away the list of "Дагадаг" that was on its way.
        if (!_forYou && _loading) _load();
      }
    } catch (_) {
      if (mounted) {
        setState(() => _followingIds.remove(userId));
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text(tr('Дагаж чадсангүй'), style: const TextStyle(color: Colors.white)),
            backgroundColor: AppColors.dangerFill));
      }
    }
  }

  void _mark(String me, Map<String, dynamic> reel, ReelMark mark) {
    if (me.isEmpty || reel['user_id'] == me) return;
    unawaited(ReelHistory.add(
        me, reel['id'] as String, reel['user_id'] as String, mark));
  }

  /// "Сонирхолгүй": the video goes at once, and its author's others come
  /// later than the rest.
  void _refuse(Map<String, dynamic> reel) {
    final me = _myId;
    final id = reel['id'] as String;
    final at = _reels.indexWhere((r) => r['id'] == id);
    if (me.isEmpty || at < 0) return;
    unawaited(HiddenPosts.set(me, id, hidden: true));
    _mark(me, reel, ReelMark.refused);
    _show([..._reels]..removeAt(at), at);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar() // its button is for the one before
      ..showSnackBar(SnackBar(
          content: Text(tr('Бичлэгийг нуулаа')),
          persist: MediaQuery.accessibleNavigationOf(context),
          action: SnackBarAction(
              label: tr('Буцаах'),
              onPressed: () {
                unawaited(HiddenPosts.set(me, id, hidden: false));
                unawaited(ReelHistory.remove(me, id));
                if (mounted &&
                    me == _myId &&
                    !_reels.any((r) => r['id'] == id)) {
                  final back = math.min(at, _reels.length);
                  _show([..._reels]..insert(back, reel), back);
                }
              })));
  }

  void _show(List<Map<String, dynamic>> reels, int page) {
    setState(() {
      _reels = reels;
      _page = reels.isEmpty ? 0 : page.clamp(0, reels.length - 1);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _pageCtrl.hasClients && _reels.isNotEmpty) {
        _pageCtrl.jumpToPage(_page);
      }
    });
  }

  // Хуваалцах цонх: Messenger, Facebook, Instagram, Telegram г.м. руу шууд.
  // Цонх нээлттэй үед бичлэг зогсоно (_covered), _moreSheet-ийн адил.
  Future<void> _shareReel(Map<String, dynamic> reel) async {
    final prof = reel['profiles'] as Map?;
    setState(() => _covered = true);
    try {
      await showShareSheet(
          context,
          ShareContent(
              url: postLink('${reel['id']}'),
              title: postShareTitle(prof?['username'] as String?, video: true)),
          chatMessage: postChatMessage('${reel['id']}'));
      _mark(_myId, reel, ReelMark.shared);
    } finally {
      if (mounted) setState(() => _covered = false);
    }
  }

  Future<void> _copyReelLink(Map<String, dynamic> reel) async {
    final link = postLink('${reel['id']}');
    var copied = true;
    try {
      await Clipboard.setData(ClipboardData(text: link));
    } catch (_) {
      copied = false;
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(copied ? shareCopiedText : shareCopyFailedText(link)),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2)));
    }
  }

  // Sheet/диалог нь энгийн UI гадаргуу — theme-ийг дагана
  // (зөвхөн reels канвас өөрөө үргэлж харанхуй, *Dark const-ууд)
  Future<void> _moreSheet(Map<String, dynamic> reel) async {
    setState(() => _covered = true);
    try {
      // showAppSheet: root navigator дээр нээгдэж dock-ийг бүрхэнэ; дэвсгэр,
      // булан, бариулыг theme өгнө. Sheet-ийг зөвхөн өөрийнх нь context (s)-ээр
      // хаана — хуудасны context-оор pop хийвэл reels хуудас өөрөө хаагдана.
      final action = await showAppSheet<String>(
        context: context,
        builder: (s) => SafeArea(
                // Бариулыг theme (showDragHandle) зурна — энд дахин зурахгүй.
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              // Watch faster: the choice holds for the following reels too.
              ValueListenableBuilder<double>(
                  valueListenable: _speed,
                  builder: (_, speed, __) => Padding(
                      key: const ValueKey('reel-speed'),
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: Row(children: [
                        Icon(Icons.speed_rounded,
                            color: AppColors.textSecondary),
                        const SizedBox(width: 16),
                        Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                              Text(tr('Хурд'),
                                  style: AppTextStyles.bodyMd
                                      .copyWith(color: AppColors.textPrimary)),
                              Text(tr('Дарж барихад 2x'),
                                  style: AppTextStyles.bodyXs.copyWith(
                                      color: AppColors.textSecondary)),
                            ])),
                        for (final option in const [1.0, 1.5, 2.0])
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: ChoiceChip(
                                key: ValueKey('reel-speed-$option'),
                                label: Text(option == 1.5
                                    ? '1.5x'
                                    : '${option.round()}x'),
                                selected: speed == option,
                                showCheckmark: false,
                                visualDensity: VisualDensity.compact,
                                onSelected: (_) => _speed.value = option),
                          ),
                      ]))),
              ListTile(
                  key: const ValueKey('reel-share-to-story'),
                  leading: Icon(Icons.add_circle_outline_rounded,
                      color: AppColors.textSecondary),
                  title: Text(tr('Story-доо нэмэх'),
                      style: AppTextStyles.bodyMd
                          .copyWith(color: AppColors.textPrimary)),
                  onTap: () => Navigator.pop(s, 'story')),
              ListTile(
                  leading: Icon(AppIcons.link, color: AppColors.textSecondary),
                  title: Text(tr('Холбоос хуулах'),
                      style: AppTextStyles.bodyMd
                          .copyWith(color: AppColors.textPrimary)),
                  onTap: () {
                    Navigator.of(s).pop();
                    _copyReelLink(reel);
                  }),
              // My own: nothing to report, but it can be deleted.
              if (reel['user_id'] == _myId)
                ListTile(
                    key: const ValueKey('reel-delete'),
                    leading:
                        Icon(Icons.delete_outline, color: AppColors.danger),
                    title: Text(tr('Устгах'),
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.danger)),
                    onTap: () => Navigator.of(s).pop('delete'))
              else ...[
                ListTile(
                    key: const ValueKey('reel-refuse'),
                    leading: Icon(Icons.not_interested_rounded,
                        color: AppColors.textSecondary),
                    title: Text(tr('Сонирхолгүй'),
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.textPrimary)),
                    subtitle: Text(tr('Ийм бичлэгийг цөөн санал болгоно'),
                        style: AppTextStyles.bodyXs
                            .copyWith(color: AppColors.textSecondary)),
                    onTap: () => Navigator.of(s).pop('refuse')),
                ListTile(
                    leading: Icon(Icons.flag_outlined, color: AppColors.danger),
                    title: Text(tr('Мэдэгдэх'),
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.danger)),
                    onTap: () => Navigator.of(s).pop('report')),
              ],
              const SizedBox(height: 8),
            ])),
      );
      if (action == 'delete' && mounted) await _deleteReel(reel);
      if (action == 'refuse' && mounted) _refuse(reel);
      if (action == 'report' && mounted) {
        final profile = reel['profiles'];
        await showReportSheet(context,
            targetType: 'post',
            targetId: reel['id'] as String,
            authorId: reel['user_id'] as String?,
            authorName: profile is Map ? profile['username'] as String? : null);
      }
      if (action == 'story' && mounted) {
        // The reel stays paused while its story is being made.
        final profile = reel['profiles'];
        await sharePostToStory(
            context,
            ref,
            Post.fromJson({
              ...reel,
              'profiles': <String, dynamic>{
                if (profile is Map) ...profile.cast<String, dynamic>(),
                'id': reel['user_id'],
              },
            }));
      }
    } finally {
      if (mounted) setState(() => _covered = false);
    }
  }

  Future<void> _deleteReel(Map<String, dynamic> reel) async {
    final id = reel['id'] as String;
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: AppColors.bgElevated,
        title: Text(tr('Бичлэг устгах уу?')),
        content: Text(tr('Энэ live/reel бичлэгийг бүрмөсөн устгана.'),
            style:
                AppTextStyles.bodySm.copyWith(color: AppColors.textSecondary)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text(tr('Болих'),
                  style: AppTextStyles.bodyMd
                      .copyWith(color: AppColors.textSecondary))),
          // Устгах баталгаажуулалт — dangerFill дээр цагаан (DS-03)
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              style: FilledButton.styleFrom(
                  backgroundColor: AppColors.dangerFill,
                  foregroundColor: Colors.white),
              child: Text(tr('Устгах'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      final deleted = await SupabaseService.client
          .from('posts')
          .delete()
          .eq('id', id)
          .eq('user_id', _myId)
          .select('id');
      if (!deleted.any((row) => row['id'] == id)) {
        throw StateError('The video was not deleted');
      }
      // A create-return refresh may still hold a snapshot containing this ID.
      // Its late response must not replace the confirmed local deletion.
      _loadGeneration++;
      container.invalidate(reelsProvider);
      container.invalidate(followingReelsProvider);
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
        });
        _show([..._reels]..removeWhere((r) => r['id'] == id), _page);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(tr('Бичлэг устгагдлаа'))));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content:
                Text(tr('Устгаж чадсангүй'), style: const TextStyle(color: Colors.white)),
            backgroundColor: AppColors.dangerFill));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(savedPostIdsProvider, (_, next) {
      if (next.isLoading ||
          next.hasError ||
          !next.hasValue ||
          ref.read(sessionUserIdProvider) != _myId) {
        return;
      }
      setState(() {
        final pending = {for (final id in _saving) id: _savedIds.contains(id)};
        _savedIds
          ..clear()
          ..addAll(next.value!);
        for (final entry in pending.entries) {
          entry.value ? _savedIds.add(entry.key) : _savedIds.remove(entry.key);
        }
      });
    });
    ref.listen(sessionUserIdProvider, (_, __) {
      setState(() {
        _reels = [];
        _accountGeneration++;
        _liked.clear();
        _liking.clear();
        _saving.clear();
        _changedLikes.clear();
        _metadataFailed = false;
        _savedIds.clear();
        _followingIds.clear();
        _loading = true;
        _error = null;
        _canCreate = _myId.isNotEmpty;
      });
      _load();
      _loadSaves();
    });
    // Somebody was blocked, from the report window or on a page on top.
    ref.listen(socialVersionProvider, (_, __) => _retry());
    final visible = _visible;
    final me = _myId;
    final canPlay = _foreground &&
        !_covered &&
        TickerMode.of(context) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    final showState = !_loading && (_error != null || visible.isEmpty);
    final page = Scaffold(
      backgroundColor: Colors.black,
      body: showState
          ? Column(children: [
              _topControls(),
              Expanded(child: _error != null ? _errorView() : _empty(context)),
            ])
          : Stack(children: [
              if (_loading)
                const _ReelsSkeleton()
              else
                PageView.builder(
                  controller: _pageCtrl,
                  scrollDirection: Axis.vertical,
                  itemCount: visible.length,
                  onPageChanged: (i) => setState(() => _page = i),
                  itemBuilder: (_, i) {
                    final reel = visible[i];
                    final id = reel['id'] as String;
                    final uid = reel['user_id'] as String;
                    return _ReelPage(
                      key: ValueKey('reel-$id'),
                      reel: reel,
                      active: i == _page && canPlay,
                      muted: _muted,
                      speed: _speed,
                      liked: _liked.contains(id),
                      saved: _savedIds.contains(id),
                      following: uid == _myId || _followingIds.contains(uid),
                      isOwn: uid == _myId,
                      onWatched: (mark) => _mark(me, reel, mark),
                      onLike: () => _toggleLike(reel),
                      onLikers: () => _openLikers(id),
                      onSave: () => _toggleSave(id),
                      onSaveLongPress: () => _openCollections(id),
                      onShare: () => _shareReel(reel),
                      onMore: () => _moreSheet(reel),
                      onFollow: () => _follow(uid),
                      onNavigate: _pushCovered,
                    );
                  },
                ),
              _topControls(),
            ]),
    );
    // Opened from the feed or a profile: a swipe to the right anywhere on
    // the video goes back (the screen edge alone was too easy to miss).
    final back = SwipeBack(
        key: const ValueKey('reels-swipe-back'),
        enabled: context.canPop(),
        onBack: () => context.pop(),
        child: page);
    if (kIsWeb) return back;
    // Үргэлж харанхуй канвас — light горимд ч системийн дүрс цайвар
    return AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light.copyWith(
            statusBarColor: Colors.transparent,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarContrastEnforced: false),
        child: back);
  }

  // The controls participate in layout on state screens; on video they overlay
  // the canvas. Their height may grow freely with accessibility text size.
  Widget _topControls() => SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: LayoutBuilder(builder: (context, constraints) {
          final compact =
              constraints.maxWidth < (_metadataFailed ? 440 : 340) ||
                  MediaQuery.textScalerOf(context).scale(15) > 18;
          // Апп-ын нэгдсэн шилэн товч (DS-06), видео дээр тул onMedia.
          // Tooltip нь дэлгэц уншигчийн нэр болно.
          final leading = context.canPop()
              ? GlassIconButton(
                  icon: AppIcons.back,
                  iconSize: 24,
                  onMedia: true,
                  tooltip: tr('Буцах'),
                  onTap: () => AppHeader.goBack(context))
              : _canCreate
                  ? GlassIconButton(
                      icon: AppIcons.add,
                      onMedia: true,
                      tooltip: tr('Бичлэг нэмэх'),
                      onTap: () => _pushCovered('/reels/create'))
                  : const SizedBox(width: 44, height: 44);
          final tabs = _SegmentedTabs(forYou: _forYou, onChanged: _switchTab);
          // Discs 8 px apart like AppHeader: 2 + 4 + 2 (each 40 px disc
          // sits in a 44 px target).
          final actions = [
            if (_metadataFailed) ...[
              GlassIconButton(
                icon: Icons.sync_problem,
                onMedia: true,
                tooltip: tr('Үйлдлүүдийг дахин ачаалах'),
                onTap: _retryMetadata,
              ),
              const SizedBox(width: AppSpacing.x1),
            ],
            ValueListenableBuilder<bool>(
                valueListenable: _muted,
                builder: (_, muted, __) => GlassIconButton(
                    icon: muted
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    onMedia: true,
                    tooltip: muted ? tr('Дуу асаах') : tr('Дуу хаах'),
                    onTap: () => _muted.value = !muted)),
            const SizedBox(width: AppSpacing.x1),
            GlassIconButton(
                icon: AppIcons.search,
                onMedia: true,
                tooltip: tr('Хайх'),
                onTap: () => _pushCovered('/search')),
          ];
          if (compact) {
            return Column(mainAxisSize: MainAxisSize.min, children: [
              Row(children: [leading, const Spacer(), ...actions]),
              const SizedBox(height: 4),
              tabs,
            ]);
          }
          return Row(children: [leading, Expanded(child: tabs), ...actions]);
        }),
      ));

  Widget _stateContent(List<Widget> children) => SafeArea(
        top: false,
        child: LayoutBuilder(builder: (context, constraints) {
          const padding = EdgeInsets.fromLTRB(24, 24, 24, 32);
          return SingleChildScrollView(
            padding: padding,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  minHeight: (constraints.maxHeight - padding.vertical)
                      .clamp(0, double.infinity)),
              child: Center(
                  child: Column(
                      mainAxisSize: MainAxisSize.min, children: children)),
            ),
          );
        }),
      );

  Widget _errorView() => _stateContent([
        const Icon(Icons.wifi_off_rounded, color: Colors.white38, size: 64),
        const SizedBox(height: 16),
        Text(tr('Ачаалж чадсангүй'),
            textAlign: TextAlign.center,
            style: AppTextStyles.h2.copyWith(color: Colors.white)),
        const SizedBox(height: 8),
        Text(_error ?? '',
            textAlign: TextAlign.center,
            style: AppTextStyles.bodyMd.copyWith(color: Colors.white70)),
        const SizedBox(height: 20),
        GradientButton(
            label: tr('Дахин оролдох'), fullWidth: false, onPressed: _retry),
      ]);

  Widget _empty(BuildContext context) {
    final followingEmpty = !_forYou;
    return _stateContent([
      Icon(followingEmpty ? Icons.person_search_outlined : AppIcons.shortVideo,
          color: Colors.white38, size: 72),
      const SizedBox(height: 16),
      Text(tr('Контент алга байна'),
          textAlign: TextAlign.center,
          style: AppTextStyles.h2.copyWith(color: Colors.white)),
      const SizedBox(height: 8),
      Text(
          followingEmpty
              ? tr('Дагасан хүмүүс бичлэг оруулаагүй байна')
              : _canCreate
                  ? tr('Эхний бичлэгээ хуваалцаарай!')
                  : tr('Нэвтэрч бичлэгээ хуваалцаарай'),
          textAlign: TextAlign.center,
          style: AppTextStyles.bodyMd.copyWith(color: Colors.white70)),
      if (_canCreate && !followingEmpty) ...[
        const SizedBox(height: 20),
        GradientButton(
            label: tr('Бичлэг нэмэх'),
            fullWidth: false,
            onPressed: () => _pushCovered('/reels/create')),
      ],
      const SizedBox(height: 14),
      TextButton(
          onPressed: _retry,
          style: TextButton.styleFrom(
              foregroundColor: AppColors.neonCyanDark,
              minimumSize: const Size(0, 48)),
          child: Text(tr('Дахин ачаалах'))),
    ]);
  }
}

// Дарахад жижигрэх + hover курсор — веб мэдрэмж
class _Pressable extends StatelessWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticLabel;
  final bool? toggled;
  const _Pressable(
      {required this.child,
      this.onTap,
      this.onLongPress,
      this.semanticLabel,
      this.toggled});

  @override
  Widget build(BuildContext context) => Semantics(
      container: true,
      label: semanticLabel,
      toggled: toggled,
      // Without this an iPhone reads a switch as "dimmed".
      enabled: toggled == null ? null : true,
      child: TextButton(
        onPressed: onTap,
        onLongPress: onLongPress,
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
          padding: const WidgetStatePropertyAll(EdgeInsets.zero),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: WidgetStatePropertyAll(RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadii.sm))),
          overlayColor: WidgetStateProperty.resolveWith((states) =>
              states.contains(WidgetState.focused)
                  ? Colors.white30
                  : Colors.white12),
        ),
        child: ExcludeSemantics(excluding: semanticLabel != null, child: child),
      ));
}

/// Text tabs retain their underline and wrap at accessibility text sizes.
class _SegmentedTabs extends StatelessWidget {
  final bool forYou;
  final ValueChanged<bool> onChanged;
  const _SegmentedTabs({required this.forYou, required this.onChanged});

  @override
  Widget build(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          _tab(context, tr('Дагадаг'), !forYou, () => onChanged(false)),
          const SizedBox(width: 8),
          _tab(context, tr('Танд'), forYou, () => onChanged(true)),
        ],
      );

  Widget _tab(BuildContext context, String label, bool active,
          VoidCallback onTap) =>
      Flexible(
          child: MergeSemantics(
              child: Semantics(
        selected: active,
        child: TextButton(
          onPressed: onTap,
          style: TextButton.styleFrom(
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              foregroundColor: Colors.white),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AnimatedDefaultTextStyle(
              duration: AppMotion.duration(
                  context, const Duration(milliseconds: 180)),
              style: Theme.of(context).textTheme.titleSmall!.copyWith(
                  color: active ? Colors.white : Colors.white70,
                  fontSize: 15,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                  letterSpacing: -0.1,
                  shadows: const [
                    Shadow(color: Colors.black54, blurRadius: 6)
                  ]),
              child: Text(label, textAlign: TextAlign.center),
            ),
            const SizedBox(height: 5),
            AnimatedContainer(
              duration: AppMotion.duration(
                  context, const Duration(milliseconds: 180)),
              curve: Curves.easeOut,
              width: active ? 22 : 0,
              height: 3,
              decoration: BoxDecoration(
                  gradient: active ? AppColors.accentGradient : null,
                  borderRadius: BorderRadius.circular(2)),
            ),
          ]),
        ),
      )));
}

class _ReelPage extends StatefulWidget {
  final Map<String, dynamic> reel;
  final bool active;
  final ValueNotifier<bool> muted;

  /// The chosen speed (1, 1.5 or 2); a held press plays this reel at 2x.
  final ValueNotifier<double>? speed;
  final bool liked;
  final bool saved;
  final bool following;
  final bool isOwn;
  final VoidCallback onLike;
  final VoidCallback onLikers;
  final VoidCallback onSave;
  final VoidCallback? onSaveLongPress;
  final VoidCallback onShare;
  final VoidCallback onMore;
  final VoidCallback onFollow;
  final Future<void> Function(String route) onNavigate;

  /// How it was watched, once it is left.
  final ValueChanged<ReelMark> onWatched;
  const _ReelPage({
    super.key,
    required this.reel,
    this.active = true,
    required this.muted,
    this.speed,
    required this.liked,
    required this.saved,
    required this.following,
    required this.onLike,
    required this.onLikers,
    required this.onSave,
    this.onSaveLongPress,
    required this.onShare,
    required this.onMore,
    required this.onFollow,
    required this.onNavigate,
    required this.onWatched,
    this.isOwn = false,
  });

  @override
  State<_ReelPage> createState() => _ReelPageState();
}

class _ReelPageState extends State<_ReelPage>
    with SingleTickerProviderStateMixin {
  // Spinning music disc
  late final AnimationController _spin;
  // Видеоны бодит тоглуулах явц (0..1) — доод progress bar
  final ValueNotifier<double> _progress = ValueNotifier<double>(0);
  final ValueNotifier<double?> _seek = ValueNotifier<double?>(null);
  // Товшилтоор түр зогсоох
  final ValueNotifier<bool> _paused = ValueNotifier<bool>(false);
  IconData? _flashIcon;
  Timer? _flashTimer;

  /// What the player plays at: 2 while held, else the chosen speed.
  final ValueNotifier<double> _playSpeed = ValueNotifier<double>(1);
  bool _holding = false;

  double? _shape; // of the video, as it is drawn

  // How it is watched: since it began to play, and as far as it came.
  final _since = Stopwatch();
  double _furthest = 0;

  void _measure() {
    if (!widget.active || _progress.value <= 0) return;
    _since.start();
    _furthest = math.max(_furthest, _progress.value);
  }

  void _left() {
    if (!_since.isRunning) return; // it never began to play
    widget.onWatched(_furthest >= .9
        ? ReelMark.through
        : _since.elapsed.inSeconds < 3
            ? ReelMark.skipped
            : ReelMark.part);
  }

  void _learn(Size size) {
    final url = widget.reel['media_url'] as String;
    learnShape(url, size);
    if (mounted && photoShapes[url] != _shape) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _spin = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 7),
    );
    _paused.addListener(_syncSpin);
    _progress.addListener(_measure);
    widget.speed?.addListener(_syncSpeed);
    _syncSpeed();
  }

  void _syncSpeed() =>
      _playSpeed.value = _holding ? 2.0 : (widget.speed?.value ?? 1.0);

  /// Instagram: hold a reel to watch it at 2x; let go for the usual speed.
  void _hold(bool on) {
    if (_holding == on) return;
    if (on) {
      HapticFeedback.selectionClick();
      if (_paused.value) _paused.value = false;
    }
    setState(() => _holding = on);
    _syncSpeed();
  }

  void _syncSpin() {
    if (widget.active &&
        !_paused.value &&
        TickerMode.of(context) &&
        !AppMotion.reduced(context)) {
      if (!_spin.isAnimating) _spin.repeat();
    } else {
      _spin.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncSpin();
  }

  @override
  void didUpdateWidget(covariant _ReelPage old) {
    super.didUpdateWidget(old);
    if (!identical(old.speed, widget.speed)) {
      old.speed?.removeListener(_syncSpeed);
      widget.speed?.addListener(_syncSpeed);
      _syncSpeed();
    }
    if (!widget.active && _holding) {
      _holding = false;
      _syncSpeed();
    }
    // Дахин идэвхжихэд pause төлөвийг цэвэрлэнэ
    if (widget.active && !old.active) _paused.value = false;
    if (!widget.active && old.active) _left();
    _syncSpin();
  }

  @override
  void dispose() {
    if (widget.active) _left();
    _paused.removeListener(_syncSpin);
    widget.speed?.removeListener(_syncSpeed);
    _playSpeed.dispose();
    _spin.dispose();
    _progress.dispose();
    _seek.dispose();
    _paused.dispose();
    _flashTimer?.cancel();
    super.dispose();
  }

  // Товшилт: эхлээд дуу нээнэ, дараа нь pause/play toggle
  void _tapVideo() {
    if (widget.muted.value) {
      widget.muted.value = false;
      _flash(Icons.volume_up_rounded);
    } else {
      _paused.value = !_paused.value;
      _flash(_paused.value ? Icons.pause_rounded : Icons.play_arrow_rounded);
    }
  }

  void _flash(IconData ic) {
    _flashTimer?.cancel();
    setState(() => _flashIcon = ic);
    _flashTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _flashIcon = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final reel = widget.reel;
    final liked = widget.liked;
    final prof = reel['profiles'] as Map?;
    final username = UserProfile.nameToShow(
        prof?['username'] as String? ?? 'User', prof?['full_name'] as String?);
    final avatarUrl = prof?['avatar_url'] as String?;
    final caption = reel['caption'] as String? ?? '';
    final likes = reel['likes_count'] as int? ?? 0;
    final comments = reel['comments_count'] as int? ?? 0;
    final initial = username.isNotEmpty ? username[0].toUpperCase() : '?';
    final userId = reel['user_id'];
    // Words and buttons stay above the dock. The shell gives its height as the
    // bottom padding.
    final dock = MediaQuery.of(context).padding.bottom;
    _shape = photoShapes[reel['media_url']];

    return Stack(fit: StackFit.expand, children: [
      // Видео (autoplay loop) — идэвхтэй reel л тоглоно, явцыг _progress руу
      GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _tapVideo,
          onLongPressStart: (_) => _hold(true),
          onLongPressEnd: (_) => _hold(false),
          onLongPressCancel: () => _hold(false),
          // Every video is shown whole, whatever its shape: above the dock when
          // it fits there as wide as the screen; a tall one on a short phone
          // goes on under the dock rather than get smaller.
          child: LayoutBuilder(
              builder: (_, page) => Align(
                  alignment: Alignment.topCenter,
                  child: StoryVideoView(
                      url: reel['media_url'] as String,
                      height: math.max(
                          page.maxHeight - dock,
                          math.min(page.maxHeight,
                              page.maxWidth / (_shape ?? 9 / 16))),
                      loop: true,
                      active: widget.active,
                      paused: _paused,
                      muted: widget.muted,
                      progress: _progress,
                      seek: _seek,
                      speed: _playSpeed,
                      // The still picture made when the reel was posted, until
                      // the video itself can play: not a black screen.
                      placeholder: PostGridThumbnail(
                          url: reel['media_url'] as String,
                          fit: BoxFit.contain,
                          onSize: _learn,
                          fallback: const SizedBox.shrink()))))),

      // Дээд + доод скрим — олон зогсоолтой зөөлөн шилжилт (уншигдах байдал)
      const IgnorePointer(
          child: DecoratedBox(
              decoration: BoxDecoration(
                  gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.center,
                      colors: [
            Color(0x99000000),
            Color(0x33000000),
            Colors.transparent
          ],
                      stops: [
            0.0,
            0.5,
            1.0
          ])))),
      const IgnorePointer(
          child: DecoratedBox(
              decoration: BoxDecoration(
                  gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.center,
                      colors: [
            Color(0xE6000000),
            Color(0x66000000),
            Colors.transparent
          ],
                      stops: [
            0.0,
            0.55,
            1.0
          ])))),

      // A held press: 2x at the top, as on Instagram.
      if (_holding)
        Positioned(
            top: MediaQuery.paddingOf(context).top + 64,
            left: 0,
            right: 0,
            child: const Center(child: SpeedPill())),

      // Товшилтын feedback icon (дуу/pause)
      IgnorePointer(
          child: Center(
              child: AnimatedOpacity(
        opacity: _flashIcon != null && !_holding ? 1 : 0,
        duration: const Duration(milliseconds: 180),
        child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.45),
                shape: BoxShape.circle),
            child: Icon(_flashIcon ?? Icons.play_arrow_rounded,
                color: Colors.white, size: 40)),
      ))),

      // ── Баруун үйлдлийн рейл — TikTok маягийн босоо стек ──
      // Bounded below the top controls (search / mute row) and scaled down on
      // short screens or large text instead of running under them.
      Positioned(
          right: 10,
          top: MediaQuery.paddingOf(context).top + 92,
          bottom: dock + 14,
          child: Align(
              alignment: Alignment.bottomCenter,
              child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.bottomCenter,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    // (1) Зохиогчийн avatar 44 — градиент ring + "+" badge → /creator/:id
                    _Pressable(
                      semanticLabel: tr('@{0} профайл', [username]),
                      onTap: () => widget.onNavigate('/creator/$userId'),
                      child: SizedBox(
                        width: 48,
                        height: 54,
                        child: Stack(
                            clipBehavior: Clip.none,
                            alignment: Alignment.topCenter,
                            children: [
                              Container(
                                width: 44,
                                height: 44,
                                padding: const EdgeInsets.all(2),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: AppColors.accentGradient,
                                  boxShadow: [
                                    BoxShadow(
                                        color: AppColors.neonCyanDark
                                            .withValues(alpha: 0.2),
                                        blurRadius: 10),
                                  ],
                                ),
                                child: AppAvatar(
                                    imageUrl: avatarUrl,
                                    initial: initial,
                                    size: 40,
                                    onDark: true),
                              ),
                              // "+" badge — дагаагүй үед л (дарахад шууд дагана)
                              if (!widget.following)
                                Positioned(
                                  bottom: 0,
                                  child: IgnorePointer(
                                    child: Container(
                                      width: 20,
                                      height: 20,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        gradient: AppColors.accentGradient,
                                        border: Border.all(
                                            color: Colors.black, width: 2),
                                        boxShadow: [
                                          BoxShadow(
                                              color: AppColors.magenta
                                                  .withValues(alpha: 0.7),
                                              blurRadius: 8,
                                              offset: const Offset(0, 3)),
                                        ],
                                      ),
                                      child: const Icon(Icons.add,
                                          color: Colors.white, size: 12),
                                    ),
                                  ),
                                ),
                            ]),
                      ),
                    ),
                    const SizedBox(height: 18),

                    // (2) LIKE 30 + шахсан тоолуур — дарсан үед lavender glow.
                    // Канвас үргэлж харанхуй тул Day горимд ч likeOnMedia.
                    _RailButton(
                      icon: liked ? AppIcons.likeActive : AppIcons.like,
                      iconColor: liked ? AppColors.likeOnMedia : Colors.white,
                      glow: liked ? AppColors.likeOnMedia : null,
                      label: likes == 0 ? null : _fmtCount(likes),
                      semanticLabel: tr('Таалагдах, {0}', [likes]),
                      toggled: liked,
                      onTap: widget.onLike,
                      onLongPress: widget.onLikers,
                    ),
                    const SizedBox(height: 18),

                    // (3) COMMENT 30 → /post/:id (reel-ийн дуу зогсоно)
                    _RailButton(
                      icon: Icons.mode_comment_outlined,
                      label: comments == 0 ? null : _fmtCount(comments),
                      semanticLabel: tr('Сэтгэгдэл, {0}', [comments]),
                      onTap: () => widget.onNavigate('/post/${reel['id']}'),
                    ),
                    const SizedBox(height: 18),

                    // (4) SHARE 30 — линк хуулна
                    _RailButton(
                      icon: Icons.send_outlined,
                      label: tr('Хуваалцах'),
                      onTap: widget.onShare,
                    ),
                    const SizedBox(height: 18),

                    // (5) BOOKMARK — saved_posts руу хадгална; удаан дарвал
                    // цуглуулга руу. Зүрхтэй адил: харанхуй канвас дээр Day
                    // горимд ч lavender (savedOnMedia).
                    _RailButton(
                      icon: widget.saved ? AppIcons.saveActive : AppIcons.save,
                      iconColor:
                          widget.saved ? AppColors.savedOnMedia : Colors.white,
                      glow: widget.saved ? AppColors.savedOnMedia : null,
                      label: tr('Хадгалах'),
                      semanticLabel:
                          widget.saved ? tr('Хадгалснаас хасах') : tr('Хадгалах'),
                      toggled: widget.saved,
                      onTap: widget.onSave,
                      onLongPress: widget.onSaveLongPress,
                    ),
                    const SizedBox(height: 18),

                    // (6) MORE — линк хуулах / мэдэгдэх
                    _RailButton(
                        icon: AppIcons.more,
                        semanticLabel: tr('Бусад үйлдэл'),
                        size: 26,
                        onTap: widget.onMore),

                    const SizedBox(height: 18),

                    // Доод: эргэлддэг музикийн диск (creator avatar дотор)
                    // In its own layer: it turns every frame, and without
                    // one the whole page (texts and icons with blurred
                    // shadows) was redrawn with it.
                    RepaintBoundary(
                        child: RotationTransition(
                      turns: _spin,
                      child: Container(
                        width: 40,
                        height: 40,
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [
                                AppColors.bgSurfaceDark,
                                AppColors.bgBaseDark
                              ]),
                          boxShadow: [
                            BoxShadow(
                                color: Colors.black.withValues(alpha: 0.6),
                                blurRadius: 16),
                            BoxShadow(
                                color: AppColors.neonCyanDark
                                    .withValues(alpha: 0.2),
                                blurRadius: 14),
                          ],
                        ),
                        child: AppAvatar(
                            imageUrl: avatarUrl,
                            initial: initial,
                            size: 34,
                            onDark: true),
                      ),
                    )),
                  ])))),

      // ── Доод зүүн: зохиогч + дагах pill + тайлбар + аудио мөр ──
      Positioned(
          left: 14,
          right: 84,
          bottom: dock + 16,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                  child: _Pressable(
                onTap: () => widget.onNavigate('/creator/$userId'),
                child: Text('@$username',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        letterSpacing: -0.16,
                        shadows: [Shadow(color: Colors.black, blurRadius: 6)])),
              )),
              const SizedBox(width: 10),
              // "Дагах" — primary товч (DS-03: 36px pill, 44px хүрэх талбар)
              // → жинхэнэ follow (follows table). "Дагасан" нь төлөвийн чип.
              if (!widget.isOwn)
                widget.following
                    ? Container(
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                            color: AppColors.bgElevatedDark
                                .withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(AppRadii.pill)),
                        child: Text(tr('Дагасан'),
                            style: AppTextStyles.labelMd.copyWith(
                                color: Colors.white70,
                                fontWeight: FontWeight.w700)))
                    : GradientButton(
                        label: tr('Дагах'),
                        size: GradientButtonSize.sm,
                        fullWidth: false,
                        onPressed: widget.onFollow),
            ]),
            if (userId == SupabaseService.currentUser?.id)
              ContentReviewNotice(
                  status: reel['moderation_status'] as String? ?? 'approved',
                  onDark: true),
            if (caption.isNotEmpty) ...[
              const SizedBox(height: 10),
              TaggedText(caption,
                  tagColor: Colors.white,
                  onOpen: widget.onNavigate,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      height: 1.5,
                      shadows: [Shadow(color: Colors.black, blurRadius: 5)])),
            ],
            if (reel['venue_ref'] is String) ...[
              const SizedBox(height: 8),
              InkWell(
                onTap: () => widget.onNavigate(
                    '/place/${Uri.encodeComponent(reel['venue_ref'] as String)}'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(AppIcons.venue, color: Colors.white, size: 18),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        (reel['venue_catalog'] as Map?)?['name'] as String? ??
                            tr('Газрын дэлгэрэнгүй'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ]),
                ),
              ),
            ],
            const SizedBox(height: 12),
            // Аудио мөр — TikTok шиг note icon + гүйдэг (marquee) текст
            Row(children: [
              Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white.withValues(alpha: 0.16),
                      border: Border.all(color: Colors.white24)),
                  alignment: Alignment.center,
                  child: const Icon(Icons.music_note,
                      color: Colors.white, size: 13)),
              const SizedBox(width: 8),
              Flexible(
                  child: SizedBox(
                      height: 16,
                      child: _MusicMarquee(text: tr('@{0} · эх дуу', [username])))),
            ]),
          ])),

      // ── Доод прогресс шугам: чирж эсвэл дарж видеог гүйлгэнэ ──
      Positioned(
          left: 0,
          right: 0,
          bottom: dock,
          // The line grows with every position report of the player; in its
          // own layer that redraws the line alone.
          child: RepaintBoundary(
              child: _ReelScrubber(
                  progress: _progress,
                  onSeek: (fraction) {
                    _progress.value = fraction;
                    // Clear first: the same spot twice (the left edge, say)
                    // must still notify the player.
                    _seek.value = null;
                    _seek.value = fraction;
                  }))),
    ]);
  }
}

/// Рейлийн нэг товч — TikTok хэмжээс (30) + neon drop-shadow + label + feedback
class _RailButton extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final Color? glow;
  final String? label;
  final String? semanticLabel;
  final bool? toggled;
  final double size;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  const _RailButton({
    required this.icon,
    this.iconColor = Colors.white,
    this.glow,
    this.label,
    this.semanticLabel,
    this.toggled,
    this.size = 30,
    this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return _Pressable(
      onTap: onTap,
      onLongPress: onLongPress,
      semanticLabel: semanticLabel ?? label,
      toggled: toggled,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          decoration: glow != null
              ? BoxDecoration(shape: BoxShape.circle, boxShadow: [
                  BoxShadow(
                      color: glow!.withValues(alpha: 0.85), blurRadius: 14),
                ])
              : null,
          child: Icon(icon, color: iconColor, size: size, shadows: const [
            Shadow(color: Colors.black54, blurRadius: 6),
          ]),
        ),
        if (label != null) ...[
          const SizedBox(height: 4),
          Text(label!,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  shadows: [Shadow(color: Colors.black, blurRadius: 4)])),
        ],
      ]),
    );
  }
}

/// Тоолуурыг 1.2K / 3.4M хэлбэрт шахна (рейлийн label)
String _fmtCount(int n) {
  if (n >= 1000000) {
    final v = n / 1000000;
    return '${v >= 10 ? v.round() : v.toStringAsFixed(1)}M';
  }
  if (n >= 1000) {
    final v = n / 1000;
    return '${v >= 10 ? v.round() : v.toStringAsFixed(1)}K';
  }
  return '$n';
}

/// Аудио мөрийн marquee — багтахгүй бол зүүн тийш тасралтгүй гүйнэ,
/// багтвал энгийн текстээр үлдэнэ (хоёр талдаа зөөлөн fade)
class _MusicMarquee extends StatefulWidget {
  final String text;
  const _MusicMarquee({required this.text});
  @override
  State<_MusicMarquee> createState() => _MusicMarqueeState();
}

class _MusicMarqueeState extends State<_MusicMarquee>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(seconds: 7));

  static const double _gap = 36;

  /// The ticker runs only while the text is really moving: a line that fits
  /// (most of them) asked for a frame sixty times a second for nothing.
  void _run(bool on) {
    if (on == _c.isAnimating) return;
    on ? _c.repeat() : _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(
        color: Colors.white.withValues(alpha: 0.92),
        fontSize: 12,
        fontWeight: FontWeight.w600,
        shadows: const [Shadow(color: Colors.black, blurRadius: 4)]);
    // Measured the way the Text below is drawn: with the phone's text size,
    // or the loop would jump where it wraps.
    final scaler = MediaQuery.textScalerOf(context);
    final still = AppMotion.reduced(context);
    return LayoutBuilder(builder: (context, box) {
      final painter = TextPainter(
          text: TextSpan(text: widget.text, style: style),
          maxLines: 1,
          textScaler: scaler,
          textDirection: TextDirection.ltr)
        ..layout();
      final textW = painter.width;
      painter.dispose();
      final fits = textW <= box.maxWidth;
      _run(!fits && !still);
      // Багтаж байвал хөдөлгөөнгүй
      if (fits || still) {
        return Align(
            alignment: Alignment.centerLeft,
            child: Text(widget.text,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: style));
      }
      final total = textW + _gap;
      // Its own layer: the moving line is redrawn alone, not with the
      // caption, the rail and their shadows.
      return RepaintBoundary(
          child: ClipRect(
        child: ShaderMask(
          shaderCallback: (r) => const LinearGradient(colors: [
            Colors.transparent,
            Colors.white,
            Colors.white,
            Colors.transparent,
          ], stops: [
            0.0,
            0.06,
            0.94,
            1.0
          ]).createShader(r),
          blendMode: BlendMode.dstIn,
          child: AnimatedBuilder(
            animation: _c,
            builder: (_, __) => Transform.translate(
              offset: Offset(-_c.value * total, 0),
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                maxWidth: double.infinity,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(widget.text, maxLines: 1, style: style),
                  const SizedBox(width: _gap),
                  Text(widget.text, maxLines: 1, style: style),
                  const SizedBox(width: _gap),
                ]),
              ),
            ),
          ),
        ),
      ));
    });
  }
}

/// Ачаалах үеийн бүтэн дэлгэцийн skeleton (spinner-ийн оронд)
class _ReelsSkeleton extends StatefulWidget {
  const _ReelsSkeleton();
  @override
  State<_ReelsSkeleton> createState() => _ReelsSkeletonState();
}

class _ReelsSkeletonState extends State<_ReelsSkeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Widget _box(double w, double h, {BoxShape shape = BoxShape.rectangle}) =>
      Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
            color: Colors.white10,
            shape: shape,
            borderRadius:
                shape == BoxShape.circle ? null : BorderRadius.circular(6)),
      );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (_, child) =>
            Opacity(opacity: 0.45 + _c.value * 0.4, child: child),
        child: Stack(fit: StackFit.expand, children: [
          const DecoratedBox(
              decoration: BoxDecoration(
                  gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                Color(0xFF14101f),
                Color(0xFF1e1630),
                Color(0xFF14101f)
              ]))),
          // Баруун рейлийн placeholder
          Positioned(
              right: 14,
              bottom: MediaQuery.of(context).padding.bottom + 14,
              child: Column(children: [
                for (var i = 0; i < 4; i++) ...[
                  _box(34, 34, shape: BoxShape.circle),
                  const SizedBox(height: 26),
                ],
              ])),
          // Доод зүүн: текстийн мөрүүд
          Positioned(
              left: 14,
              bottom: MediaQuery.of(context).padding.bottom + 16,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _box(120, 14),
                    const SizedBox(height: 10),
                    _box(220, 10),
                    const SizedBox(height: 8),
                    _box(160, 10),
                  ])),
        ]),
      );
}

/// The reel's progress line, with a taller invisible touch area: drag along
/// it or tap it to move through the video. It thickens while being dragged.
class _ReelScrubber extends StatefulWidget {
  final ValueNotifier<double> progress;
  final ValueChanged<double> onSeek;
  const _ReelScrubber({required this.progress, required this.onSeek});

  @override
  State<_ReelScrubber> createState() => _ReelScrubberState();
}

class _ReelScrubberState extends State<_ReelScrubber> {
  bool _dragging = false;

  void _seekAt(Offset local, double width) {
    if (width <= 0) return;
    widget.onSeek((local.dx / width).clamp(0.0, 1.0));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, box) => Semantics(
          label: tr('Видеог гүйлгэх'),
          slider: true,
          child: GestureDetector(
            key: const ValueKey('reel-scrubber'),
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => _seekAt(d.localPosition, box.maxWidth),
            onHorizontalDragStart: (d) {
              setState(() => _dragging = true);
              _seekAt(d.localPosition, box.maxWidth);
            },
            onHorizontalDragUpdate: (d) =>
                _seekAt(d.localPosition, box.maxWidth),
            onHorizontalDragEnd: (_) => setState(() => _dragging = false),
            onHorizontalDragCancel: () => setState(() => _dragging = false),
            child: Container(
              height: 26,
              alignment: Alignment.bottomCenter,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: double.infinity,
                height: _dragging ? 6 : 2,
                color: Colors.white.withValues(alpha: _dragging ? 0.3 : 0.14),
                child: ValueListenableBuilder<double>(
                  valueListenable: widget.progress,
                  builder: (_, p, __) => FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: p <= 0 ? 0.001 : p.clamp(0.0, 1.0),
                    child: Container(
                        decoration: BoxDecoration(
                      gradient: const LinearGradient(
                          colors: [Color(0x8022E7FF), AppColors.neonCyanDark]),
                      boxShadow: [
                        BoxShadow(
                            color:
                                AppColors.neonCyanDark.withValues(alpha: 0.7),
                            blurRadius: 8),
                      ],
                    )),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}
