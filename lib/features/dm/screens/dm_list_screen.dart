import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../auth/providers/auth_provider.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/widgets/premium_surface.dart';
import '../../../core/widgets/empty_state.dart' as states;
import '../../../core/services/supabase_service.dart';
import '../../../core/services/legacy_rpc_fallback.dart';
import '../../discovery/services/discovery_service.dart';
import '../../notifications/activity_chime.dart';
import '../../../core/services/screen_cache.dart';
import '../widgets/chat_composer.dart';
import '../widgets/notes_row.dart';
import '../../instants/instants_row.dart';
import '../../instants/instants_service.dart';
import '../widgets/create_group_sheet.dart';
import '../widgets/group_avatar.dart';
import '../widgets/group_invites_section.dart';
import '../services/group_invites.dart';
import '../widgets/people_to_write.dart';
import '../widgets/search_field.dart';
import '../providers/group_provider.dart';
import '../services/chat_unread.dart';
import '../services/group_states.dart';
import '../services/chat_mutes.dart';
import '../services/chat_states.dart';
import 'dm_thread_screen.dart' show DmThreadScreen;
import '../../../core/widgets/tab_stack.dart';
import '../../../models/user_profile.dart';
import '../../../core/providers/user_settings_provider.dart';
import '../../profile/services/block_report_service.dart'
    show blockedIdsProvider;
import '../../profile/widgets/block_report_sheet.dart'
    show showUserOptionsSheet;
import '../../../core/l10n/tr.dart';
import '../widgets/message_text.dart' show shownBody;

class DmListScreen extends ConsumerWidget {
  const DmListScreen({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ownerId = ref.watch(sessionUserIdProvider);
    // Account changes dispose private rows, notes, drafts and pending requests.
    return _AccountDmList(key: ValueKey(ownerId), ownerId: ownerId);
  }
}

class _AccountDmList extends ConsumerStatefulWidget {
  final String? ownerId;
  const _AccountDmList({super.key, required this.ownerId});
  @override
  ConsumerState<_AccountDmList> createState() => _DmListScreenState();
}

class _DmListScreenState extends ConsumerState<_AccountDmList>
    with WidgetsBindingObserver, TabShown {
  bool get _active =>
      mounted && SupabaseService.currentUser?.id == widget.ownerId;
  bool _groupSheetOpen = false;
  bool _loadedBefore = false;
  static final _userIdPattern = RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
      caseSensitive: false);
  final _searchCtrl = TextEditingController();
  String _search = '';
  List<Map<String, dynamic>> _convos = [];
  List<Map<String, dynamic>> _groups = [];

  /// Chats I archived or put among the spam: out of the main list until I
  /// take them back.
  List<Map<String, dynamic>> _archived = [], _spam = [];
  _Folder? _folder;

  /// Groups have no archive; those among the spam are marked by the server.
  bool _isSpam(Map<String, dynamic> group) =>
      ref
          .read(groupStatesProvider)
          .valueOrNull?[group['id'] as String]
          ?.spam ??
      false;

  /// The folder on screen; one that became empty is closed.
  _Folder? get _open => switch (_folder) {
        _Folder.archive when _archived.isNotEmpty => _Folder.archive,
        _Folder.spam when _spam.isNotEmpty || _groups.any(_isSpam) =>
          _Folder.spam,
        _ => null,
      };

  /// Every chat in its list, the pinned ones first.
  void _place(List<Map<String, dynamic>> chats) {
    bool away(Map<String, dynamic> c) =>
        c['spam'] == true || c['archived'] == true;
    _convos = [
      for (final pinned in [true, false])
        for (final c in chats)
          if (!away(c) && (c['pinned'] == true) == pinned) c
    ];
    _archived = [
      for (final c in chats)
        if (c['spam'] != true && c['archived'] == true) c
    ];
    _spam = [
      for (final c in chats)
        if (c['spam'] == true) c
    ];
    if (_open == null) _folder = null;
  }

  bool _loading = true;
  bool _error = false;
  bool _loadInFlight = false;

  /// An answer that never comes would hold back every later load.
  static const _longest = Duration(seconds: 15);
  final _notesKey = GlobalKey<NotesRowState>();

  /// Live reload: a new or newly (un)read incoming message refreshes the
  /// open list. Bursts wait [_liveDelay] and collapse into one reload.
  static const _liveDelay = Duration(milliseconds: 500);
  Timer? _liveTimer;
  String? _liveSeen; // Null until the first snapshot, which is the baseline.
  bool _reloadQueued = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Rows already there (or the first to arrive) only set the baseline:
    // the load below covers them.
    ref.listenManual(incomingMessagesProvider, (_, next) => _onIncoming(next),
        fireImmediately: true);
    // A group somebody wrote in goes up and shows the new words.
    ref.listenManual(groupStatesProvider, (before, now) {
      final old = before?.valueOrNull, states = now.valueOrNull;
      if (old == null || states == null || now.isLoading) return;
      if (states.entries
          .any((g) => g.value.unread > (old[g.key]?.unread ?? 0))) {
        _liveTimer?.cancel();
        _liveTimer = Timer(_liveDelay, _reloadLive);
      }
    });
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _liveTimer?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  /// The tab stays alive between visits; coming back reloads it quietly
  /// (the rows on screen stay until the new ones arrive).
  @override
  void onTabShown() {
    if (!_active) return;
    _liveTimer?.cancel();
    _reloadLive();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _liveTimer?.cancel();
    _reloadLive();
  }

  /// The newest incoming row and the unread rows. A resubscribe or an
  /// unrelated row update re-emits the same rows and must not reload.
  static String _incomingSignature(List<Map<String, dynamic>> rows) {
    final unread = [
      for (final row in rows)
        if (row['is_read'] == false) '${row['id']}',
    ]..sort();
    return '${rows.isEmpty ? '' : rows.first['id']}|${unread.join(',')}';
  }

  void _onIncoming(AsyncValue<List<Map<String, dynamic>>> rows) {
    // A resubscribe passes through loading or error; only settled data counts.
    if (rows.isLoading || rows.hasError || !rows.hasValue) return;
    final signature = _incomingSignature(rows.requireValue);
    final seen = _liveSeen;
    _liveSeen = signature;
    if (seen == null || seen == signature) return;
    _liveTimer?.cancel();
    _liveTimer = Timer(_liveDelay, _reloadLive);
  }

  /// Shows a pin, archive, spam or delete at once; the reload that follows
  /// confirms it.
  void _applyLocalChatState(String partnerId,
      {bool? pinned, bool hide = false, bool? archived, bool? spam}) {
    if (!_active) return;
    setState(() => _place([
          for (final c in [..._convos, ..._archived, ..._spam])
            if (!(hide && c['partner_id'] == partnerId))
              c['partner_id'] != partnerId
                  ? c
                  : {
                      ...c,
                      if (pinned != null) 'pinned': pinned,
                      if (archived != null) 'archived': archived,
                      if (spam != null) ...{'spam': spam, 'archived': false},
                      if (archived == true || spam == true) 'pinned': false,
                    },
        ]));
  }

  /// Android's back leaves the search or a folder before the page.
  Future<bool> _back() async {
    if ((_search.isEmpty && _open == null) ||
        !TickerMode.of(context) || // another tab is in front
        ModalRoute.isCurrentOf(context) == false ||
        Navigator.of(context, rootNavigator: true).canPop()) {
      return false;
    }
    _searchCtrl.clear();
    setState(() {
      if (_search.isEmpty) _folder = null;
      _search = '';
    });
    return true;
  }

