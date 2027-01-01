import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../profile/widgets/follow_button.dart' show followActionProvider;
import '../../feed/providers/follow_refresh.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/router/app_router.dart' show AppRoutes;
import '../../feathers/services/feather_service.dart' show feathersProvider;
import '../../dm/services/group_invites.dart' show groupInvitesProvider;
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/post_grid_thumbnail.dart';
import '../../../core/widgets/premium_surface.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/services/screen_cache.dart';
import '../providers/notification_provider.dart';
import '../../../models/story.dart';
import '../../../models/user_profile.dart';
import '../../feed/providers/stories_provider.dart';
import '../../feed/screens/story_viewer_screen.dart';
import '../../live/services/media_service.dart' show mediaServiceProvider;
import '../push_nudge.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart'
    show followRequestsProvider;
import '../../../core/l10n/tr.dart';

class NotificationsScreen extends ConsumerWidget {
  const NotificationsScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ownerId = ref.watch(sessionUserIdProvider);
    return _AccountNotifications(key: ValueKey(ownerId), ownerId: ownerId);
  }
}

class _AccountNotifications extends ConsumerStatefulWidget {
  final String? ownerId;
  const _AccountNotifications({super.key, required this.ownerId});
  @override
  ConsumerState<_AccountNotifications> createState() =>
      _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<_AccountNotifications> {
  bool get _active =>
      mounted && SupabaseService.currentUser?.id == widget.ownerId;
  bool _loadInFlight = false;
  int _loadVersion = 0;
  final _openingIds = <String>{};
  List<Map<String, dynamic>> _notifs = [];
  Map<String, String> _thumbs =
      {}; // post_id → media_url (баруун талын thumbnail)
  bool _loading = true;
  bool _error = false;
  bool _markingAll = false; // "Бүгдийг уншсан" явцын төлөв

  /// Rows this visit has already marked read on the server. They keep their
  /// "new" look until the screen closes (Instagram), but are not sent again.
  final _seenOnServer = <String>{};

  /// Rows being marked read by the opening of the list (in flight).
  final _markingIds = <String>{};
  bool get _markingSeen => _markingIds.isNotEmpty;

  /// While these requests run, others wait: a dead connection must end them.
  static const _patience = Duration(seconds: 15);

  /// The list as it was last time: shown at once on the next visit while
  /// the fresh rows load.
  static final _seen = ScreenCache<_NotificationsSeen>(capacity: 3);

  String? get _seenKey => ScreenCache.key(widget.ownerId, 'notifications');

  @override
  void initState() {
    super.initState();
    final seen = _seen.get(_seenKey);
    if (seen != null) {
      _notifs = seen.rows;
      _thumbs = seen.thumbs;
      _loading = false;
    }
    _load();
  }

  @override
  void dispose() {
    if (!_loading && !_error && _notifs.isNotEmpty) {
      _seen.put(
          _seenKey,
          _NotificationsSeen(rows: [
            // Rows read during this visit come back as read.
            for (final n in _notifs)
              _seenOnServer.contains(n['id']) ? {...n, 'is_read': true} : n
          ], thumbs: _thumbs));
    }
    super.dispose();
  }

  /// Rows still unread on the server.
  List<String> get _unseen => [
        for (final n in _notifs)
          if (n['is_read'] != true && !_seenOnServer.contains(n['id']))
            n['id'] as String
      ];

  /// Opening the list is seeing it: the bell's count clears as the rows
  /// appear, not one tap at a time (testers asked for this; Instagram does
  /// the same). Also what is older than this list, or the number on the
  /// app's icon would never go away; never what arrives later. On failure they stay unread and "Бүгдийг уншсан" remains.
  Future<void> _markSeen(int version) async {
    final owner = widget.ownerId;
    final ids = _unseen;
    if (!_active ||
        owner == null ||
        _notifs.isEmpty ||
        _markingSeen ||
        (ids.isEmpty && ref.read(unreadNotifCountProvider) == 0)) {
      return;
    }
    setState(() => _markingIds.addAll(ids));
    try {
      await SupabaseService.client
          .from('notifications')
          .update({'is_read': true})
          .eq('user_id', owner)
          .eq('is_read', false)
          .lte('created_at', _notifs.first['created_at'] as String)
          .timeout(_patience);
      if (!_active) return;
      setState(() => _seenOnServer.addAll(ids));
      ref.invalidate(notificationsProvider);
    } catch (_) {
      // Quietly kept unread: the button below still offers to mark them.
    } finally {
      if (_active) setState(_markingIds.clear);
    }
  }

  Future<void> _load() async {
    if (!_active || _loadInFlight || _markingAll || _markingSeen) return;
    final owner = widget.ownerId;
    if (owner == null) {
      setState(() => _loading = false);
      return;
    }
    _loadInFlight = true;
    final version = ++_loadVersion;
    setState(() {
      _loading = _notifs.isEmpty;
      _error = false;
    });
    try {
      final data = await SupabaseService.client
          .from('notifications')
          .select('*, profiles!actor_id (id, username, full_name, avatar_url)')
          .eq('user_id', owner)
          // Messages live in their own tab (see activityNotifications).
          .neq('type', 'message')
          .order('created_at', ascending: false)
          .limit(50)
          .timeout(_patience);
      if (!mounted || !_active) return;
      setState(() {
        _notifs = (data as List).cast<Map<String, dynamic>>();
        // The pictures already on screen stay until the new ones arrive.
        _loading = false;
        _error = false;
      });
      _loadThumbs(version);
      _loadStrangers(version);
      // After this load has finished (it blocks other writes while running).
      Future.microtask(() => _markSeen(version));
    } catch (_) {
      if (!mounted || !_active) return;
      setState(() {
        _loading = false;
        _error = _notifs.isEmpty;
      });
      if (_notifs.isNotEmpty) _showError(tr('Шинэчлэхэд алдаа гарлаа'));
    } finally {
      if (_active) setState(() => _loadInFlight = false);
    }
  }

  /// Who follows me and I do not follow: their rows offer it. After a tap,
  /// what the server made of it ('accepted' or 'requested').
  Set<String> _strangers = const {};
  final _followed = <String, String>{};

  Future<void> _loadStrangers(int version) async {
    final ids = {
      for (final n in _notifs)
        if (n['type'] == 'follow' && n['actor_id'] is String)
          n['actor_id'] as String
    };
    final me = widget.ownerId;
    if (ids.isEmpty || me == null) return;
    try {
      final data = await SupabaseService.client
          .from('follows')
          .select('following_id')
          .eq('follower_id', me)
          .inFilter('following_id', ids.toList());
      if (!_active || version != _loadVersion) return;
      setState(() => _strangers = ids.difference(
          {for (final f in data as List) (f as Map)['following_id']}));
    } catch (_) {/* The rows are complete without the button. */}
  }

  Future<void> _followBack(String id) async {
    if (_followed.containsKey(id)) return;
    setState(() => _followed[id] = 'accepted');
    try {
      final status = await ref.read(followActionProvider)(id, true);
      if (!mounted || !_active) return;
      setState(() => _followed[id] = status);
      refreshAfterFollow(ref.invalidate);
    } catch (_) {
      if (!mounted || !_active) return;
      setState(() => _followed.remove(id));
      _showError(tr('Дагаж чадсангүй. Дахин оролдоно уу.'));
    }
  }

  Future<void> _loadThumbs(int version) async {
    final ids =
        _notifs.map((n) => n['post_id']).whereType<String>().toSet().toList();
    if (ids.isEmpty) return;
    try {
      final data = await SupabaseService.client
          .from('posts')
          .select('id, media_url')
          .inFilter('id', ids);
      if (!_active || version != _loadVersion) return;
      setState(() {
        _thumbs = {
          for (final p in (data as List).cast<Map<String, dynamic>>())
            if (p['media_url'] is String)
              p['id'] as String: p['media_url'] as String,
        };
      });
    } catch (_) {/* Optional thumbnail; keep the notification readable. */}
  }

  void _showError(String message) {
    // dangerFill дээр цагаан текст — хоёр горимд AA (DS-01)
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(message, style: const TextStyle(color: Colors.white)),
        backgroundColor: AppColors.dangerFill));
  }

  Future<void> _markAllRead() async {
    final owner = widget.ownerId;
    if (!_active ||
        owner == null ||
        _markingAll ||
        _markingSeen ||
        _loadInFlight ||
        _openingIds.isNotEmpty) {
      return;
    }
    setState(() => _markingAll = true);
    try {
      await markAllNotifsRead(ownerId: owner).timeout(_patience);
      if (!mounted || !_active) return;
      setState(
          () => _notifs = _notifs.map((n) => {...n, 'is_read': true}).toList());
      ref.invalidate(notificationsProvider);
    } catch (_) {
      if (_active) _showError(tr('Алдаа гарлаа — дахин оролдоно уу'));
    } finally {
      if (_active) setState(() => _markingAll = false);
    }
  }

  Future<void> _onTapNotif(Map<String, dynamic> n) async {
    final id = n['id'] as String;
    final owner = widget.ownerId;
    if (!_active || owner == null || _markingAll || !_openingIds.add(id)) {
      return;
    }
    setState(() {});
    try {
      if (n['is_read'] != true &&
          (_loadInFlight ||
              _seenOnServer.contains(id) ||
              _markingIds.contains(id))) {
        // Read on the server by the opening of the list, if not yet then as
        // soon as it has loaded: no request.
        setState(() => _notifs = _notifs
            .map((item) => item['id'] == id ? {...item, 'is_read': true} : item)
            .toList());
      } else if (n['is_read'] != true) {
        try {
          await SupabaseService.client
              .from('notifications')
              .update({'is_read': true})
              .eq('id', id)
              .eq('user_id', owner)
              .timeout(_patience);
          if (!mounted || !_active) return;
          setState(() => _notifs = _notifs
              .map((item) =>
                  item['id'] == id ? {...item, 'is_read': true} : item)
              .toList());
          ref.invalidate(notificationsProvider);
        } catch (_) {
          if (!mounted || !_active) return;
          _showError(tr('Уншсан төлөв хадгалагдсангүй — дахин оролдоно уу'));
        }
      }
      if (!mounted || !_active) return;
      final postId = n['post_id'] as String?;
      final type = n['type'] as String? ?? '';
      final actorId = (n['profiles'] as Map?)?['id'] as String?;
      if ((type == 'message' || type == 'call') && actorId != null) {
        // A call notification opens the chat with the caller (call back).
        await context.push('/dm/$actorId');
      } else if (type == 'mention' && n['story_id'] != null) {
        await _openStory(n['story_id'] as String);
      } else if (postId != null &&
          (type == 'like' || type == 'comment' || type == 'mention')) {
        await context.push('/post/$postId');
      } else if (type == 'follow_request') {
        // Where it is accepted or refused.
        ref.invalidate(followRequestsProvider);
        await context.push('/privacy');
      } else if (type == 'group_invite') {
        // Answered in the chat list.
        ref.invalidate(groupInvitesProvider);
        context.go(AppRoutes.dmList);
      } else if (type == 'feather') {
        ref.invalidate(feathersProvider);
        await context.push(AppRoutes.feathers);
      } else if (type == 'report') {
        // Only the people who run the app get these.
        await context.push(AppRoutes.adminReports);
      } else if (type == 'event') {
        context.go('/feed');
      } else if (type == 'live' && actorId != null) {
        await _openLive(actorId);
      } else if (actorId != null) {
        await context.push('/creator/$actorId');
      } else if (postId != null) {
        await context.push('/post/$postId');
      } else {
        _showError(tr('Контент олдсонгүй'));
      }
    } finally {
      if (_active) setState(() => _openingIds.remove(id));
    }
  }

  /// The story I was tagged in, over the list.
  Future<void> _openStory(String id) async {
    final StoryRing? ring;
    try {
      ring = await StoryService.ring(id);
    } catch (_) {
      if (_active) _showError(tr('Story-г нээж чадсангүй — дахин оролдоно уу'));
      return;
    }
    if (!mounted || !_active) return;
    if (ring == null) {
      _showError(tr('Энэ story дууссан эсвэл устгагдсан байна'));
      return;
    }
    final shown = ring;
    await Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (_, __, ___) => StoryViewerScreen(rings: [shown]),
        transitionsBuilder: (_, animation, __, child) =>
            FadeTransition(opacity: animation, child: child)));
    if (mounted && _active) ref.invalidate(storiesProvider);
  }

  /// The host's live while it is on, else their profile: the notice names
  /// no live, so a live that is over never opens.
  Future<void> _openLive(String hostId) async {
    final String? liveId;
    try {
      final lives =
          await ref.read(mediaServiceProvider).activeLives(userId: hostId);
      liveId = lives.firstOrNull?.id;
    } catch (_) {
      if (_active) _showError(tr('Live-ийг нээж чадсангүй — дахин оролдоно уу'));
      return;
    }
    if (!mounted || !_active) return;
    await context
        .push(liveId == null ? '/creator/$hostId' : '/live/view/$liveId');
  }

  /// Мэдэгдлүүдийг цагаар нь бүлэглэнэ: ӨНӨӨДӨР / ЭНЭ 7 ХОНОГ / ӨМНӨХ.
  /// Гаралт — гарчиг (String) эсвэл (эх индекс, мэдэгдэл) хослол.
  List<Object> _sectioned() {
    final now = DateTime.now();
    final today = <(int, Map<String, dynamic>)>[];
    final week = <(int, Map<String, dynamic>)>[];
    final earlier = <(int, Map<String, dynamic>)>[];
    for (var i = 0; i < _notifs.length; i++) {
      final iso = _notifs[i]['created_at'] as String?;
      DateTime? t;
      if (iso != null) {
        try {
          t = DateTime.parse(iso).toLocal();
        } catch (_) {}
      }
      if (t != null &&
          t.year == now.year &&
          t.month == now.month &&
          t.day == now.day) {
        today.add((i, _notifs[i]));
      } else if (t != null && now.difference(t).inDays < 7) {
        week.add((i, _notifs[i]));
      } else {
        earlier.add((i, _notifs[i]));
      }
    }
    final out = <Object>[];
    if (today.isNotEmpty) {
      out.add(tr('Өнөөдөр'));
      out.addAll(together(today));
    }
    if (week.isNotEmpty) {
      out.add(tr('Энэ 7 хоног'));
      out.addAll(together(week));
    }
    if (earlier.isNotEmpty) {
      out.add(tr('Өмнөх'));
      out.addAll(together(earlier));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final unread = _notifs.where((n) => n['is_read'] != true).length;
    // Still unread on the server (marking them on opening failed).
    final unseen = _unseen.length;
    final entries = _sectioned();

    return Scaffold(
      backgroundColor: AppColors.bgBase,
      // top: false — AppHeader (primary) status bar-ын зайг өөрөө авч, гэрэл
      // нь status bar-ын доогуур тасралтгүй үргэлжилнэ (DM жагсаалттай ижил).
      body: SafeArea(
          top: false,
          bottom: false,
          child: Column(children: [
        // Нэг гэрэл толгой ба "N шинэ" мөрийг хамтад нь бүрхэнэ (DS-06).
        NightOwlAtmosphere(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Tab биш тул буцах товч үргэлж харагдана; pop хийх хуудасгүй
              // (deep link) бол feed рүү.
              AppHeader.title(
                title: tr('Мэдэгдэл'),
                fallbackLocation: AppRoutes.feed,
                actions: [
                  GlassIconButton(
                      icon: Icons.person_add_outlined,
                      tooltip: tr('Дагах хүсэлтүүд'),
                      onTap: () => context.push('/privacy')),
                ],
              ),
              if (unread > 0)
                Padding(
                  // Товчны дотоод 12px зайтай нийлээд шошго 20px gutter дээр.
                  padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
                  child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(tr('{0} шинэ', [unread]),
                            style: AppTextStyles.bodySm
                                .copyWith(color: AppColors.accentText)),
                        // Not while opening the list is marking the rows:
                        // only if that failed is there anything left to mark.
                        if (unseen > 0 && !_markingSeen)
                          TextButton.icon(
                              onPressed: _markingAll ||
                                      _markingSeen ||
                                      _loadInFlight ||
                                      _openingIds.isNotEmpty
                                  ? null
                                  : _markAllRead,
                              style: TextButton.styleFrom(
                                  minimumSize: const Size(44, 44)),
                              icon: _markingAll
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : const Icon(Icons.done_all_rounded,
                                      size: 18),
                              label: Text(tr('Бүгдийг уншсан'))),
                      ]),
                ),
            ],
          ),
        ),
        // Shown only while closed-app notifications cannot reach this phone.
        const PushNudgeCard(),
        Expanded(
          // The header above took the status bar; the lists below must not
          // add it again (a ListView without padding would). The Builder's
          // context is inside this SafeArea, so only the top inset changes.
          child: Builder(
            builder: (context) => MediaQuery.removePadding(
              context: context,
              removeTop: true,
              child: _loading
                  ? const _SkeletonList()
                  : _error
                      ? SingleChildScrollView(
                          child: _ErrorState(onRetry: _load))
                      : _notifs.isEmpty
                          ? _EmptyNotifState(onRefresh: _load)
                          : RefreshIndicator(
                              color: AppColors.accentText,
                              backgroundColor: AppColors.bgElevated,
                              onRefresh: _load,
                              child: ListView.builder(
                                physics: const AlwaysScrollableScrollPhysics(),
                                padding: EdgeInsets.only(
                                    bottom: 28 +
                                        MediaQuery.paddingOf(context).bottom),
                                itemCount: entries.length,
                                itemBuilder: (_, i) {
                                  final e = entries[i];
                                  // Хэсгийн гарчиг — uppercase sectionLabel + сунгасан hairline
                                  if (e is String) {
                                    return Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                          20, 20, 20, 8),
                                      child: Row(children: [
                                        Text(e,
                                            style: AppTextStyles.h3),
                                      ]),
                                    );
                                  }
                                  final (_, n) =
                                      e as (int, Map<String, dynamic>);
                                  return _NotifTile(
                                    notif: n,
                                    thumbUrl: _thumbs[n['post_id']],
                                    onTap: () => _onTapNotif(n),
                                    opening: _openingIds.contains(n['id']),
                                    follow: n['type'] != 'follow' ||
                                            !_strangers.contains(n['actor_id'])
                                        ? null
                                        : _followed[n['actor_id']] ?? 'none',
                                    onFollow: () =>
                                        _followBack(n['actor_id'] as String),
                                  );
                                },
                              )),
            ),
          ),
        ),
      ])),
    );
  }
}