  /// Reloads now, or exactly once more after the load already in flight.
  /// Also used after a thread closes or a row action: a live reload may be
  /// in flight then, and its rows predate the change.
  void _reloadLive() {
    if (!_active) return;
    if (_loadInFlight) {
      _reloadQueued = true;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    if (!_active || _loadInFlight) return;
    _loadInFlight = true;
    // Анхны ачаалалд л skeleton харуулна — refresh үед хуучин жагсаалт хэвээр
    setState(() {
      if (_convos.isEmpty && _groups.isEmpty) _loading = true;
      _error = false;
    });
    // Notes мөрийг зэрэг сэргээнэ
    _notesKey.currentState?.reload();
    // Group invitations and "Яг Одоо" photos with every reload. Not the
    // first time: this runs inside initState, and their widgets read them
    // once they are built.
    if (_loadedBefore) {
      ref.invalidate(groupInvitesProvider);
      ref.invalidate(instantInboxProvider);
      ref.invalidate(myInstantsProvider);
    }
    _loadedBefore = true;
    try {
      final me = widget.ownerId;
      if (me == null) {
        if (mounted) setState(() => _loading = false);
        return;
      }

      // RPC нэг conversation тутам НЭГ мөр буцаана. Зөвхөн хуучин managed
      // сервер RPC байхгүйг тодорхой мэдэгдсэн үед messages-fallback ашиглана.
      final rpcConvos = await _loadViaRpc(me);
      if (!_active) return;
      if (rpcConvos != null) {
        await _publishConversations(rpcConvos, me);
        return;
      }

      // Fallback: сүүлийн мессежүүдээс partner-уудыг гаргаж авна.
      // NOTE: энэ нь идэвхтэй хэрэглэгчийн хувьд бүрэн бус (RPC-г үзнэ үү).
      final data = await SupabaseService.client
          .from('messages')
          .select(
              '*, sender:profiles!sender_id(id,username,avatar_url,last_seen_at), receiver:profiles!receiver_id(id,username,avatar_url,last_seen_at)')
          .or('sender_id.eq.$me,receiver_id.eq.$me')
          .order('created_at', ascending: false)
          .limit(400)
          .timeout(_longest);
      if (!_active) return;

      final Map<String, Map<String, dynamic>> seen = {};
      final Map<String, int> unread = {};
      for (final msg in (data as List)) {
        final m = msg as Map<String, dynamic>;
        final senderId = m['sender_id'] as String;
        final receiverId = m['receiver_id'] as String;
        final partnerId = senderId == me ? receiverId : senderId;
        // Зөвхөн НАДАД ирсэн уншаагүй мессежийг тоолно (Instagram-маяг)
        if (senderId != me && m['is_read'] == false) {
          unread[partnerId] = (unread[partnerId] ?? 0) + 1;
        }
        if (!seen.containsKey(partnerId)) {
          seen[partnerId] = {
            'partner_id': partnerId,
            'partner': senderId == me ? m['receiver'] : m['sender'],
            'last_msg': m['body'] ?? '',
            'created_at': m['created_at'],
            // Өөрийн илгээсэн мессеж миний талд "уншаагүй" гэж тооцогдохгүй
            'is_read': senderId == me ? true : (m['is_read'] ?? true),
            'is_me': senderId == me,
          };
        }
      }
      // Сүүлийн мессеж минийх ч өмнөх ирсэн мессежүүд уншаагүй бол unread
      for (final e in seen.entries) {
        final c = unread[e.key] ?? 0;
        e.value['unread_count'] = c;
        if (c > 0) e.value['is_read'] = false;
      }
      await _publishConversations(seen.values.toList(), me);
    } catch (_) {
      if (!_active) return;
      // Хуучин жагсаалтыг хадгална — алдааг мэдэгдэнэ
      setState(() {
        _loading = false;
        _error = true;
      });
    } finally {
      _loadInFlight = false;
      if (_reloadQueued) {
        _reloadQueued = false;
        unawaited(_load());
      }
    }
  }

  /// Only the newest conversations get a request chip; each check is one
  /// small `get_relationship` RPC, and the lookup stays a bounded key query.
  static const _requestWindow = 40;
  static const _maxRequestChecks = 20;
  int _chipGeneration = 0;

  /// Marks conversations whose first message is still a message request:
  /// `incoming` means I must approve it, `requested` means my request has
  /// not been accepted. Candidates follow the server rule in
  /// `get_relationship`: an incoming row counts only while pending, an
  /// outgoing row counts until accepted (a declined request still reads as
  /// "waiting" in the thread, so the list must not reveal the decline). The
  /// RPC then decides each chip, so the list and the thread always agree.
  /// Runs after the list is shown. Only the newest refresh applies its
  /// result; a failed lookup keeps the chips already shown.
  Future<void> _refreshRequestChips(
      List<Map<String, dynamic>> conversations, String me) async {
    final generation = ++_chipGeneration;
    bool current() =>
        _active &&
        generation == _chipGeneration &&
        identical(_convos, conversations);
    final window = conversations.take(_requestWindow).toList();
    final next = <String, String?>{
      for (final c in conversations) c['partner_id'] as String: null,
    };
    if (window.isNotEmpty) {
      try {
        final ids = window.map((c) => c['partner_id'] as String).join(',');
        // Both branches are primary-key lookups on (requester_id, target_id).
        final rows = await SupabaseService.client
            .from('dm_requests')
            .select('requester_id,target_id,status')
            .or('and(requester_id.eq.$me,target_id.in.($ids)),'
                'and(target_id.eq.$me,requester_id.in.($ids))')
            .timeout(const Duration(seconds: 15));
        final candidates = <String>{};
        for (final row in (rows as List)) {
          if (row is! Map) continue;
          final requester = row['requester_id'];
          final target = row['target_id'];
          final status = row['status'];
          if (requester is! String || target is! String || status is! String) {
            continue;
          }
          if (requester == me && status != 'accepted') {
            candidates.add(target);
          } else if (target == me && status == 'pending') {
            candidates.add(requester);
          }
        }
        if (!current()) return;
        final checks = window
            .map((c) => c['partner_id'] as String)
            .where(candidates.contains)
            .take(_maxRequestChecks)
            .toList();
        final service = DiscoveryService();
        await Future.wait(checks.map((id) async {
          try {
            final state = (await service.relationship(id)).dmState;
            next[id] =
                state == 'incoming' || state == 'requested' ? state : null;
          } catch (_) {
            next.remove(id); // One failed check keeps that chip as shown.
          }
        }));
      } catch (_) {
        return; // Request chips are a hint; keep whatever is shown.
      }
    }
    if (!current()) return;
    setState(() {
      for (final c in conversations) {
        final id = c['partner_id'] as String;
        if (!next.containsKey(id)) continue;
        final state = next[id];
        if (state == null) {
          c.remove('dm_request');
        } else {
          c['dm_request'] = state;
        }
      }
    });
  }

  Future<void> _publishConversations(
      List<Map<String, dynamic>> conversations, String ownerId) async {
    var groups = _groups;
    var groupError = false;
    try {
      groups =
          await GroupService.myGroups(ownerId: ownerId).timeout(_longest);
    } catch (_) {
      // A group-service outage must not hide successful direct conversations.
      groupError = true;
    }
    if (!_active) return;
    // Keep the chips shown now until this refresh re-checks them. Taken after
    // the groups await so a correction applied meanwhile is not lost.
    final shownRequests = {
      for (final c in _convos)
        if (c['dm_request'] != null) c['partner_id']: c['dm_request'],
    };
    for (final c in conversations) {
      final shown = shownRequests[c['partner_id']];
      if (shown != null) c['dm_request'] = shown;
    }
    // Pinned chats first; a chat deleted for me stays hidden until a newer
    // message arrives.
    ChatStates state;
    try {
      state = await loadChatStates(ownerId, (rows) {
        if (_active) ref.read(mutedChatsProvider.notifier).absorb(rows);
      });
    } catch (_) {
      // As it was last. When it was never known the load has failed: deleted
      // and archived chats would stand among the others.
      final last = knownChatStates(ownerId);
      if (last == null) rethrow;
      state = last;
    }
    if (!_active) return;
    conversations = [
      for (final c in conversations)
        if (() {
          final hidden = DateTime.tryParse(
              state[c['partner_id']]?['hidden_at'] as String? ?? '');
          final last = DateTime.tryParse(c['created_at'] as String? ?? '');
          return hidden == null || last == null || last.isAfter(hidden);
        }())
          {
            ...c,
            'pinned': state[c['partner_id']]?['pinned_at'] != null,
            'archived': state[c['partner_id']]?['archived_at'] != null,
            'spam': state[c['partner_id']]?['spam_at'] != null,
          },
    ];
    setState(() {
      _groups = groups;
      _place(conversations);
      _loading = false;
      _error = groupError;
    });
    unawaited(_refreshRequestChips(_convos, ownerId));
  }

  /// The list comes with usernames only. For people who never chose one
  /// ("sr6rbkd4yk") their own name is looked up and shown instead.
  Future<void> _nameUnnamed(List<Map<String, dynamic>> conversations) async {
    final unnamed = {
      for (final c in conversations)
        if (UserProfile.isPlaceholderUsername(
            (c['partner'] as Map)['username'] as String?))
          c['partner_id'] as String: c['partner'] as Map<String, dynamic>
    };
    if (unnamed.isEmpty) return;
    try {
      final rows = await SupabaseService.client
          .from('profiles')
          .select('id, full_name')
          .inFilter('id', unnamed.keys.toList())
          .timeout(const Duration(seconds: 8));
      for (final row in rows) {
        final partner = unnamed[row['id']];
        partner?['username'] = UserProfile.nameToShow(
            partner['username'] as String?, row['full_name'] as String?);
      }
    } catch (_) {
      // The username is shown until the next refresh.
    }
  }

  /// dm_conversations RPC-ээр нэг яриа тутам нэг мөр авна (unread count-той).
  /// Зөвшөөрөгдсөн хуучин missing-RPC тохиолдолд л null/fallback буцаана.
  Future<List<Map<String, dynamic>>?> _loadViaRpc(String me) async {
    try {
      final rows = await SupabaseService.client
          .rpc('dm_conversations')
          .timeout(_longest);
      final list = (rows as List).cast<Map<String, dynamic>>();
      final conversations = <Map<String, dynamic>>[];
      final partners = <String>{};
      for (final r in list) {
        final partnerId = r['partner_id'];
        final senderId = r['last_sender_id'];
        final lastAt = r['last_at'];
        final unread = r['unread_count'];
        const requiredFields = {
          'partner_id',
          'partner_username',
          'partner_avatar_url',
          'partner_last_seen_at',
          'last_body',
          'last_at',
          'last_sender_id',
          'unread_count',
        };
        if (!requiredFields.every(r.containsKey) ||
            partnerId is! String ||
            !_userIdPattern.hasMatch(partnerId) ||
            !partners.add(partnerId) ||
            senderId is! String ||
            (senderId != me && senderId != partnerId) ||
            lastAt is! String ||
            DateTime.tryParse(lastAt) == null ||
            unread is! int ||
            unread < 0 ||
            (r['partner_username'] != null &&
                r['partner_username'] is! String) ||
            (r['partner_avatar_url'] != null &&
                r['partner_avatar_url'] is! String) ||
            (r['last_body'] != null && r['last_body'] is! String) ||
            (r['partner_last_seen_at'] != null &&
                (r['partner_last_seen_at'] is! String ||
                    DateTime.tryParse(r['partner_last_seen_at'] as String) ==
                        null))) {
          throw const FormatException('Invalid conversation RPC response.');
        }
        conversations.add({
          'partner_id': partnerId,
          'partner': {
            'id': partnerId,
            'username': r['partner_username'] ?? 'User',
            'avatar_url': r['partner_avatar_url'],
            'last_seen_at': r['partner_last_seen_at'],
          },
          'last_msg': r['last_body'] ?? '',
          'created_at': lastAt,
          'is_me': senderId == me,
          'unread_count': unread,
          'is_read': unread == 0,
        });
      }
      await _nameUnnamed(conversations);
      return conversations;
    } catch (error) {
      if (canUseLegacyRpcFallback(error, rpcName: 'dm_conversations')) {
        return null;
      }
      rethrow;
    }
  }

  // Хэсгийн гарчиг — sectionLabel + баруун талд neonCyan тоолуур
  Widget _sectionHeader(String t, {String? trailing, double top = 24}) =>
      Padding(
          padding: EdgeInsets.fromLTRB(20, top, 20, 10),
          child: Row(children: [
            Expanded(
              child: Text(t,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.labelLg.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 16)),
            ),
            if (trailing != null)
              Text(trailing,
                  style: AppTextStyles.bodySm.copyWith(
                      color: AppColors.neonCyan, fontWeight: FontWeight.w600)),
          ]));

  Future<void> _newGroup() async {
    // Sheet нь {id, name} буцаана — нэрийг refetch хүлээлгүйгээр шууд дамжуулна
    if (!_active || _groupSheetOpen) return;
    _groupSheetOpen = true;
    final res = await showCreateGroupSheet(context);
    _groupSheetOpen = false;
    if (res != null && mounted && _active) {
      final gid = res['id'];
      if (gid == null) return;
      final name = res['name'];
      _load();
      context
          .push(
              '/group/$gid${name != null && name.isNotEmpty ? '?name=${Uri.encodeComponent(name)}' : ''}')
          .then((_) {
        if (_active) _reloadLive();
      });
    }
  }

  /// The rows on screen: the main list, the folder that is open, and every
  /// chat (those put away too) while searching.
  List<Map<String, dynamic>> get _filtered {
    if (_search.isEmpty) {
      return switch (_open) {
        _Folder.archive => _archived,
        _Folder.spam => _spam,
        null => _convos,
      };
    }
    final query = _search.toLowerCase();
    return [..._convos, ..._archived, ..._spam].where((c) {
      final partner = c['partner'] as Map?;
      final username = partner?['username'] as String? ?? '';
      return username.toLowerCase().contains(query) ||
          shownBody(c['last_msg'] as String? ?? '')
              .toLowerCase()
              .contains(query);
    }).toList();
  }

  List<Map<String, dynamic>> get _filteredGroups {
    final query = _search.trim().toLowerCase();
    if (query.isEmpty) {
      return switch (_open) {
        _Folder.archive => const [],
        _Folder.spam => _groups.where(_isSpam).toList(),
        null => _groups.where((g) => !_isSpam(g)).toList(),
      };
    }
    return _groups
        .where((g) =>
            (g['name'] as String? ?? '').toLowerCase().contains(query) ||
            shownBody(g['last_msg'] as String? ?? '')
                .toLowerCase()
                .contains(query))
        .toList();
  }