/// Several likes of one post, or several calls from one person, as one row:
/// the newest of them with `others` more ([together] keeps the order).
@visibleForTesting
List<(int, Map<String, dynamic>)> together(
    List<(int, Map<String, dynamic>)> rows) {
  final at = <String, int>{};
  final people = <String, Set<Object?>>{};
  final out = <(int, Map<String, dynamic>)>[];
  for (final (index, n) in rows) {
    final key = switch (n['type']) {
      'like' when n['post_id'] != null => 'like ${n['post_id']}',
      'call' when n['actor_id'] != null => 'call ${n['actor_id']}',
      _ => null,
    };
    final first = key == null ? null : at[key];
    if (key == null || first == null) {
      if (key != null) {
        at[key] = out.length;
        people[key] = {n['actor_id']};
      }
      out.add((index, n));
      continue;
    }
    final (i, shown) = out[first];
    final others = n['type'] == 'call'
        ? (shown['others'] as int? ?? 0) + 1
        : (people[key]!..add(n['actor_id'])).length - 1;
    out[first] = (
      i,
      {
        ...shown,
        'others': others,
        'is_read': shown['is_read'] == true && n['is_read'] == true
      }
    );
  }
  return out;
}

class _NotifTile extends StatelessWidget {
  final Map<String, dynamic> notif;
  final String? thumbUrl; // постын жинхэнэ зураг (байхгүй бол icon fallback)
  final VoidCallback onTap;
  final bool opening;