  /// Messenger-style switch for "show when I am active", next to the title
  /// (the same setting as Settings → Идэвх харагдах эсэх).
  Future<void> _toggleActivity() async {
    final next = !ref.read(userSettingsProvider).activity;
    try {
      await ref.read(userSettingsProvider.notifier).setActivity(next);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: Text(next
                ? tr('Идэвхтэй төлөв асаалттай: бусад таныг онлайн гэж харна')
                : tr('Идэвхтэй төлөв унтарсан: таныг онлайн гэж харуулахгүй'))));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(tr('Тохиргоо хадгалж чадсангүй'))));
    }
  }

  /// People who are not among the chats found, or [empty] when there are
  /// none (and when nothing is being searched).
  Widget _peopleOr(Widget? empty) => _search.isEmpty || widget.ownerId == null
      ? empty ?? const SizedBox.shrink()
      : PeopleToWrite(
          query: _search,
          ownerId: widget.ownerId!,
          exclude: {for (final c in _filtered) c['partner_id'] as String},
          empty: empty,
          onReturn: _reloadLive);

  @override
  Widget build(BuildContext context) {
    final unreadCount = _convos.where((c) => c['is_read'] == false).length +
        (ref.watch(groupStatesProvider).valueOrNull?.values ?? const [])
            .where((g) => g.unread > 0 && !g.muted)
            .length;
    // Filtered once for this build, not at every place it is asked for.
    final filtered = _filtered;
    final filteredGroups = _filteredGroups;
    final open = _open;
    final spamCount = _spam.length + _groups.where(_isSpam).length;

    final page = Scaffold(
      backgroundColor: AppColors.bgBase,
      body: SafeArea(
          bottom: false,
          child: Column(children: [
        // ── Header — том "Чат" гарчиг + шилэн дугуй үйлдлүүд ──
        NightOwlAtmosphere(
            child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 14),
          child: Row(children: [
            if (context.canPop()) ...[
              GlassIconButton(
                  icon: AppIcons.back,
                  iconSize: 24,
                  tooltip: tr('Буцах'),
                  onTap: () => context.pop()),
              const SizedBox(width: 8),
            ],
            Expanded(
                child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // Instagram Direct: one compact bold title, no tagline.
                Text(tr('Мессеж'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.h2.copyWith(
                        fontWeight: FontWeight.w800, letterSpacing: -0.3)),
                if (unreadCount > 0)
                  Text(tr('{0} шинэ', [unreadCount]),
                      style: AppTextStyles.bodySm.copyWith(
                          color: AppColors.accentText,
                          fontWeight: FontWeight.w600,
                          fontSize: 12)),
              ],
            )),
            if (ref.watch(userSettingsProvider).loaded)
              _ActivityPill(
                  active: ref.watch(userSettingsProvider).activity,
                  onTap: _toggleActivity),
            const SizedBox(width: 8),
            GlassIconButton(
                icon: Icons.edit_square,
                iconSize: 21,
                tooltip: tr('Групп чат үүсгэх'),
                onTap: _newGroup),
          ]),
        )),

        // ── Search — апп даяарх нэгдсэн шилэн pill талбар (48) ──
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: SearchField(
              controller: _searchCtrl,
              onChanged: (v) => setState(() => _search = v.trim()),
              hint: tr('Нэр эсвэл мессежээр хайх')),
        ),
        const SizedBox(height: 4),

        // ── Бүх контент НЭГ scroll дотор — notes rail + шилэн section картууд ──
        Expanded(
            child: RefreshIndicator(
          color: AppColors.accentText,
          backgroundColor: AppColors.bgElevated,
          onRefresh: _load,
          // Every chat is a child of this list itself, so only the rows on
          // screen are built (and only their pictures asked for), however
          // many chats there are.
          child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              // Scrolling through what was found puts the keyboard away.
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                // Notes / online rail — контенттой хамт гүйлгэгдэнэ (Instagram-маяг)
                if (_search.isEmpty && open != null)
                  _FolderHeader(
                      folder: open,
                      count: open == _Folder.spam
                          ? spamCount
                          : _archived.length,
                      onBack: () => setState(() => _folder = null))
                else if (_search.isEmpty) ...[
                  // Notes rail sits right under search, no heading
                  // (Instagram Direct); pull down to refresh.
                  // One rail: the "Яг Одоо" camera and unopened instants,
                  // then the notes.
                  const SizedBox(height: 6),
                  NotesRow(
                      key: _notesKey, leading: const InstantsRow(inline: true)),
                ] else
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 4),
                    child: Text(tr('Хайлтын илэрц'), style: AppTextStyles.h3),
                  ),
                // Groups I am asked to join: answered here, also by somebody
                // who has no chat yet.
                if (_search.isEmpty && open == null)
                  GroupInvitesSection(onJoined: _reloadLive),
                if (_error && (_convos.isNotEmpty || _groups.isNotEmpty))
                  _RefreshError(onRetry: _load),
                if (_loading) ...[
                  // The words are known already: they do not move later.
                  if (_search.isEmpty && open == null)
                    _sectionHeader(tr('Мессежүүд'), top: 12),
                  const _ListSkeleton()
                ] else if (_error && _convos.isEmpty && _groups.isEmpty)
                  ConstrainedBox(
                      constraints: BoxConstraints(
                          minHeight: MediaQuery.of(context).size.height * 0.4),
                      child: _ErrorState(onRetry: _load))
                else if (filtered.isEmpty &&
                    filteredGroups.isEmpty &&
                    (_archived.isEmpty && spamCount == 0 ||
                        _search.isNotEmpty))
                  _peopleOr(ConstrainedBox(
                      constraints: BoxConstraints(
                          minHeight: MediaQuery.of(context).size.height * 0.45),
                      child: _EmptyState(
                          isSearching: _search.isNotEmpty,
                          onClearSearch: () {
                            _searchCtrl.clear();
                            setState(() => _search = '');
                          })))
                else ...[
                  if (filteredGroups.isNotEmpty) ...[
                    _sectionHeader(tr('Групп чат'),
                        trailing: '${filteredGroups.length}'),
                    for (final g in filteredGroups)
                      _GroupTile(
                          key: ValueKey('group-${g['id']}'),
                          group: g,
                          onChanged: _reloadLive),
                  ],
                  if (_search.isEmpty && open == null) ...[
                    if (_archived.isNotEmpty)
                      _FolderRow(
                          folder: _Folder.archive,
                          count: _archived.length,
                          unread: _archived
                              .where((c) => c['is_read'] == false)
                              .length,
                          onTap: () =>
                              setState(() => _folder = _Folder.archive)),
                    if (spamCount > 0)
                      _FolderRow(
                          folder: _Folder.spam,
                          count: spamCount,
                          onTap: () => setState(() => _folder = _Folder.spam)),
                  ],
                  if (filtered.isNotEmpty) ...[
                    if (open == null || _search.isNotEmpty)
                      _sectionHeader(tr('Мессежүүд'), top: 12),
                    for (final c in filtered)
                      _ConvoTile(
                          key: ValueKey(c['partner_id']),
                          convo: c,
                          ownerId: widget.ownerId!,
                          onChanged: _reloadLive,
                          onLocalState: _applyLocalChatState),
                  ],
                  if (_search.isNotEmpty) _peopleOr(null),
                ],
                const SizedBox(height: 16),
              ]),
        )),
      ])),
    );
    return Router.maybeOf(context) == null
        ? page
        : BackButtonListener(onBackButtonPressed: _back, child: page);
  }
}

/// Сүүлийн 2 минутад идэвхтэй байсан бол online гэж үзнэ
bool _isOnline(String? lastSeenIso) {
  if (lastSeenIso == null) return false;
  final t = DateTime.tryParse(lastSeenIso);
  if (t == null) return false;
  return DateTime.now().toUtc().difference(t.toUtc()).inMinutes < 2;
}

class _ConvoTile extends StatefulWidget {
  final Map<String, dynamic> convo;
  final VoidCallback onChanged;
  final void Function(String partnerId,
      {bool? pinned, bool hide, bool? archived, bool? spam})? onLocalState;
  final String ownerId;
  const _ConvoTile(
      {super.key,
      required this.convo,
      required this.ownerId,
      required this.onChanged,
      this.onLocalState});

  @override
  State<_ConvoTile> createState() => _ConvoTileState();
}

class _ConvoTileState extends State<_ConvoTile> {
  Map<String, dynamic> get convo => widget.convo;
  String get ownerId => widget.ownerId;
  VoidCallback get onChanged => widget.onChanged;
  bool _readInFlight = false;
  bool _opening = false;
  bool get _active => mounted && SupabaseService.currentUser?.id == ownerId;

  Future<void> _openThread(String partnerId) async {
    if (!_active || _opening) return;
    _opening = true;
    // The list's own reload. A row is built only while it is near the
    // screen, so it may be gone by the time the chat closes; the list is
    // reloaded all the same (it looks at the account itself).
    final reload = onChanged;
    if (convo['partner'] case final Map who when who['username'] is String) {
      DmThreadScreen.introduce(
          ownerId, partnerId, {...who.cast<String, dynamic>(), 'id': partnerId});
    }
    await context.push('/dm/$partnerId');
    _opening = false;
    if (SupabaseService.currentUser?.id != ownerId) return;
    reload();
  }