  /// 'none' offers to follow back; null: nothing to offer.
  final String? follow;
  final VoidCallback? onFollow;
  const _NotifTile(
      {required this.notif,
      this.thumbUrl,
      required this.onTap,
      this.opening = false,
      this.follow,
      this.onFollow});

  @override
  Widget build(BuildContext context) {
    final type = notif['type'] as String? ?? 'like';
    final profiles = notif['profiles'] as Map?;
    final shown = UserProfile.nameToShow(
        profiles?['username'] as String?, profiles?['full_name'] as String?);
    final name = shown.isEmpty ? tr('Хэрэглэгч') : shown;
    final avatarUrl = profiles?['avatar_url'] as String?;
    final initial = name.characters.first.toUpperCase();
    final others = notif['others'] as int? ?? 0;
    final message = type == 'call' && others > 0
        ? tr('танд {0} удаа залгалаа', [others + 1])
        : notificationText(notif['message'] as String? ?? '',
        username: profiles?['username'] as String?,
        actorName: notif['actor_name'] as String?);
    final isRead = notif['is_read'] as bool? ?? false;
    final postId = notif['post_id'] as String?;

    // Төрлийн тэмдэг — AppIcons-ийн ойлголтын glyph-ийн дүүрсэн хэлбэр
    // (DS-09): сэтгэгдэл ≠ мессеж (чат бөмбөлөг нь мессежийнх).
    final icon = switch (type) {
      'like' => AppIcons.likeActive,
      'follow' || 'follow_request' => Icons.person_add_rounded,
      'comment' => AppIcons.commentActive,
      'message' => AppIcons.messageActive,
      'mention' => Icons.alternate_email_rounded,
      'event' => Icons.event_rounded,
      'group_invite' => Icons.groups_rounded,
      'call' => Icons.call_rounded,
      'feather' => Icons.redeem_rounded,
      'live' => Icons.sensors_rounded,
      'report' => Icons.flag_rounded,
      _ => AppIcons.notificationsActive,
    };
    // Төрлийн өнгө — like=pink, follow/message=cyan, comment=purple, event=lime
    final color = switch (type) {
      'like' => AppColors.accentEnd,
      'follow' || 'follow_request' => AppColors.neonCyan,
      'comment' => AppColors.accentPurple,
      'message' || 'group_invite' => AppColors.neonCyan,
      'mention' => AppColors.accentEnd,
      'event' => AppColors.success,
      'call' => AppColors.success,
      'feather' => AppColors.accentStart,
      'live' || 'report' => AppColors.dangerFill,
      _ => AppColors.textSecondary,
    };

    return Semantics(
      button: true,
      enabled: !opening,
      label: isRead ? tr('Уншсан мэдэгдэл') : tr('Шинэ мэдэгдэл'),
      child: Padding(
        // 8 + 12 inside: the picture stands on the page's own edge.
        padding: const EdgeInsets.fromLTRB(8, 1, 8, 1),
        child: Material(
          // A read notice is a plain row, an unread one is tinted.
          color: isRead
              ? Colors.transparent
              : Color.alphaBlend(AppColors.accentStart.withValues(alpha: .13),
                  AppColors.bgElevated),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadii.lg),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: opening ? null : onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(children: [
                Stack(children: [
                  AppAvatar(imageUrl: avatarUrl, initial: initial, size: 46),
                  Positioned(
                      bottom: 0,
                      right: 0,
                      child: Container(
                          width: 21,
                          height: 21,
                          decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: color,
                              border: Border.all(
                                  color: AppColors.bgBase, width: 2)),
                          child: Icon(icon, size: 11, color: Colors.white))),
                ]),
                const SizedBox(width: 12),
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text.rich(
                        TextSpan(children: [
                          TextSpan(
                              text: '$name ',
                              style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontWeight: FontWeight.w700)),
                          if (type == 'like' && others > 0)
                            TextSpan(text: tr('болон бусад {0} хүн ', [others])),
                          TextSpan(text: message),
                        ]),
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodyMd.copyWith(
                            color: AppColors.textSecondary, height: 1.35),
                      ),
                      const SizedBox(height: 3),
                      Text(_ago(notif['created_at'] as String?),
                          style: AppTextStyles.bodyXs
                              .copyWith(color: AppColors.textTertiary)),
                    ])),
                const SizedBox(width: 10),
                if (follow case final state?)
                  state == 'none'
                      ? GradientButton(
                          label: tr('Дагах'),
                          size: GradientButtonSize.sm,
                          fullWidth: false,
                          onPressed: onFollow)
                      : OutlineButton(
                          label: state == 'requested' ? tr('Хүсэлттэй') : tr('Дагасан'),
                          size: GradientButtonSize.sm,
                          fullWidth: false,
                          onPressed: null)
                else Column(children: [
                  if (opening)
                    SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: AppColors.neonCyan))
                  else if (!isRead)
                    Container(
                        width: 7,
                        height: 7,
                        margin: const EdgeInsets.only(top: 5),
                        decoration: BoxDecoration(
                            shape: BoxShape.circle, color: AppColors.neonCyan)),
                  if (postId != null) ...[
                    const SizedBox(height: 8),
                    _PostThumb(url: thumbUrl, color: color),
                  ],
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  // Харьцангуй хугацаа — монголоор
  String _ago(String? iso) {
    if (iso == null) return '';
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) return '';
    final d = DateTime.now().difference(parsed);
    if (d.inSeconds < 60) return tr('саяхан');
    if (d.inMinutes < 60) return tr('{0} мин', [d.inMinutes]);
    if (d.inHours < 24) return tr('{0} цаг', [d.inHours]);
    if (d.inDays < 7) return tr('{0} өдөр', [d.inDays]);
    return tr('{0} долоо хоног', [(d.inDays / 7).floor()]);
  }
}