  // Партнёроос ирсэн мессежийг уншсан/уншаагүй болгоно
  Future<void> _setRead(
      BuildContext context, String partnerId, bool read) async {
    if (!context.mounted || !_active || _readInFlight) return;
    setState(() => _readInFlight = true);
    final me = ownerId;
    try {
      if (read) {
        await SupabaseService.client
            .from('messages')
            .update({'is_read': true})
            .eq('sender_id', partnerId)
            .eq('receiver_id', me)
            .eq('is_read', false);
      } else {
        await markChatUnread(me: me, partner: partnerId);
      }
    } catch (_) {
      if (context.mounted && _active) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('Амжилтгүй боллоо. Дахин оролдоно уу.'),
                style: const TextStyle(color: Colors.white)),
            backgroundColor: AppColors.dangerFill));
      }
    } finally {
      if (_active) setState(() => _readInFlight = false);
    }
  }

  Future<void> _chatState(BuildContext context, String partnerId,
      {bool? pinned, bool hide = false}) async {
    try {
      await SupabaseService.client.rpc('set_chat_state', params: {
        'p_partner': partnerId,
        'p_pinned': pinned,
        'p_hide': hide,
      }).timeout(const Duration(seconds: 10));
      noteChatState(ownerId, partnerId, pinned: pinned, hide: hide);
      if (hide) DmThreadScreen.forget(ownerId, partnerId);
      if (!_active) return;
      widget.onLocalState?.call(partnerId, pinned: pinned, hide: hide);
      onChanged();
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              e.toString().contains('Pin limit')
                  ? tr('Дээд тал нь 3 чат pin хийж болно.')
                  : tr('Амжилтгүй боллоо. Дахин оролдоно уу.'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    }
  }

  Future<void> _archive(
      BuildContext context, String partnerId, bool archived) async {
    try {
      await SupabaseService.client.rpc('archive_chat', params: {
        'p_partner': partnerId,
        'p_archived': archived,
      }).timeout(const Duration(seconds: 10));
      noteChatState(ownerId, partnerId, archived: archived);
      if (!_active) return;
      widget.onLocalState?.call(partnerId, archived: archived);
      onChanged();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: Text(archived
                ? tr('Чатыг архивлалаа. Жагсаалтын "Архивласан чат"-аас олно.')
                : tr('Чатыг архиваас гаргалаа')),
            duration: const Duration(seconds: 3)));
    } catch (_) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Амжилтгүй боллоо. Дахин оролдоно уу.'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    }
  }

  Future<void> _spam(BuildContext context, String partnerId, bool spam) async {
    try {
      await SupabaseService.client.rpc('spam_chat', params: {
        'p_partner': partnerId,
        'p_spam': spam,
      }).timeout(const Duration(seconds: 10));
      noteChatState(ownerId, partnerId, spam: spam);
      if (!_active) return;
      widget.onLocalState?.call(partnerId, spam: spam);
      onChanged();
      if (context.mounted) _toldSpam(context, spam);
    } catch (_) {
      if (context.mounted) _toldFailed(context);
    }
  }

  /// No push and no chime for this person's messages (they still arrive).
  Future<void> _mute(BuildContext context, String partnerId, bool muted) async {
    final ok = await ProviderScope.containerOf(context, listen: false)
        .read(mutedChatsProvider.notifier)
        .setMuted(partnerId, muted);
    if (!context.mounted || !_active) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(ok
          ? SnackBar(
              content: Text(muted
                  ? tr('Энэ чатын мэдэгдлийг хаалаа. Мессеж нь ирсээр байна.')
                  : tr('Энэ чатын мэдэгдлийг нээлээ')),
              duration: const Duration(seconds: 3))
          : SnackBar(
              content: Text(tr('Амжилтгүй боллоо. Дахин оролдоно уу.'),
                  style: const TextStyle(color: Colors.white)),
              backgroundColor: AppColors.dangerFill));
  }

  void _showOptions(
      BuildContext context, String partnerId, String username, bool isRead) {
    if (!_active || _readInFlight) return;
    final blocked = ProviderScope.containerOf(context, listen: false)
            .read(blockedIdsProvider)
            .valueOrNull
            ?.contains(partnerId) ??
        false;
    // Root navigator дээр нээгдэж dock-ийг бүрхэнэ (DS-02). Sheet-ийг зөвхөн
    // өөрийнх нь sheetCtx-ээр хаана; дараагийн үйлдэл нь мөрийн context-оор.
    showAppSheet<void>(
      context: context,
      builder: (sheetCtx) => SafeArea(
          // The theme's drag handle (showDragHandle) is the grabber. Long
          // menus scroll instead of running off a small screen.
          child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.75),
              child: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                AppSheetHeader(title: username.replaceAll('@', '')),
                if (!isRead)
                  _OptTile(
                      icon: Icons.mark_chat_read_outlined,
                      label: tr('Уншсан болгох'),
                      onTap: () async {
                        Navigator.pop(sheetCtx);
                        await _setRead(context, partnerId, true);
                        if (context.mounted && _active) onChanged();
                      })
                else if (!blocked)
                  _OptTile(
                      icon: Icons.mark_chat_unread_outlined,
                      label: tr('Уншаагүй болгох'),
                      onTap: () async {
                        Navigator.pop(sheetCtx);
                        await _setRead(context, partnerId, false);
                        if (context.mounted && _active) onChanged();
                      }),
                _OptTile(
                    icon: AppIcons.message,
                    label: tr('Чат нээх'),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      if (context.mounted && _active) {
                        _openThread(partnerId);
                      }
                    }),
                _OptTile(
                    icon: AppIcons.profile,
                    label: tr('Профайл харах'),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      if (context.mounted && _active) {
                        context.push('/creator/$partnerId');
                      }
                    }),
                if (convo['archived'] != true && convo['spam'] != true)
                  _OptTile(
                      icon: convo['pinned'] == true
                          ? Icons.push_pin_outlined
                          : Icons.push_pin_rounded,
                      label: convo['pinned'] == true
                          ? tr('Pin-ийг болиулах')
                          : tr('Дээр pin хийх'),
                      onTap: () async {
                        Navigator.pop(sheetCtx);
                        await _chatState(context, partnerId,
                            pinned: convo['pinned'] != true);
                      }),
                _SpamTile(
                    spam: convo['spam'] == true,
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _spam(context, partnerId, convo['spam'] != true);
                    }),
                // What is among the spam is quiet and put away already.
                if (convo['spam'] != true) ...[
                  _OptTile(
                      key: const ValueKey('chat-archive'),
                      icon: convo['archived'] == true
                          ? Icons.unarchive_outlined
                          : Icons.archive_outlined,
                      label: convo['archived'] == true
                          ? tr('Архиваас гаргах')
                          : tr('Архивлах'),
                      onTap: () async {
                        Navigator.pop(sheetCtx);
                        await _archive(
                            context, partnerId, convo['archived'] != true);
                      }),
                  Builder(builder: (_) {
                    final muted =
                        ProviderScope.containerOf(context, listen: false)
                            .read(mutedChatsProvider)
                            .contains(partnerId);
                    return _OptTile(
                        key: const ValueKey('chat-mute'),
                        icon: muted
                            ? Icons.notifications_active_outlined
                            : Icons.notifications_off_outlined,
                        label: muted ? tr('Мэдэгдлийг нээх') : tr('Мэдэгдлийг хаах'),
                        onTap: () async {
                          Navigator.pop(sheetCtx);
                          await _mute(context, partnerId, !muted);
                        });
                  }),
                ],
                _OptTile(
                    icon: Icons.delete_outline_rounded,
                    label: tr('Чатыг устгах'),
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      final ok = await showDialog<bool>(
                        context: context,
                        builder: (d) => AlertDialog(
                          backgroundColor: AppColors.bgElevated,
                          title:
                              Text(tr('Чатыг устгах уу?'), style: AppTextStyles.h3),
                          content: Text(
                              tr('Энэ чат зөвхөн таны жагсаалтаас устана. Нөгөө хүн шинэ мессеж бичвэл дахин гарч ирнэ.')),
                          actions: [
                            TextButton(
                                onPressed: () => Navigator.pop(d, false),
                                child: Text(tr('Болих'))),
                            // Устгах баталгаажуулалт — dangerFill дээр
                            // цагаан (DS-03).
                            FilledButton(
                                onPressed: () => Navigator.pop(d, true),
                                style: FilledButton.styleFrom(
                                    backgroundColor: AppColors.dangerFill,
                                    foregroundColor: Colors.white),
                                child: Text(tr('Устгах'))),
                          ],
                        ),
                      );
                      if (ok == true && context.mounted) {
                        await _chatState(context, partnerId, hide: true);
                      }
                    }),
                // Block, report and mute, as on the profile (Instagram puts
                // them on a chat's long press too).
                _OptTile(
                    key: const ValueKey('chat-block-report'),
                    icon: Icons.block,
                    label: tr('Блоклох, мэдээлэх, дуугүй болгох'),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      if (context.mounted && _active) {
                        showUserOptionsSheet(context,
                            userId: partnerId,
                            username: username.replaceAll('@', ''),
                            onBlocked: onChanged);
                      }
                    }),
                const SizedBox(height: 12),
              ])))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final partner = convo['partner'] as Map?;
    final username = partner?['username'] as String? ?? 'Unknown';
    final avatarUrl = partner?['avatar_url'] as String?;
    final initial = username.replaceAll('@', '').isNotEmpty
        ? username.replaceAll('@', '')[0].toUpperCase()
        : '?';
    final lastMsg = convo['last_msg'] as String? ?? '';
    final isMe = convo['is_me'] as bool? ?? false;
    final isRead = convo['is_read'] as bool? ?? true;
    final unreadCnt = convo['unread_count'] as int? ?? 0;
    final partnerId = convo['partner_id'] as String;
    final time = _ago(convo['created_at'] as String?);
    final request = convo['dm_request'] as String?;

    // Messenger-маягийн мөр: avatar 54 · нэр+сүүлийн мессеж · баруун талд цаг+badge
    return Semantics(
        button: true,
        label: [
          request == 'incoming'
              ? tr('Мессежийн хүсэлт, таны зөвшөөрлийг хүлээж байна')
              : request == 'requested'
                  ? tr('Илгээсэн мессежийн хүсэлт, хариу хүлээж байна')
                  : tr('Яриа'),
          if (!isRead) tr('уншаагүй'),
        ].join(', '),
        // Уншаагүй яриаг тод нэр, accent цаг, тоон тэмдэг хэлнэ — мөрийг
        // бүтнээр нь будсан зурвас байхгүй.
        child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => _openThread(partnerId),
              onLongPress: () =>
                  _showOptions(context, partnerId, username, isRead),
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
                child: Row(children: [
                  Stack(children: [
                    AppAvatar(imageUrl: avatarUrl, initial: initial, size: 56),
                    // Ногоон цэг зөвхөн онлайн үед (офлайн хүн бүр дээр саарал
                    // цэг тавихгүй).
                    if (_isOnline(partner?['last_seen_at'] as String?))
                      Positioned(
                          bottom: 1,
                          right: 1,
                          child: Container(
                              width: 15,
                              height: 15,
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: AppColors.success,
                                  // Суурийн өнгөтэй цагираг цэгийг зургаас салгана
                                  border: Border.all(
                                      color: AppColors.bgBase, width: 2.5)))),
                  ]),
                  const SizedBox(width: 14),
                  // Нэр + сүүлийн мессеж (1 мөр)
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        LayoutBuilder(
                            builder: (context, constraints) => Row(children: [
                                  Flexible(
                                      child: Text(username,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTextStyles.labelLg.copyWith(
                                              fontSize: 15,
                                              fontWeight: isRead
                                                  ? FontWeight.w600
                                                  : FontWeight.w700))),
                                  if (convo['pinned'] == true) ...[
                                    const SizedBox(width: 4),
                                    Icon(Icons.push_pin_rounded,
                                        size: 13,
                                        semanticLabel: tr('Pin хийсэн'),
                                        color: AppColors.textTertiary),
                                  ],
                                  Consumer(
                                      builder: (context, ref, _) => ref
                                              .watch(mutedChatsProvider)
                                              .contains(partnerId)
                                          ? Padding(
                                              padding: const EdgeInsets.only(
                                                  left: 4),
                                              child:
                                                  Icon(
                                                      Icons
                                                          .notifications_off_rounded,
                                                      key: ValueKey(
                                                          'chat-muted-$partnerId'),
                                                      size: 13,
                                                      semanticLabel:
                                                          tr('Мэдэгдэл хаасан'),
                                                      color: AppColors
                                                          .textTertiary))
                                          : const SizedBox.shrink()),
                                  Consumer(
                                      builder: (context, ref, _) => ref
                                                  .watch(blockedIdsProvider)
                                                  .valueOrNull
                                                  ?.contains(partnerId) ??
                                              false
                                          ? Padding(
                                              padding: const EdgeInsets.only(
                                                  left: 4),
                                              child: Icon(Icons.block,
                                                  key: ValueKey(
                                                      'chat-blocked-$partnerId'),
                                                  size: 13,
                                                  semanticLabel:
                                                      tr('Блоклосон'),
                                                  color: AppColors.danger))
                                          : const SizedBox.shrink()),
                                  if (request == 'incoming' ||
                                      request == 'requested') ...[
                                    const SizedBox(width: 6),
                                    // The tile's label already says it is a
                                    // request; the chip takes at most ~45% so
                                    // the name always stays readable.
                                    ConstrainedBox(
                                        constraints: BoxConstraints(
                                            maxWidth:
                                                constraints.maxWidth * .45),
                                        child: ExcludeSemantics(
                                            child: _RequestChip(
                                                incoming:
                                                    request == 'incoming'))),
                                  ],
                                ])),
                        const SizedBox(height: 5),
                        Text.rich(
                            _lastWords(ScreenCache.key(ownerId, partnerId),
                                '${isMe ? tr('Та: ') : ''}${shownBody(lastMsg)}'),
                            maxLines: 1,
                            style: AppTextStyles.bodySm.copyWith(
                                color: isRead
                                    ? AppColors.textSecondary
                                    : AppColors.textPrimary,
                                fontWeight: isRead
                                    ? AppTextStyles.reading
                                    : FontWeight.w600),
                            overflow: TextOverflow.ellipsis),
                      ])),
                  const SizedBox(width: 10),
                  // Баруун багана: цаг (micro) + unread gradient badge 20
                  Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text(time,
                        style: AppTextStyles.bodyXs.copyWith(
                            fontSize: 12,
                            color: isRead
                                ? AppColors.textSecondary
                                : AppColors.accentText,
                            fontWeight: isRead
                                ? AppTextStyles.reading
                                : FontWeight.w600)),
                    const SizedBox(height: 5),
                    if (!isRead)
                      Container(
                          constraints:
                              const BoxConstraints(minWidth: 24, minHeight: 24),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 6, vertical: 3),
                          decoration: BoxDecoration(
                              borderRadius: AppRadii.pillR,
                              gradient: AppColors.accentGradient),
                          alignment: Alignment.center,
                          child: Text(
                              unreadCnt > 9
                                  ? '9+'
                                  : '${unreadCnt > 0 ? unreadCnt : 1}',
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700)))
                    else
                      const SizedBox(height: 20),
                  ]),
                ]),
              ),
            )));
  }

  // Монгол товч хугацаа — notes_row-ийн хэв маягтай нийцүүлэв
  String _ago(String? iso) {
    if (iso == null) return '';
    final t = DateTime.tryParse(iso);
    if (t == null) return '';
    final d = DateTime.now().toUtc().difference(t.toUtc());
    if (d.inMinutes < 1) return tr('сая');
    if (d.inMinutes < 60) return tr('{0}м', [d.inMinutes]);
    if (d.inHours < 24) return tr('{0}ц', [d.inHours]);
    if (d.inDays < 7) return tr('{0}ө', [d.inDays]);
    return tr('{0}дх', [(d.inDays / 7).floor()]);
  }
}

/// Small pill next to the partner's name while a message request is open.
class _RequestChip extends StatelessWidget {
  final bool incoming;
  const _RequestChip({required this.incoming});

  @override
  Widget build(BuildContext context) => Container(
      key: ValueKey(incoming ? 'dm-request-incoming' : 'dm-request-outgoing'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      // Frameless: an open request is tinted with the accent, a sent one sits
      // on a quiet tone. Text keeps the theme's primary/secondary colours
      // (contrast-safe in both themes).
      decoration: BoxDecoration(
          borderRadius: AppRadii.pillR,
          color: incoming
              ? AppColors.accentStart.withValues(alpha: .16)
              : AppColors.quiet),
      child: Text(incoming ? tr('Хүсэлт') : tr('Хүлээгдэж буй'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppTextStyles.bodyXs.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color:
                  incoming ? AppColors.textPrimary : AppColors.textSecondary)));
}

class _OptTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _OptTile(
      {super.key,
      required this.icon,
      required this.label,
      required this.onTap});
  @override
  Widget build(BuildContext context) => ListTile(
        leading: SculptedIcon(icon, color: AppColors.textSecondary, size: 22),
        title: Text(label,
            style: AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary)),
        onTap: onTap,
      );
}

/// Puts a chat among the spam or takes it back.
class _SpamTile extends StatelessWidget {
  final bool spam;
  final VoidCallback onTap;
  const _SpamTile({required this.spam, required this.onTap});