// ─── Постын thumbnail 44×44 (жижиг зураг → эх зураг → icon tile) ───
class _PostThumb extends StatelessWidget {
  final String? url;
  final Color color;
  const _PostThumb({required this.url, required this.color});

  // Icon fallback — glass tile 44, radius 10
  Widget _iconTile(IconData icon) => Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
          color: AppColors.bgSurface.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(AppRadii.sm)),
      child: Icon(icon, size: 18, color: color.withValues(alpha: 0.9)));

  @override
  Widget build(BuildContext context) {
    final isVideo = isVideoUrl(url?.split('?').first);
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.sm),
      child: SizedBox.square(
        dimension: 44,
        child: PostGridThumbnail(
          url: url,
          fallback: url == null || isVideo
              ? _iconTile(
                  isVideo ? Icons.play_arrow_rounded : Icons.image_outlined)
              : AuthorizedImage(
                  imageUrl: url!, width: 44, height: 44, fit: BoxFit.cover,
                  memCacheWidth: 120, // жижиг decode — жагсаалт хурдан
                  fadeInDuration: const Duration(milliseconds: 150),
                  placeholder: (_, __) => Container(
                      width: 44, height: 44, color: AppColors.bgSurface),
                  errorWidget: (_, __, ___) =>
                      _iconTile(AppIcons.imageBroken),
                ),
        ),
      ),
    );
  }
}

// ─── Хоосон төлөв ───
class _EmptyNotifState extends StatelessWidget {
  final Future<void> Function() onRefresh;
  const _EmptyNotifState({required this.onRefresh});
  @override
  Widget build(BuildContext context) => RefreshIndicator(
        color: AppColors.accentText,
        backgroundColor: AppColors.bgElevated,
        onRefresh: onRefresh,
        child: LayoutBuilder(
            builder: (context, c) => SingleChildScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: c.maxHeight),
                      child: EmptyState(
                        illustration:
                            'assets/images/illustrations/empty_notif.svg',
                        title: tr('Мэдэгдэл алга'),
                        subtitle: tr('Шинэ лайк, дагагч, сэтгэгдэл энд харагдана.'),
                      )),
                )),
      );
}

// ─── Алдааны төлөв ───
class _ErrorState extends StatelessWidget {
  final VoidCallback onRetry;
  const _ErrorState({required this.onRetry});
  @override
  Widget build(BuildContext context) => Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.wifi_off_rounded, size: 48, color: AppColors.textTertiary),
          const SizedBox(height: 12),
          Text(tr('Алдаа гарлаа — дахин оролдоно уу'),
              textAlign: TextAlign.center,
              style: AppTextStyles.bodyMd
                  .copyWith(color: AppColors.textSecondary)),
          const SizedBox(height: 14),
          // Нэгдсэн primary CTA — GradientButton (md)
          GradientButton(
              label: tr('Дахин оролдох'),
              onPressed: onRetry,
              size: GradientButtonSize.md,
              fullWidth: false),
        ]),
      );
}