  @override
  Widget build(BuildContext context) => _OptTile(
      key: const ValueKey('chat-spam'),
      icon: spam ? Icons.inbox_outlined : Icons.report_gmailerrorred_rounded,
      label: spam ? tr('Спамаас гаргах') : tr('Спам руу оруулах'),
      onTap: onTap);
}

void _toldSpam(BuildContext context, bool spam) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(
      content: Text(spam
          ? tr('Спам руу орууллаа. Мэдэгдэл ирэхгүй. Жагсаалтын "Спам"-аас олно.')
          : tr('Чатыг спамаас гаргалаа')),
      duration: const Duration(seconds: 3)));

void _toldFailed(BuildContext context) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr('Амжилтгүй боллоо. Дахин оролдоно уу.'),
            style: const TextStyle(color: Colors.white)),
        backgroundColor: AppColors.dangerFill));

class _EmptyState extends StatelessWidget {
  final bool isSearching;
  final VoidCallback onClearSearch;
  const _EmptyState({required this.isSearching, required this.onClearSearch});

  @override
  Widget build(BuildContext context) => states.EmptyState(
        icon: isSearching ? Icons.search_off_rounded : AppIcons.message,
        title: isSearching ? tr('Тохирох мессеж олдсонгүй') : tr('Мессеж алга байна'),
        subtitle: isSearching
            ? tr('Хэрэглэгчийн нэр эсвэл мессежийн өөр үгээр хайгаарай.')
            : tr('Найзаа хайж, профайлаас нь мессеж бичээрэй.'),
        action: TextButton.icon(
          onPressed:
              isSearching ? onClearSearch : () => context.push('/search'),
          icon: Icon(isSearching ? AppIcons.close : AppIcons.search, size: 20),
          label: Text(isSearching ? tr('Хайлтыг цэвэрлэх') : tr('Хүн хайх')),
        ),
      );
}

/// Сүлжээний алдааны төлөв — retry товчтой
class _ErrorState extends StatelessWidget {
  final VoidCallback onRetry;
  const _ErrorState({required this.onRetry});
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
            padding: const EdgeInsets.all(24),
            child: OwlLoading(
                size: 56,
                state: OwlLoadingState.error,
                message: tr('Ачаалж чадсангүй'),
                detail: tr('Холболтоо шалгаад дахин оролдоорой.'),
                onRetry: onRetry)),
      );
}

/// Сэргээх хүсэлт бүтэлгүйтсэн ч өмнөх яриануудыг ашиглах боломжтой.
class _RefreshError extends StatelessWidget {
  final VoidCallback onRetry;
  const _RefreshError({required this.onRetry});

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Container(
          margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
          decoration: BoxDecoration(
              color: AppColors.bgSurface, borderRadius: AppRadii.mdR),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.cloud_off_outlined,
                size: 20, color: AppColors.textSecondary),
            const SizedBox(width: 10),
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(tr('Шинэчилж чадсангүй'), style: AppTextStyles.labelLg),
                  const SizedBox(height: 3),
                  Text(tr('Өмнөх ярианууд хэвээр байна.'),
                      style: AppTextStyles.bodySm),
                  TextButton(
                      onPressed: onRetry,
                      child: Text(tr('Дахин оролдох'),
                          style: AppTextStyles.btnSm
                              .copyWith(color: AppColors.accentText))),
                ])),
          ]),
        ),
      );
}

/// Ачааллах skeleton — жагсаалттай ижил хавтгай хэлбэр: avatar + 2 мөр, 6 tile
class _ListSkeleton extends StatelessWidget {
  const _ListSkeleton();
  @override
  // The pulsing rows alone say "loading" (a spinner and a caption on top of
  // them read as two loaders); screen readers get the words.
  Widget build(BuildContext context) => Semantics(
        label: tr('Яриануудыг ачаалж байна'),
        liveRegion: true,
        child: SkeletonPulse(
            child: Column(children: [
          for (var i = 0; i < 6; i++) const _SkeletonTile(),
        ])),
      );
}

class _SkeletonTile extends StatelessWidget {
  const _SkeletonTile();
  @override
  // The measures of a real row (picture 56, gap 14, 9 above and below), so
  // the list does not shift when the chats take the skeleton's place.
  Widget build(BuildContext context) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
      child: Row(children: [
        Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
                shape: BoxShape.circle, color: AppColors.bgSurface)),
        const SizedBox(width: 14),
        Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
              height: 12,
              width: 130,
              decoration: BoxDecoration(
                  color: AppColors.bgSurface,
                  borderRadius: BorderRadius.circular(6))),
          const SizedBox(height: 8),
          Container(
              height: 10,
              decoration: BoxDecoration(
                  color: AppColors.bgSurface,
                  borderRadius: BorderRadius.circular(5))),
        ])),
      ]));
}

/// Групп чатын мөр
class _GroupTile extends ConsumerStatefulWidget {
  final Map<String, dynamic> group;
  final VoidCallback onChanged;
  const _GroupTile({super.key, required this.group, required this.onChanged});

  @override
  ConsumerState<_GroupTile> createState() => _GroupTileState();
}

class _GroupTileState extends ConsumerState<_GroupTile> {
  Map<String, dynamic> get group => widget.group;

  // A second tap while the chat is opening would open it twice, one page
  // on top of the other (the rows of people have the same guard).
  bool _opening = false;

  Future<void> _open(String name) async {
    if (_opening) return;
    _opening = true;
    final reload = widget.onChanged;
    try {
      await context
          .push('/group/${group['id']}?name=${Uri.encodeComponent(name)}');
    } finally {
      _opening = false;
    }
    reload();
  }

  Future<void> _ask(Future<void> Function() change, {bool? spam}) async {
    try {
      await change();
      if (!mounted) return;
      if (spam != null) _toldSpam(context, spam);
      widget.onChanged();
    } catch (_) {
      if (mounted) _toldFailed(context);
    }
  }

  void _showOptions(String name, GroupState? state) {
    final id = group['id'] as String;
    final muted = state?.muted ?? false, spam = state?.spam ?? false;
    showAppSheet<void>(
        context: context,
        builder: (sheetCtx) => SafeArea(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              AppSheetHeader(title: name),
              _OptTile(
                  icon: AppIcons.message,
                  label: tr('Чат нээх'),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _open(name);
                  }),
              _SpamTile(
                  spam: spam,
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _ask(() => GroupService.spam(id, !spam), spam: !spam);
                  }),
              if (!spam)
                _OptTile(
                    key: const ValueKey('chat-mute'),
                    icon: muted
                        ? Icons.notifications_active_outlined
                        : Icons.notifications_off_outlined,
                    label:
                        muted ? tr('Мэдэгдлийг нээх') : tr('Мэдэгдлийг хаах'),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _ask(() => GroupService.mute(id, !muted));
                    }),
              const SizedBox(height: 12),
            ])));
  }

  @override
  Widget build(BuildContext context) {
    final name = group['name'] as String? ?? tr('Групп');
    final last = group['last_msg'] as String?;
    final me = SupabaseService.currentUser?.id;
    final sender = group['last_sender_id'] == me
        ? tr('Та')
        : (group['last_sender'] as String?)?.replaceAll('@', '');
    final state =
        ref.watch(groupStatesProvider).valueOrNull?[group['id'] as String];
    final unread = state?.unread ?? 0, muted = state?.muted ?? false;
    // Convo мөртэй ижил бүтэц — ДАВХАРЛАСАН групп avatar (stacked) + chevron
    return InkWell(
      onTap: () => _open(name),
      onLongPress: () => _showOptions(name, state),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        child: Row(children: [
          // Stacked avatar — ард гишүүний дугуй, урд gradient групп дугуй
          if (group['photo_path'] case final String photo)
            GroupAvatar(photo: photo, size: 54)
          else
          SizedBox(
              width: 54,
              height: 54,
              child: Stack(children: [
                Positioned(
                    top: 0,
                    right: 0,
                    child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                            shape: BoxShape.circle, color: AppColors.bgSurface),
                        child: SculptedIcon(Icons.person,
                            size: 17, color: AppColors.textTertiary))),
                Positioned(
                    bottom: 0,
                    left: 0,
                    child: Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: AppColors.accentGradient,
                            border:
                                Border.all(color: AppColors.bgBase, width: 2),
                            boxShadow: AppColors.glowShadow(
                                AppColors.accentStart,
                                blur: 12,
                                offset: const Offset(0, 3))),
                        child: const SculptedIcon(Icons.groups_rounded,
                            color: Colors.white, size: 19, onDark: true))),
              ])),
          const SizedBox(width: 14),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.labelLg
                        .copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 3),
                Text.rich(
                    _lastWords(
                        ScreenCache.key(me, group['id'] as String),
                        last == null
                            ? tr('Группийн яриа эхлүүлээрэй')
                            : sender == null
                                ? shownBody(last)
                                : '$sender: ${shownBody(last)}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTextStyles.bodySm.copyWith(
                        color: unread > 0
                            ? AppColors.textPrimary
                            : AppColors.textSecondary,
                        fontWeight:
                            unread > 0 ? FontWeight.w600 : FontWeight.w400)),
              ])),
          const SizedBox(width: 10),
          if (muted) ...[
            Icon(Icons.notifications_off_outlined,
                size: 16,
                color: AppColors.textTertiary,
                semanticLabel: tr('Мэдэгдэл хаалттай')),
            const SizedBox(width: 6),
          ],
          if (unread > 0)
            Badge(
                key: ValueKey('group-unread-${group['id']}'),
                backgroundColor:
                    muted ? AppColors.textTertiary : AppColors.accentStart,
                textColor: Colors.white,
                largeSize: 20,
                padding: const EdgeInsets.symmetric(horizontal: 7),
                label: Text(unread > 99 ? '99+' : '$unread',
                    semanticsLabel: tr('{0} уншаагүй', [unread])))
          else
            SculptedIcon(AppIcons.forward,
                color: AppColors.textTertiary, size: 20),
        ]),
      ),
    );
  }
}

/// What a chat's row says: words I wrote there and did not send, or [last].
TextSpan _lastWords(String? chat, String last) {
  final draft = chatDraft(chat)?.trim() ?? '';
  return draft.isEmpty
      ? TextSpan(text: last)
      : TextSpan(children: [
          TextSpan(
              text: tr('Ноорог: '),
              style: TextStyle(
                  color: AppColors.danger, fontWeight: FontWeight.w600)),
          TextSpan(text: draft),
        ]);
}

/// Shows and toggles my own active status.
class _ActivityPill extends StatelessWidget {
  final bool active;
  final VoidCallback onTap;
  const _ActivityPill({required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        toggled: active,
        enabled: true,
        label: tr('Идэвхтэй төлөв'),
        child: Tooltip(
          message: active
              ? tr('Идэвхтэй төлөв асаалттай. Дарж унтраана')
              : tr('Идэвхтэй төлөв унтарсан. Дарж асаана'),
          child: InkWell(
            key: const ValueKey('activity-pill'),
            borderRadius: AppRadii.pillR,
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                  color: AppColors.quiet, borderRadius: AppRadii.pillR),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color:
                            active ? AppColors.lime : AppColors.textTertiary)),
                // Narrow screens and large text keep only the dot.
                if (MediaQuery.sizeOf(context).width >= 380 &&
                    MediaQuery.textScalerOf(context).scale(1) <= 1.3) ...[
                  const SizedBox(width: 6),
                  Text(active ? tr('Идэвхтэй') : tr('Нуусан'),
                      style: AppTextStyles.bodyXs.copyWith(
                          color: active
                              ? AppColors.textPrimary
                              : AppColors.textSecondary,
                          fontWeight: FontWeight.w600)),
                ],
              ]),
            ),
          ),
        ),
      );
}

/// Where chats are kept that left the main list.
enum _Folder {
  archive('archived-chats', Icons.archive_outlined),
  spam('spam-chats', Icons.report_gmailerrorred_rounded);

  final String rowKey;
  final IconData icon;
  const _Folder(this.rowKey, this.icon);

  String get title => this == spam ? tr('Спам') : tr('Архивласан чат');
}

/// Entry to a folder, above the main list. What is unread among the spam is
/// not told.
class _FolderRow extends StatelessWidget {
  final _Folder folder;
  final int count, unread;
  final VoidCallback onTap;
  const _FolderRow(
      {required this.folder,
      required this.count,
      this.unread = 0,
      required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
        key: ValueKey(folder.rowKey),
        onTap: onTap,
        // Never lower than a finger: the words alone made it about 42.
        child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
              child: Row(children: [
                Icon(folder.icon, size: 20, color: AppColors.textSecondary),
                const SizedBox(width: 12),
                Expanded(
                    child: Text(folder.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.bodyMd.copyWith(
                            color: AppColors.textPrimary,
                            fontWeight: FontWeight.w600))),
                if (unread > 0) ...[
                  Container(
                      constraints:
                          const BoxConstraints(minWidth: 22, minHeight: 22),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                          borderRadius: AppRadii.pillR,
                          gradient: AppColors.accentGradient),
                      alignment: Alignment.center,
                      child: Text(unread > 9 ? '9+' : '$unread',
                          semanticsLabel: tr('{0} уншаагүй', [unread]),
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w700))),
                  const SizedBox(width: 8),
                ],
                Text('$count',
                    style: AppTextStyles.bodySm
                        .copyWith(color: AppColors.textSecondary)),
                Icon(AppIcons.forward, size: 20, color: AppColors.textTertiary),
              ]),
            )),
      );
}

/// Title of an open folder, with the way back to the main list.
class _FolderHeader extends StatelessWidget {
  final _Folder folder;
  final int count;
  final VoidCallback onBack;
  const _FolderHeader(
      {required this.folder, required this.count, required this.onBack});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(8, 10, 20, 4),
        child: Row(children: [
          IconButton(
              key: const ValueKey('archive-back'),
              tooltip: tr('Мессежүүд рүү буцах'),
              onPressed: onBack,
              icon: Icon(AppIcons.back, color: AppColors.textPrimary)),
          Expanded(
              child: Text(folder.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.labelLg.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 16))),
          Text('$count',
              style: AppTextStyles.bodySm.copyWith(
                  color: AppColors.neonCyan, fontWeight: FontWeight.w600)),
        ]),
      );
}