// ─── Эхний ачаалалтын skeleton (spinner-ийн оронд) ───
class _SkeletonList extends StatelessWidget {
  const _SkeletonList();

  // Цайвар горимд цагаан skeleton цөцгий дэвсгэр дээр үл харагдана — surface
  Color get _skel =>
      AppColors.isDarkMode ? AppColors.bgElevated : AppColors.bgSurface;

  @override
  Widget build(BuildContext context) => Semantics(
      label: tr('Мэдэгдэл ачаалж байна'),
      liveRegion: true,
      child: SkeletonPulse(
          child: ListView.builder(
        physics: const NeverScrollableScrollPhysics(),
        itemCount: 9,
        itemBuilder: (_, i) => i == 0
            // Where the first day's name stands.
            ? Align(
                alignment: Alignment.centerLeft,
                child: Container(
                    margin: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                    width: 76,
                    height: 14,
                    decoration: BoxDecoration(
                        color: _skel, borderRadius: BorderRadius.circular(7))))
            : Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                child: Row(children: [
                  Container(
                      width: 44,
                      height: 44,
                      decoration:
                          BoxDecoration(shape: BoxShape.circle, color: _skel)),
                  const SizedBox(width: 14),
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Container(
                            height: 12,
                            width: double.infinity,
                            decoration: BoxDecoration(
                                color: _skel,
                                borderRadius: BorderRadius.circular(6))),
                        const SizedBox(height: 8),
                        Container(
                            height: 10,
                            width: 90,
                            decoration: BoxDecoration(
                                color: _skel,
                                borderRadius: BorderRadius.circular(5))),
                      ])),
                  const SizedBox(width: 14),
                  // Баруун талын пост tile placeholder
                  Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                          color: _skel,
                          borderRadius: BorderRadius.circular(AppRadii.sm))),
                ]),
              ),
      )));
}

/// What the notifications list showed last time (see [ScreenCache]).
class _NotificationsSeen {
  final List<Map<String, dynamic>> rows;
  final Map<String, String> thumbs;
  const _NotificationsSeen({required this.rows, required this.thumbs});
}
