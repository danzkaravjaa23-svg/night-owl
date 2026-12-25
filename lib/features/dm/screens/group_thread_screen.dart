import '../../profile/widgets/block_report_sheet.dart';
import 'dart:async';
import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    show AsyncValueX, Consumer, ProviderScope;
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/providers/user_settings_provider.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/keyboard_dismiss_area.dart';
import '../../../core/widgets/owl_sticker.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/constants/stickers.dart';
import '../../../core/services/same_login.dart';
import '../../../core/services/screen_cache.dart';
import '../../../core/services/supabase_service.dart';
import '../../feed/widgets/tag_suggestions.dart';
import '../../profile/services/people_service.dart';
import '../providers/group_provider.dart';
import '../services/chat_attachments.dart';
import '../services/chat_media.dart';
import '../services/chat_pages.dart';
import '../services/chat_typing.dart';
import '../services/group_invites.dart';
import '../services/group_polls.dart';
import '../services/group_states.dart';
import '../widgets/chat_attach_sheet.dart';
import '../widgets/chat_attachment_tiles.dart';
import '../widgets/chat_tokens.dart';
import '../widgets/chat_composer.dart';
import '../widgets/chat_dates.dart';
import '../widgets/chat_emoji_panel.dart';
import '../widgets/chat_forward.dart';
import '../widgets/chat_media_preview.dart';
import '../widgets/chat_message_parts.dart';
import '../widgets/chat_search.dart';
import '../widgets/chat_shared.dart';
import '../widgets/chat_video.dart';
import '../widgets/group_avatar.dart';
import '../widgets/group_poll.dart';
import '../widgets/message_text.dart';
import '../widgets/shared_card.dart';
import '../widgets/search_field.dart';
import '../widgets/voice_message.dart';
import '../../../core/l10n/tr.dart';

/// Групп чатын дэлгэц — realtime мессеж + гишүүд
class GroupThreadScreen extends StatefulWidget {
  final String groupId;
  final String? groupName;
  const GroupThreadScreen({super.key, required this.groupId, this.groupName});

  @override
  State<GroupThreadScreen> createState() => _GroupThreadScopeState();
}

class _GroupThreadScopeState extends State<GroupThreadScreen> {
  Session? _session;
  StreamSubscription<AuthState>? _auth;
  int _generation = 0;
  String? _routeNameOwner;

  @override
  void initState() {
    super.initState();
    _session = SupabaseService.client.auth.currentSession;
    _routeNameOwner = _session?.user.id;
    final initial = _session;
    var first = true;
    _auth = SupabaseService.client.auth.onAuthStateChange.listen((state) {
      if (!mounted) return;
      // The stream first repeats its last event, which may carry an older
      // copy of this same session: see [isSameLogin].
      if (first && isSameLogin(state.session, initial)) {
        first = false;
        return;
      }
      first = false;
      final sameLogin = state.session?.user.id == _session?.user.id &&
          (state.event == AuthChangeEvent.tokenRefreshed ||
              state.event == AuthChangeEvent.userUpdated);
      setState(() {
        _session = state.session;
        if (!sameLogin) ++_generation;
      });
      // A renewal that failed on a weak signal does not change who is signed
      // in; a real sign-out arrives as an event above.
    }, onError: (Object _) {});
  }

  @override
  void dispose() {
    _auth?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final owner = _session?.user.id;
    final generation = _generation;
    final group = widget.groupId;
    if (owner == null) {
      return Scaffold(
          body: Center(child: Text(tr('Мессеж үзэхийн тулд нэвтэрнэ үү.'))));
    }
    return _ScopedGroupThread(
        key: ValueKey((owner, group, generation)),
        accountId: owner,
        groupId: group,
        groupName: owner == _routeNameOwner ? widget.groupName : null,
        isCurrent: () =>
            mounted &&
            generation == _generation &&
            group == widget.groupId &&
            owner == SupabaseService.currentUser?.id &&
            isSameLogin(_session, SupabaseService.client.auth.currentSession));
  }
}

class _ScopedGroupThread extends StatefulWidget {
  final String accountId, groupId;
  final String? groupName;
  final bool Function() isCurrent;
  const _ScopedGroupThread(
      {super.key,
      required this.accountId,
      required this.groupId,
      this.groupName,
      required this.isCurrent});
  @override
  State<_ScopedGroupThread> createState() => _GroupThreadScreenState();
}

class _GroupThreadScreenState extends State<_ScopedGroupThread>
    with WidgetsBindingObserver {
  late final _ctrl = TextEditingController(text: chatDraft(_draftKey));
  final _scroll = ScrollController();

  /// Илгээх товчны идэвх — товчлуур бүрт мессежийн жагсаалтыг дахин зурахгүйн
  /// тулд зөвхөн send FAB энэ notifier-ийг сонсоно.
  final _canSend = ValueNotifier<bool>(false);
  final _pages = ChatPages();
  List<Map<String, dynamic>> get _msgs => _pages.rows;
  bool _lookingBack = false; // older messages are on their way
  final _messageKeys = <String, GlobalKey>{};
  String? _flashId;

  /// Brings the messages from before the oldest one here.
  Future<void> _loadOlder({int count = ChatPages.size}) async {
    if (_lookingBack || _pages.complete || _msgs.isEmpty) return;
    _lookingBack = true;
    try {
      final data = await SupabaseService.client
          .from('group_messages')
          .select()
          .eq('group_id', widget.groupId)
          .lt('created_at',
              ChatPages.at(_msgs.first).toUtc().toIso8601String())
          .order('created_at')
          .limit(count)
          .timeout(const Duration(seconds: 15));
      if (!_isCurrent) return;
      setState(() => _pages.older(data, asked: count));
      _loadPolls();
      _loadSenders();
    } catch (_) {
      // Asked again as soon as the list moves.
    } finally {
      _lookingBack = false;
    }
  }

  void _onScroll() {
    if (mounted && _msgs.isNotEmpty && _scroll.position.extentAfter < 800) {
      _loadOlder();
    }
  }

  String _senderName(Object? id) => id == _myId
      ? tr('Та')
      : ((_profiles[id] ?? _others[id])?['username'] as String? ?? '…')
          .replaceAll('@', '');

  Future<List<ChatRow>> _loadShared(
      {required bool media, String? before}) async {
    var q = SupabaseService.client
        .from('group_messages')
        .select('id, sender_id, body, media_path, created_at')
        .eq('group_id', widget.groupId);
    q = media
        ? q.not('media_path', 'is', null)
        : q.isFilter('media_path', null).ilike('body', '%.%');
    if (before != null) q = q.lt('created_at', before);
    final rows = await q
        .order('created_at')
        .limit(ChatSharedPage.size)
        .timeout(const Duration(seconds: 15));
    return rows;
  }

  Future<void> _searchChat() async {
    final found = await showChatSearch(context,
        nameOf: (m) => _senderName(m['sender_id']),
        search: (words) => SupabaseService.client
            .from('group_messages')
            .select('id, sender_id, body, created_at')
            .eq('group_id', widget.groupId)
            .ilike('body', likeWords(words))
            .order('created_at')
            .limit(100)
            .timeout(const Duration(seconds: 15)));
    if (found != null && mounted) await _showMessage(found['id'] as String);
  }

  /// Goes to a message, however old, and flashes it.
  Future<void> _showMessage(String id) async {
    int place() => _msgs.indexWhere((m) => m['id'] == id);
    for (var i = 0; i < 25 && place() < 0 && !_pages.complete; i++) {
      final before = _msgs.length;
      await _loadOlder(count: 200);
      if (!mounted) return;
      if (_msgs.length == before && !_pages.complete) break; // no network
    }
    if (place() < 0) return;
    await WidgetsBinding.instance.endOfFrame;
    final shown = await showChatRow(_scroll,
        ago: _msgs.length - 1 - place(),
        count: _msgs.length,
        contextOf: () => _messageKeys[id]?.currentContext,
        isOlder: () => _msgs
            .take(place())
            .every((m) => _messageKeys[m['id']]?.currentContext == null));
    if (!mounted || !shown) return;
    setState(() => _flashId = id);
    Future<void>.delayed(const Duration(milliseconds: 1400), () {
      if (mounted && _flashId == id) setState(() => _flashId = null);
    });
  }

  Map<String, Map<String, dynamic>> _profiles = {}; // sender_id → profile
  // Who wrote here but is not in [_profiles], and whose name was asked for.
  final _others = <String, Map<String, dynamic>>{};
  final _asked = <String>{};
  Timer? _membersRetry;
  bool _loading = true;
  bool _sending = false;
  bool _streamError = false; // realtime stream алдаа
  String? _name; // группийн нэр (query байхгүй бол refetch хийнэ)
  String? _photo; // its picture, a file of the chat bucket
  String? _ownerId; // who made the group: only they can add members
  StreamSubscription? _sub;
  Timer? _rejoin; // set while the live channel is lost
  bool _reading = false; // the messages were asked for and have not come yet
  int _subscriptionVersion = 0;
  bool _memberActionBusy = false;
  bool _attaching = false; // a photo, video, voice message or file is going
  bool _voice = false; // the recorder has the composer's place
  final _polls = <String, GroupPoll>{};
  final _pollVersions = <String, int>{}; // what [_polls] was read at
  final _voting = <String>{};
  Map<String, dynamic>? _replyTo; // the message being answered
  final _reacting = <String>{}; // reactions of mine on their way
  Object? _readUpTo; // the newest message the server knows I have seen
  Map<String, DateTime> _seen = const {}; // up to when each other has read
  Timer? _seenSoon;
  late final _typing = ChatTyping(
      conversation: 'group:${widget.groupId}', me: _myId, onRead: _askSeen);

  String get _myId => widget.accountId;
  String? get _draftKey => ScreenCache.key(_myId, widget.groupId);
  bool get _isCurrent => mounted && widget.isCurrent();
  void _back() => context.canPop() ? context.pop() : context.go('/dm');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _name = widget.groupName;
    _loadAbout();
    _ctrl.addListener(_syncCanSend);
    _ctrl.addListener(_tellTyping);
    _scroll.addListener(_onScroll);
    _syncCanSend();
    _subscribe();
  }

  @override
  void didUpdateWidget(covariant _ScopedGroupThread oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The page above is built again when the sign-in was renewed; a channel
    // that was refused with the old one is let in now.
    if (_rejoin != null) _subscribe();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The socket closes while the app is away, and the sign-in may run out:
    // the return joins anew.
    if (state == AppLifecycleState.paused) _unsubscribe();
    if (state == AppLifecycleState.resumed && _sub == null) _subscribe();
  }

  String _typedWords = '';
  void _tellTyping() {
    // The cursor moves the controller too.
    if (_ctrl.text == _typedWords) return;
    _typedWords = _ctrl.text;
    // Not told by somebody who hides when they are here.
    if (_typedWords.isNotEmpty &&
        ProviderScope.containerOf(context, listen: false)
            .read(userSettingsProvider)
            .activity) {
      _typing.typed();
    }
  }

  // Composer хоосон эсэхээс илгээх товчны төлөв хамаарна
  void _syncCanSend() =>
      _canSend.value = _isCurrent && _ctrl.text.trim().isNotEmpty;

  // Deep-link / reload үед name query байхгүй тул DB-ээс авна
  Future<void> _loadAbout() async {
    final about = await GroupService.about(widget.groupId);
    if (!_isCurrent || about == null) return;
    setState(() {
      _name = about.name ?? _name;
      _ownerId = about.owner;
      _photo = about.photo;
    });
  }

  Future<void> _loadMembers() async {
    final members = await GroupService.members(widget.groupId);
    if (!_isCurrent) return;
    if (members == null) {
      // The names known so far stay; while the app is away nothing is asked.
      _membersRetry?.cancel();
      if (_sub != null) {
        _membersRetry = Timer(const Duration(seconds: 5), _loadMembers);
      }
      return;
    }
    setState(() {
      _profiles = {for (final m in members) m['id'] as String: m};
    });
    _loadSenders();
  }

  /// Names for those who wrote here and are not among the members: they left,
  /// or joined after the list was read. Each is asked for once.
  Future<void> _loadSenders() async {
    if (_profiles.isEmpty) return; // the members come first
    final missing = {
      for (final m in _msgs)
        if (m['sender_id'] case final String id
            when !_profiles.containsKey(id))
          id
    }.where(_asked.add).toList();
    if (missing.isEmpty) return;
    try {
      final people = await GroupService.people(missing);
      if (!_isCurrent) return;
      setState(() {
        for (final person in people) {
          _others[person['id'] as String] = person;
        }
      });
    } catch (_) {
      _asked.removeAll(missing); // asked again with the next message
    }
  }

  // Where each message stands in [_msgs]. The list is newest first on
  // screen, so a new message moves every row one place: without this a row
  // took over its neighbour's state, and a voice message that was playing
  // stopped (a file that was opening forgot it) whenever someone wrote.
  List<Map<String, dynamic>>? _placesOf;
  var _places = const <Object?, int>{};

  int? _rowOfKey(Key key) {
    if (key is! ValueKey<Object?>) return null;
    if (!identical(_placesOf, _msgs)) {
      _placesOf = _msgs;
      _places = {for (var i = 0; i < _msgs.length; i++) _msgs[i]['id']: i};
    }
    final place = _places[key.value];
    return place == null ? null : _msgs.length - 1 - place;
  }

  void _unsubscribe() {
    ++_subscriptionVersion;
    _rejoin?.cancel();
    _rejoin = null;
    _membersRetry?.cancel();
    _sub?.cancel();
    _sub = null;
  }

  /// Joins the live channel, or joins it anew; what is on screen stays
  /// meanwhile.
  void _subscribe() {
    _unsubscribe();
    if (!_isCurrent) return;
    if (_profiles.isEmpty) _loadMembers();
    _reading = true;
    _pages.joined();
    final version = _subscriptionVersion;
    _sub = SupabaseService.client
        .from('group_messages')
        .stream(primaryKey: ['id'])
        .eq('group_id', widget.groupId)
        .order('created_at')
        .limit(ChatPages.size)
        .listen((data) {
          if (!_isCurrent || version != _subscriptionVersion) return;
          _reading = false;
          final had = _msgs.length;
          _pages.live(data);
          final grew = _msgs.length > had;
          // Sent before the group was left and opened again: it has arrived.
          if (grew &&
              !_sending &&
              _msgs.last['sender_id'] == _myId &&
              _msgs.last['body'] == _ctrl.text.trim()) {
            _ctrl.clear();
          }
          final wasNearBottom = _isNearBottom();
          setState(() {
            _loading = false;
            _streamError = false;
          });
          _loadPolls();
          _loadSenders();
          _markRead();
          // Дээшээ гүйлгэж уншиж байвал татахгүй — зөвхөн шинэ мессежид гүйлгэнэ
          if (grew && wasNearBottom) _scrollToBottom();
        },
            onError: (Object _) => _streamLost(version),
            onDone: () => _streamLost(version, ended: true));
  }

  /// Told once for every newest message, and only while it is looked at: the
  /// channel is left when the app is not in front.
  void _markRead() {
    final newest = _msgs.lastOrNull?['id'];
    if (newest == null || newest == _readUpTo) return;
    _readUpTo = newest;
    GroupService.read(widget.groupId).then((_) {
      if (_isCurrent) _typing.read();
    });
    if (_msgs.last['sender_id'] == _typing.writer.value) _typing.stopped();
    _askSeen();
  }

  /// Who has seen my last message. Several read at once, so it waits a moment.
  void _askSeen() {
    if (!_isCurrent || !_msgs.any((m) => m['sender_id'] == _myId)) return;
    _seenSoon ??= Timer(const Duration(milliseconds: 700), () async {
      _seenSoon = null;
      try {
        final seen = await GroupService.seen(widget.groupId);
        if (_isCurrent) setState(() => _seen = seen);
      } catch (_) {
        // Said with the next message.
      }
    });
  }

  List<String> _seenBy(Map<String, dynamic> m) => [
        for (final MapEntry(key: id, value: at) in _seen.entries)
          if (!at.isBefore(ChatPages.at(m))) id
      ];

  void _showSeen(List<String> ids) => _showPeople(tr('Үзсэн'), {
        for (final id in ids) id: null,
      });

  static Map<String, dynamic> _reactionsOf(Map<String, dynamic> m) =>
      m['reactions'] is Map
          ? Map<String, dynamic>.from(m['reactions'] as Map)
          : const {};

  Future<void> _react(Map<String, dynamic> m, String emoji) async {
    final id = m['id'] as String, before = _reactionsOf(m);
    if (!_isCurrent || m['unsent_at'] != null || !_reacting.add(id)) return;
    final next = before[_myId] == emoji ? null : emoji; // again: taken back
    HapticFeedback.lightImpact();
    final mine = {...before}..remove(_myId);
    if (next != null) mine[_myId] = next;
    setState(() => _pages.change(id, {'reactions': mine}));
    Map<String, dynamic> now = before;
    try {
      now = await GroupService.react(id, next);
    } catch (_) {
      _failed(tr('Хариу үйлдэл хадгалж чадсангүй. Дахин оролдоно уу.'));
    }
    _reacting.remove(id);
    if (mounted) setState(() => _pages.change(id, {'reactions': now}));
  }

  void _startReply(Map<String, dynamic> m) {
    if (m['unsent_at'] != null) return;
    HapticFeedback.selectionClick();
    setState(() {
      _replyTo = m;
      _showEmoji = false;
    });
    _composerFocus.requestFocus();
  }

  Future<void> _unsend(String id) async {
    try {
      await GroupService.unsend(id);
      if (!mounted) return;
      setState(() {
        if (_replyTo?['id'] == id) _replyTo = null;
        _pages.change(id, {
          'body': unsentLabel,
          'media_path': null,
          'poll_id': null,
          'reply_to': null,
          'reactions': const <String, dynamic>{},
          'unsent_at': DateTime.now().toUtc().toIso8601String(),
        });
      });
    } catch (_) {
      _failed(tr('Мессежийг буцааж авч чадсангүй'));
    }
  }

  /// Who gave which reaction.
  void _showReactions(Map<String, dynamic> m) =>
      _showPeople(tr('Хариу үйлдэл'), _reactionsOf(m));

  void _showPeople(String title, Map<String, dynamic> people) {
    showAppSheet<void>(
      context: context,
      builder: (_) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          AppSheetHeader(title: title),
          Flexible(
              child: ListView(shrinkWrap: true, children: [
            for (final MapEntry(key: id, value: emoji) in people.entries)
              _personTile(_profiles[id] ?? _others[id] ?? {'id': id},
                  trailing: emoji == null
                      ? null
                      : Text('$emoji', style: const TextStyle(fontSize: 22))),
          ])),
        ]),
      ),
    );
  }

  /// The signal is gone, or the channel was refused with an old sign-in. The
  /// messages stay readable and it is joined again quietly; only a chat with
  /// nothing to show says that it could not load.
  void _streamLost(int version, {bool ended = false}) {
    if (!_isCurrent || version != _subscriptionVersion) return;
    if (ended) _reading = false; // refused, or no network
    if (_loading) {
      setState(() {
        _loading = false;
        _streamError = _msgs.isEmpty;
      });
    }
    // An answer still on its way is waited for, 40 s at most: joining anew
    // drops it, and on a slow signal none would ever arrive.
    _rejoin ??= Timer.periodic(const Duration(seconds: 5), (timer) {
      if (!_reading || timer.tick >= 8) _subscribe();
    });
  }

  void _retrySubscribe() {
    if (!mounted || !_isCurrent) return;
    setState(() {
      _loading = true;
      _streamError = false;
    });
    _subscribe();
  }

  // The list is upside down: the newest message is at offset 0, so it opens
  // there and stays there when the keyboard comes up.
  bool _isNearBottom() => !_scroll.hasClients || _scroll.offset < 120;

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isCurrent && _scroll.hasClients) {
        _scroll.animateTo(0,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _send([String? sticker]) async {
    final text = sticker ?? _ctrl.text.trim();
    if (!_isCurrent || text.isEmpty || _sending) return;
    final reply = _replyTo?['id'] as String?;
    setState(() => _sending = true);
    final ok = await GroupService.sendMessage(widget.groupId, text,
            replyTo: reply)
        .then<bool?>((result) => result)
        .timeout(const Duration(seconds: 20), onTimeout: () => null);
    if (!mounted && ok == true && sticker == null) {
      dropSentDraft(_draftKey, text);
    }
    if (!mounted || !_isCurrent) return;
    if (ok == true) {
      if (sticker == null) clearSentText(_ctrl, text);
      // Another one may have been chosen meanwhile.
      if (_replyTo?['id'] == reply) _replyTo = null;
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              ok == null
                  ? MaybeSent.text
                  : tr('Илгээж чадсангүй. Дахин оролдоно уу.'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    }
    setState(() => _sending = false);
  }

  // Kept for what is said after the group was left: an upload takes a while.
  late ScaffoldMessengerState _messenger;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.of(context);
  }

  void _failed(String message, {bool settings = false}) {
    if (!_messenger.mounted || SupabaseService.currentUser?.id != _myId) return;
    if (settings) {
      _messenger.showSnackBar(permissionHint(message));
      return;
    }
    _messenger.showSnackBar(SnackBar(
        content: Text(message, style: const TextStyle(color: Colors.white)),
        backgroundColor: AppColors.dangerFill));
  }

  /// Uploads something and sends its message. True when it was sent, null when
  /// it may have been ([MaybeSent]).
  Future<bool?> _sendUpload(
      Future<String> Function() upload, String body) async {
    if (!_isCurrent || _attaching) return false;
    final reply = _replyTo?['id'] as String?;
    setState(() => _attaching = true);
    try {
      final path = await upload();
      // The person may have left the group meanwhile; it is sent all the same.
      if (SupabaseService.currentUser?.id != _myId) return false;
      final sent = await GroupService.sendMessage(widget.groupId, body,
              mediaPath: path, replyTo: reply)
          .then<bool?>((result) => result)
          .timeout(const Duration(seconds: 20), onTimeout: () => null);
      if (sent == true && mounted && _replyTo?['id'] == reply) {
        setState(() => _replyTo = null);
      }
      if (sent != true) {
        _failed(sent == null
            ? MaybeSent.text
            : tr('Илгээж чадсангүй. Дахин оролдоно уу.'));
      }
      return sent;
    } on ChatVideoTooLarge {
      _failed(tr('Хэт том байна. 50MB хүртэл илгээнэ.'));
    } catch (_) {
      _failed(tr('Илгээж чадсангүй. Дахин оролдоно уу.'));
    } finally {
      if (mounted) setState(() => _attaching = false);
    }
    return false;
  }

  Future<void> _attach() async {
    FocusScope.of(context).unfocus();
    final what = await showChatAttachSheet(context, gallery: true, poll: true);
    if (what == null || !mounted || !_isCurrent) return;
    final picker = ChatMediaPicker.instance;
    switch (what) {
      case ChatAttachment.cameraPhoto:
        await _pickMedia(picker.cameraPhoto);
      case ChatAttachment.cameraVideo:
        await _pickMedia(picker.cameraVideo);
      case ChatAttachment.gallery:
        await _pickMedia(picker.gallery);
      case ChatAttachment.file:
        await _pickFile();
      case ChatAttachment.location:
        final at = await chooseChatLocation(context);
        if (at == null || !_isCurrent) return;
        if (!await GroupService.sendMessage(
            widget.groupId, locationBody(at.at, name: at.name))) {
          _failed(tr('Байршил илгээж чадсангүй. Дахин оролдоно уу.'));
        }
      case ChatAttachment.poll:
        PollDraft? failed;
        while (true) {
          if (!mounted || !_isCurrent) return;
          final draft = await showCreatePoll(context, failed: failed);
          if (draft == null || !_isCurrent) return;
          try {
            await GroupService.createPoll(widget.groupId, draft);
            return;
          } on TimeoutException {
            return _failed(MaybeSent.text);
          } catch (_) {
            // The sheet says it when it opens again.
            if (!_isCurrent) _failed(pollFailedText);
            failed = draft;
          }
        }
    }
  }

  /// The photo or video opens in a preview first; nothing is sent straight
  /// from the picker. What could not be sent opens there again, with its edits
  /// and words; what may have been sent does not.
  Future<void> _pickMedia(Future<ChatMediaPick?> Function() source) async {
    ChatMediaPick? pick;
    try {
      pick = await source();
    } catch (_) {
      return _failed(
          tr('Нээж чадсангүй. Утасны тохиргооноос зөвшөөрлөө шалгана уу.'),
          settings: true);
    }
    final picker = ChatMediaPicker.instance;
    var words = '';
    while (pick != null) {
      if (!mounted || !_isCurrent) return;
      final draft = await showChatMediaPreview(context, pick,
          recipient: _name ?? tr('Групп'), caption: words);
      if (draft == null || !_isCurrent) return;
      final video = draft.video, caption = draft.caption.trim();
      final sent = video != null
          ? await _sendUpload(() => picker.uploadVideo(video, _myId),
              caption.isEmpty ? chatVideoLabel : caption)
          : await _sendUpload(() => picker.uploadPhoto(draft.photo!, _myId),
              caption.isEmpty ? chatPhotoLabel : caption);
      if (sent != false) return;
      pick = draft.pick;
      words = caption;
    }
  }

  Future<void> _pickFile() async {
    ChatFile? file;
    try {
      file = await ChatFiles.instance.pick();
    } catch (_) {
      return _failed(tr('Файл сонгож чадсангүй.'));
    }
    final chosen = file;
    if (chosen == null) return;
    await _sendUpload(() => ChatMediaPicker.instance.uploadFile(chosen, _myId),
        fileBody(chosen.name));
  }

  Future<bool> _sendVoice(VoiceClip clip) async =>
      await _sendUpload(
          () => ChatMediaPicker.instance.uploadVoice(clip, _myId),
          voiceBody(clip.length)) ==
      true;

  void _closeVoice([String? message]) {
    if (!mounted) return;
    setState(() => _voice = false);
    if (message != null) {
      // Short: it lies over the microphone the person will press again.
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(message), duration: const Duration(seconds: 2)));
    }
  }

  /// Reads the polls whose message changed since they were last read.
  Future<void> _loadPolls() async {
    final stale = <String, int>{};
    for (final m in _msgs) {
      final id = m['poll_id'];
      if (id is! String || _voting.contains(id)) continue;
      final version = (m['poll_version'] as num?)?.toInt() ?? 0;
      if (_pollVersions[id] != version) stale[id] = version;
    }
    if (stale.isEmpty) return;
    // The server answers for 50 at a time; the newest matter most.
    final ids = stale.keys.toList().reversed.take(50).toList();
    try {
      final polls = await GroupService.polls(ids);
      if (!_isCurrent) return;
      setState(() {
        for (final poll in polls) {
          if (_voting.contains(poll.id)) continue;
          _polls[poll.id] = poll;
          _pollVersions[poll.id] = stale[poll.id]!;
        }
      });
    } catch (_) {
      // The message's own text shows the question until this works.
    }
  }

  Future<void> _vote(GroupPoll poll, Set<int> choices) async {
    if (!_isCurrent || !_voting.add(poll.id)) return;
    setState(() => _polls[poll.id] = poll.withMine(choices));
    GroupPoll? next;
    try {
      next = await GroupService.vote(poll.id, choices);
    } catch (_) {
      _failed(tr('Санал өгч чадсангүй. Дахин оролдоно уу.'));
    }
    _voting.remove(poll.id);
    if (!mounted || !_isCurrent) return;
    setState(() => _polls[poll.id] = next ?? poll);
    _pollVersions.remove(poll.id); // others may have voted meanwhile
    await _loadPolls();
  }

  Future<void> _closePoll(GroupPoll poll) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('Санал асуулгыг хаах уу?')),
        content: Text(tr('Хаасны дараа санал өгөх боломжгүй.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('Болих'))),
          TextButton(
              key: const ValueKey('poll-close-confirm'),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('Хаах'))),
        ],
      ),
    );
    if (sure != true || !_isCurrent) return;
    try {
      final next = await GroupService.closePoll(poll.id);
      if (_isCurrent && next != null) setState(() => _polls[poll.id] = next);
    } catch (_) {
      _failed(tr('Хааж чадсангүй. Дахин оролдоно уу.'));
    }
  }

  void _report(String messageId) => showReportSheet(context,
      targetType: 'group_message', targetId: messageId);

  /// Holding a message: react, answer, copy, take back or report.
  void _messageMenu(Map<String, dynamic> m) {
    final id = m['id'] as String, isMe = m['sender_id'] == _myId;
    final words = messageWords(m);
    if (m['unsent_at'] != null) return;
    showAppSheet<void>(
      context: context,
      builder: (sheet) {
        ListTile row(String key, IconData icon, String label, VoidCallback go,
                {String? note}) =>
            ListTile(
                key: ValueKey(key),
                leading: Icon(icon),
                title: Text(label),
                subtitle: note == null ? null : Text(note),
                onTap: () {
                  Navigator.pop(sheet);
                  go();
                });
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ReactionChoices(
                  mine: _reactionsOf(m)[_myId] as String?,
                  onPick: (emoji) {
                    Navigator.pop(sheet);
                    _react(m, emoji);
                  }),
              row('reply-message', Icons.reply_rounded, tr('Хариулах'),
                  () => _startReply(m)),
              if (canForward(m))
                row('forward-message', Icons.shortcut_rounded, tr('Дамжуулах'),
                    () => showForwardSheet(context, m)),
              if (words.isNotEmpty)
                row('copy-message', Icons.copy_rounded, tr('Хуулах'),
                    () => copyMessageWords(context, words)),
              if (isMe)
                row('unsend-message', Icons.undo_rounded, tr('Буцааж авах'),
                    () => _unsend(id),
                    note: tr('Бүх гишүүнээс устана'))
              else
                row('report-message', Icons.flag_outlined,
                    tr('Мессежийг мэдээлэх'), () => _report(id)),
            ]),
          ),
        );
      },
    );
  }

  // Гишүүдийн жагсаалт — нэмэх / гарах үйлдэлтэй
  void _showMembers() {
    if (!_isCurrent || _memberActionBusy) return;
    // Whom the maker asked and who has not said yes: only they see it.
    final waiting = _ownerId == _myId
        ? GroupInvites.waiting(widget.groupId)
        : Future.value(const <Map<String, dynamic>>[]);
    // showAppSheet (DS-02): root navigator, бариул/дэвсгэрийг theme өгнө.
    // Sheet-ийг зөвхөн sheetCtx-ээр хаана; дараагийн үйлдэл хуудасны context-оор.
    showAppSheet<void>(
      context: context,
      builder: (sheetCtx) => StreamBuilder<AuthState>(
          stream: SupabaseService.client.auth.onAuthStateChange,
          // Full width: the M3 sheet's width is loose, so a lone Text would
          // shrink the whole sheet to a narrow card.
          builder: (_, __) => !_isCurrent
              ? SafeArea(
                  child: SizedBox(
                      width: double.infinity,
                      child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(tr('Нэвтрэх хаяг өөрчлөгдсөн байна.'),
                              textAlign: TextAlign.center))))
              : SafeArea(
                  child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  // The theme's drag handle (showDragHandle) is the grabber.
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    AppSheetHeader(title: tr('Гишүүд ({0})', [_profiles.length])),
                    ConstrainedBox(
                        constraints: BoxConstraints(
                            maxHeight:
                                MediaQuery.sizeOf(context).height * 0.42),
                        child: FutureBuilder<List<Map<String, dynamic>>>(
                            future: waiting,
                            builder: (_, asked) =>
                                ListView(shrinkWrap: true, children: [
                                  for (final m in _profiles.values)
                                    _memberTile(m),
                                  for (final m in asked.data ?? const [])
                                    if (!_profiles.containsKey(m['id']))
                                      _memberTile(m, waiting: true),
                                ]))),
                    Divider(height: 1, color: AppColors.hairline),
                    ListTile(
                        key: const ValueKey('group-shared'),
                        leading: SculptedIcon(Icons.photo_library_outlined,
                            color: AppColors.accentText, size: 22),
                        title: Text(tr('Хуваалцсан зүйлс'),
                            style: AppTextStyles.bodyMd
                                .copyWith(color: AppColors.textPrimary)),
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          showChatShared(context, _loadShared);
                        }),
                    Consumer(builder: (_, ref, __) {
                      final muted = ref
                              .watch(groupStatesProvider)
                              .valueOrNull?[widget.groupId]
                              ?.muted ??
                          false;
                      return SwitchListTile(
                          key: const ValueKey('group-mute'),
                          secondary: SculptedIcon(
                              Icons.notifications_off_outlined,
                              color: AppColors.accentText,
                              size: 22),
                          title: Text(tr('Мэдэгдлийг хаах'),
                              style: AppTextStyles.bodyMd
                                  .copyWith(color: AppColors.textPrimary)),
                          value: muted,
                          onChanged: _mute);
                    }),
                    if (_ownerId == _myId)
                      ListTile(
                          key: const ValueKey('group-photo'),
                          leading: SculptedIcon(Icons.add_a_photo_outlined,
                              color: AppColors.accentText, size: 22),
                          title: Text(tr('Группийн зураг солих'),
                              style: AppTextStyles.bodyMd
                                  .copyWith(color: AppColors.textPrimary)),
                          onTap: () {
                            Navigator.pop(sheetCtx);
                            _changePhoto();
                          }),
                    if (_ownerId == _myId)
                      ListTile(
                          key: const ValueKey('group-rename'),
                          leading: SculptedIcon(Icons.edit_outlined,
                              color: AppColors.accentText, size: 22),
                          title: Text(tr('Нэр солих'),
                              style: AppTextStyles.bodyMd
                                  .copyWith(color: AppColors.textPrimary)),
                          onTap: () {
                            Navigator.pop(sheetCtx);
                            _rename();
                          }),
                    if (_ownerId == _myId)
                      ListTile(
                          leading: SculptedIcon(Icons.person_add_alt_1_outlined,
                              color: AppColors.accentText, size: 22),
                          title: Text(tr('Гишүүн нэмэх'),
                              style: AppTextStyles.bodyMd
                                  .copyWith(color: AppColors.textPrimary)),
                          onTap: () {
                            Navigator.pop(sheetCtx);
                            _addMembers();
                          }),
                    ListTile(
                        leading: SculptedIcon(Icons.logout_rounded,
                            color: AppColors.danger, size: 22),
                        title: Text(tr('Группээс гарах'),
                            style: AppTextStyles.bodyMd
                                .copyWith(color: AppColors.danger)),
                        onTap: () {
                          Navigator.pop(sheetCtx);
                          _leaveGroup();
                        }),
                    const SizedBox(height: 8),
                  ]),
                ))),
    );
  }

  /// [waiting]: invited, has not answered yet.
  Widget _memberTile(Map<String, dynamic> m, {bool waiting = false}) =>
      _personTile(m,
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            if (m['id'] == _myId || waiting)
              Text(waiting ? tr('Урилга илгээсэн') : tr('Та'),
                  style: AppTextStyles.bodyXs
                      .copyWith(color: AppColors.textTertiary)),
            if (_ownerId == _myId && m['id'] != _myId)
              IconButton(
                  key: ValueKey('group-remove-${m['id']}'),
                  tooltip: tr('Группээс хасах'),
                  icon: Icon(Icons.person_remove_outlined,
                      size: 20, color: AppColors.textSecondary),
                  onPressed: () {
                    Navigator.of(context, rootNavigator: true).pop();
                    _removeMember(m);
                  }),
          ]));

  Future<void> _removeMember(Map<String, dynamic> m) async {
    final name = (m['username'] as String? ?? '…').replaceAll('@', '');
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('@{0}-г группээс хасах уу?', [name])),
        content: Text(tr('Энэ группын мессежийг харахгүй болно. Дараа дахин нэмж болно.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(tr('Болих'))),
          TextButton(
              key: const ValueKey('group-remove-confirm'),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('Хасах'),
                  style: TextStyle(color: AppColors.danger))),
        ],
      ),
    );
    if (sure != true || !_isCurrent) return;
    try {
      await GroupService.removeMember(widget.groupId, m['id'] as String);
      if (_isCurrent) _loadMembers();
    } catch (_) {
      _failed(tr('Хасаж чадсангүй. Дахин оролдоно уу.'));
    }
  }

  Future<void> _changePhoto() async {
    final Uint8List? photo;
    try {
      photo = await ChatMediaPicker.instance.groupPhoto();
    } catch (_) {
      return _failed(
          tr('Нээж чадсангүй. Утасны тохиргооноос зөвшөөрлөө шалгана уу.'),
          settings: true);
    }
    if (photo == null || !_isCurrent) return;
    try {
      final path = await ChatMediaPicker.instance.uploadPhoto(photo, _myId);
      await GroupService.setPhoto(widget.groupId, path);
      if (mounted) setState(() => _photo = path);
    } catch (_) {
      _failed(tr('Хадгалж чадсангүй. Дахин оролдоно уу.'));
    }
  }

  Widget _personTile(Map<String, dynamic> m, {Widget? trailing}) {
    final uname = ((m['username'] as String?) ?? '…').replaceAll('@', '');
    return ListTile(
      leading: AppAvatar(
          imageUrl: m['avatar_url'] as String?,
          initial: uname.isNotEmpty ? uname[0].toUpperCase() : '?',
          size: 38),
      title: Text('@$uname',
          style: AppTextStyles.labelMd.copyWith(color: AppColors.textPrimary)),
      trailing: trailing,
      onTap: () {
        Navigator.of(context, rootNavigator: true).pop();
        context.push('/creator/${m['id']}');
      },
    );
  }

  Future<void> _mute(bool muted) async {
    try {
      await GroupService.mute(widget.groupId, muted);
    } catch (_) {
      _failed(tr('Хадгалж чадсангүй. Дахин оролдоно уу.'));
    }
  }

  Future<void> _rename() async {
    final name = await showDialog<String>(
        context: context,
        builder: (_) => _RenameGroupDialog(name: _name ?? ''));
    if (name == null || name == _name || !_isCurrent) return;
    try {
      await GroupService.rename(widget.groupId, name);
      if (mounted) setState(() => _name = name);
    } catch (_) {
      _failed(tr('Хадгалж чадсангүй. Дахин оролдоно уу.'));
    }
  }

  Future<void> _addMembers() async {
    if (!_isCurrent || _memberActionBusy) return;
    setState(() => _memberActionBusy = true);
    final existing = _profiles.keys.toSet();
    final picked = await showAppSheet<List<String>>(
      context: context,
      builder: (_) => _AddMemberSheet(
          existingIds: existing, ownerId: _myId, isCurrent: () => _isCurrent),
    );
    if (!mounted || !_isCurrent) return;
    if (picked == null || picked.isEmpty) {
      setState(() => _memberActionBusy = false);
      return;
    }
    // Who follows me joins at once; everybody else is asked first.
    ({int added, int invited})? done;
    var unsure = false;
    try {
      done = await GroupInvites.add(widget.groupId, picked)
          .timeout(const Duration(seconds: 20));
    } on TimeoutException {
      unsure = true;
    } catch (_) {}
    if (!mounted || !_isCurrent) return;
    setState(() => _memberActionBusy = false);
    if (done != null) {
      _loadMembers();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(addedMembersText(done.added, done.invited)),
          backgroundColor: AppColors.bgElevated));
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              unsure
                  ? tr('Нэмэгдсэн эсэхийг баталж чадсангүй. Гишүүдийн жагсаалтаа дахин шалгаарай.')
                  : tr('Нэмж чадсангүй. Дахин оролдоно уу.'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    }
  }

  Future<void> _leaveGroup() async {
    if (!_isCurrent || _memberActionBusy) return;
    setState(() => _memberActionBusy = true);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.bgElevated,
        title: Text(tr('Группээс гарах уу?')),
        content: Text(tr('Та энэ группээс гарна.'),
            style:
                AppTextStyles.bodyMd.copyWith(color: AppColors.textSecondary)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('Болих'),
                  style: AppTextStyles.btn
                      .copyWith(color: AppColors.textSecondary))),
          // Устгах төрлийн баталгаажуулалт — dangerFill дээр цагаан (DS-03).
          FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: AppColors.dangerFill,
                  foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('Гарах'))),
        ],
      ),
    );
    if (!mounted || !_isCurrent) return;
    if (confirm != true) {
      setState(() => _memberActionBusy = false);
      return;
    }
    final ok = await GroupService.leaveGroup(widget.groupId)
        .then<bool?>((result) => result)
        .timeout(const Duration(seconds: 20), onTimeout: () => null);
    if (!mounted || !_isCurrent) return;
    setState(() => _memberActionBusy = false);
    if (ok == true) {
      _back();
    } else {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              ok == null
                  ? tr('Группээс гарсан эсэхийг баталж чадсангүй. Жагсаалтаа дахин нээгээрэй.')
                  : tr('Гарч чадсангүй. Дахин оролдоно уу.'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    }
  }

  @override
  void dispose() {
    if (_isCurrent) keepChatDraft(_draftKey, _ctrl.text);
    WidgetsBinding.instance.removeObserver(this);
    _unsubscribe();
    _ctrl.removeListener(_syncCanSend);
    _seenSoon?.cancel();
    _typing.dispose();
    _ctrl.dispose();
    _canSend.dispose();
    _composerFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  final _composerFocus = FocusNode();
  bool _showEmoji = false;

  /// The panel stands where the keyboard stands, never above it.
  void _toggleEmoji() {
    final open = !_showEmoji;
    setState(() => _showEmoji = open);
    open ? closeKeyboard() : _composerFocus.requestFocus();
  }

  void _addEmoji(String e) {
    _ctrl.text += e;
    _ctrl.selection = TextSelection.collapsed(offset: _ctrl.text.length);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
        // Android's back button closes the open panel first.
        canPop: !_showEmoji || defaultTargetPlatform != TargetPlatform.android,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) setState(() => _showEmoji = false);
        },
        child: _page(context));
  }

  Widget _page(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      extendBodyBehindAppBar: true,
      // DM thread-тэй ижил найрлага — доод булан 22 шилэн app bar
      appBar: _GroupGlassAppBar(
        height: chatToolbarHeight(context),
        name: _name ?? tr('Групп'),
        memberCount: _profiles.length,
        onBack: _back,
        onTapHeader: _showMembers,
        onSearch: _searchChat,
        photo: _photo,
        writer: _typing.writer,
        nameOf: _senderName,
      ),
      body: Stack(children: [
        // ── Aurora glow backdrop ──
        const Positioned.fill(child: _AuroraBackdrop()),
        Column(children: [
          Expanded(
              child: Stack(children: [
              Positioned.fill(
                  child: KeyboardDismissArea(
                  child: _loading
                      ? const _GroupSkeleton()
                      : _streamError
                          ? _GroupErrorState(onRetry: _retrySubscribe)
                          : _msgs.isEmpty
                              // Хоосон төлөв — апп даяарх нэгдсэн EmptyState (icon хувилбар)
                              ? EmptyState(
                                  icon: Icons.groups_rounded,
                                  title: tr('Мессеж алга байна'),
                                  subtitle: tr('Группийн яриа эхлүүлээрэй!'))
                              : ListView.builder(
                                  controller: _scroll,
                                  reverse: true,
                                  // Glass app bar-ын доороос эхэлж, гүйлгэхэд арын шилээр орно
                                  padding: EdgeInsets.fromLTRB(
                                      20,
                                      MediaQuery.paddingOf(context).top +
                                          chatToolbarHeight(context) +
                                          12,
                                      20,
                                      12),
                                  itemCount: _msgs.length +
                                      (_pages.complete ? 0 : 1),
                                  findChildIndexCallback: _rowOfKey,
                                  itemBuilder: (_, fromNewest) {
                                    if (fromNewest == _msgs.length) {
                                      return const OlderMessagesComing();
                                    }
                                    final i = _msgs.length - 1 - fromNewest;
                                    final m = _msgs[i];
                                    final id = m['id'] as String;
                                    final text = m['body'] as String? ?? '';
                                    final answered = _msgs
                                        .where((x) => x['id'] == m['reply_to'])
                                        .firstOrNull;
                                    final given = _reactionsOf(m);
                                    // Under my newest message only.
                                    final seenBy = i ==
                                            _msgs.lastIndexWhere((x) =>
                                                x['sender_id'] == _myId)
                                        ? _seenBy(m)
                                        : const <String>[];
                                    final isMe = m['sender_id'] == _myId;
                                    final sender = _profiles[m['sender_id']] ??
                                        _others[m['sender_id']];
                                    final uname =
                                        ((sender?['username'] as String?) ??
                                                '...')
                                            .replaceAll('@', '');
                                    final time = m['created_at'] as String?;
                                    // Огнооны pill — өдөр солигдох мөрөнд
                                    final showDate = i == 0 ||
                                        !_sameDay(
                                            time,
                                            _msgs[i - 1]['created_at']
                                                as String?);
                                    // Bubble GROUP — дараалсан ижил илгээгчийг нягт багцална
                                    final nextSameDay = i < _msgs.length - 1 &&
                                        _sameDay(
                                            _msgs[i + 1]['created_at']
                                                as String?,
                                            time);
                                    final prevSame = !showDate &&
                                        _msgs[i - 1]['sender_id'] ==
                                            m['sender_id'];
                                    final nextSame = nextSameDay &&
                                        _msgs[i + 1]['sender_id'] ==
                                            m['sender_id'];
                                    return Column(
                                        key: ValueKey<Object?>(m['id']),
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          if (showDate)
                                            Center(
                                                child: Padding(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                        vertical: 12),
                                                    child: _DateChip(
                                                        label: chatDayLabelOf(
                                                            time)))),
                                          AnimatedContainer(
                                              key: _messageKeys.putIfAbsent(
                                                  id, GlobalKey.new),
                                              duration: const Duration(
                                                  milliseconds: 300),
                                              decoration: BoxDecoration(
                                                  borderRadius: AppRadii.mdR,
                                                  color: _flashId == id
                                                      ? AppColors.accentPurple
                                                          .withValues(
                                                              alpha: 0.22)
                                                      : Colors.transparent),
                                              child: Tooltip(
                                              message: isMe
                                                  ? ''
                                                  : tr('Удаан дараад хариу үйлдэл эсвэл мэдээлэх'),
                                              child: Semantics(
                                                  customSemanticsActions: isMe
                                                      ? null
                                                      : {
                                                          CustomSemanticsAction(
                                                                  label:
                                                                      tr('Мессежийг мэдээлэх')):
                                                              () => _report(id),
                                                        },
                                                  child: SwipeToReply(
                                                      onReply: () =>
                                                          _startReply(m),
                                                      child: GestureDetector(
                                                      onTap: linkTap(
                                                          context, text),
                                                      // A vote would wait for the
                                                      // second tap.
                                                      onDoubleTap: m['poll_id'] !=
                                                              null
                                                          ? null
                                                          : () =>
                                                              _react(m, '❤️'),
                                                      onLongPress: () =>
                                                          _messageMenu(m),
                                                      child: _GroupBubble(
                                                        text: text,
                                                        unsent:
                                                            m['unsent_at'] !=
                                                                null,
                                                        replyText: m['reply_to'] ==
                                                                null
                                                            ? null
                                                            : answered == null
                                                                ? tr('Өмнөх мессеж')
                                                                : '${_senderName(answered['sender_id'])}: ${shownBody(answered['body'] as String? ?? '')}',
                                                        onReplyTap: () =>
                                                            _showMessage(
                                                                m['reply_to']
                                                                    as String),
                                                        isMe: isMe,
                                                        mediaPath:
                                                            m['media_path']
                                                                as String?,
                                                        poll: _polls[
                                                            m['poll_id']],
                                                        onVote: _vote,
                                                        onClosePoll: _closePoll,
                                                        // Нэр — зөвхөн группийн ЭХНИЙ bubble дээр
                                                        senderName:
                                                            (!isMe && !prevSame)
                                                                ? uname
                                                                : null,
                                                        senderInitial: uname
                                                                .isNotEmpty
                                                            ? uname[0]
                                                                .toUpperCase()
                                                            : '?',
                                                        avatarUrl: sender?[
                                                                'avatar_url']
                                                            as String?,
                                                        onAvatarTap: () =>
                                                            context.push(
                                                                '/creator/${m['sender_id']}'),
                                                        isFirstInGroup:
                                                            !prevSame,
                                                        isLastInGroup:
                                                            !nextSame,
                                                        time: _timeStr(time),
                                                      )))))),
                                          if (given.isNotEmpty)
                                            ReactionPill(
                                                key: ValueKey('reactions-$id'),
                                                given: given.values
                                                    .whereType<String>(),
                                                isMe: isMe,
                                                onTap: () =>
                                                    _showReactions(m)),
                                          if (seenBy.isNotEmpty)
                                            Align(
                                                alignment:
                                                    Alignment.centerRight,
                                                child: InkWell(
                                                    key: const ValueKey(
                                                        'group-seen'),
                                                    borderRadius:
                                                        AppRadii.pillR,
                                                    onTap: () =>
                                                        _showSeen(seenBy),
                                                    child: Padding(
                                                        padding:
                                                            const EdgeInsets
                                                                .fromLTRB(
                                                                12, 2, 6, 10),
                                                        child: Text(
                                                            seenBy.length == 1
                                                                ? tr('{0} үзсэн', [
                                                                    _senderName(
                                                                        seenBy
                                                                            .first)
                                                                  ])
                                                                : tr('{0} хүн үзсэн',
                                                                    [seenBy.length]),
                                                            style: AppTextStyles
                                                                .bodyXs
                                                                .copyWith(
                                                                    color: AppColors
                                                                        .accentText,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w600))))),
                                        ]);
                                  }))),
              if (_msgs.isNotEmpty)
                ToLatestButton(
                    scroll: _scroll,
                    newest: _msgs.last['id'],
                    count: _msgs.length),
          ])),

          // ── Composer dock — дээд булан 28 шилэн панел: pill 52 + gradient FAB 44 ──
          Container(
              decoration: BoxDecoration(
                  color: AppColors.bgElevated.withValues(alpha: 0.9),
                  borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(AppRadii.xl)),
                  border: Border(top: BorderSide(color: AppColors.hairline2)),
                  boxShadow: AppColors.shadowDock),
              child: SafeArea(
                  top: false,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (_replyTo case final answered?)
                      ReplyPreview(
                          title: answered['sender_id'] == _myId
                              ? tr('Өөртөө хариулж байна')
                              : tr('{0}-д хариулж байна',
                                  [_senderName(answered['sender_id'])]),
                          body: answered['body'] as String? ?? '',
                          onClose: () => setState(() => _replyTo = null)),
                    Align(
                        alignment: Alignment.centerLeft,
                        child: TagSuggestions(
                            controller: _ctrl,
                            maxLength: 4000,
                            among: () => _profiles.values.toList(),
                            padding:
                                const EdgeInsets.fromLTRB(16, 10, 16, 0))),
                    _voice
                      ? VoiceRecordBar(onSend: _sendVoice, onClose: _closeVoice)
                      : Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                          child: Row(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Padding(
                                    padding: const EdgeInsets.only(
                                        bottom: AppSpacing.x1),
                                    child: SizedBox.square(
                                        dimension: 44,
                                        child: _attaching
                                            ? const Padding(
                                                padding: EdgeInsets.all(
                                                    AppSpacing.x3),
                                                child:
                                                    CircularProgressIndicator(
                                                        strokeWidth: 2))
                                            : IconButton(
                                                key: const ValueKey(
                                                    'chat-attach'),
                                                tooltip: tr('Нэмэх'),
                                                style: IconButton.styleFrom(
                                                    backgroundColor:
                                                        AppColors.accentStart),
                                                onPressed: _attach,
                                                icon: const Icon(
                                                    Icons.add_rounded,
                                                    color: Colors.white)))),
                                const SizedBox(width: AppSpacing.x2),
                                // Шилэн pill — текст сунадаг, хүрээгүй TextField
                                Expanded(
                                    child: Container(
                                        constraints:
                                            const BoxConstraints(minHeight: 52),
                                        decoration: BoxDecoration(
                                            color: AppColors.bgSurface,
                                            borderRadius: AppRadii.lgR),
                                        child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.end,
                                            children: [
                                          const SizedBox(width: 4),
                                          IconButton(
                                              onPressed: _toggleEmoji,
                                              tooltip: 'Emoji / Sticker',
                                              icon: SculptedIcon(
                                                  _showEmoji
                                                      ? Icons.keyboard_outlined
                                                      : Icons
                                                          .emoji_emotions_outlined,
                                                  size: 22,
                                                  color: _showEmoji
                                                      ? AppColors.neonCyan
                                                      : AppColors
                                                          .textSecondary)),
                                          Expanded(
                                              child: TextField(
                                                  controller: _ctrl,
                                                  focusNode: _composerFocus,
                                                  onTap: () {
                                                    if (_showEmoji) {
                                                      setState(() =>
                                                          _showEmoji = false);
                                                    }
                                                  },
                                                  minLines: 1,
                                                  maxLines:
                                                      chatComposerMaxLines,
                                                  maxLength: 4000,
                                                  style: AppTextStyles.bodyMd
                                                      .copyWith(
                                                          color: AppColors
                                                              .textPrimary),
                                                  textInputAction:
                                                      chatReturnKey,
                                                  cursorColor:
                                                      AppColors.neonCyan,
                                                  // Sending keeps the keyboard.
                                                  onEditingComplete: () {},
                                                  onSubmitted: (_) => _send(),
                                                  decoration: InputDecoration(
                                                      counterText: '',
                                                      hintText:
                                                          tr('Мессеж бичих...'),
                                                      hintStyle: AppTextStyles
                                                          .bodyMd
                                                          .copyWith(
                                                              color: AppColors
                                                                  .textTertiary),
                                                      contentPadding:
                                                          const EdgeInsets
                                                              .symmetric(
                                                              horizontal: 4,
                                                              vertical: 15),
                                                      isDense: true,
                                                      border: InputBorder.none,
                                                      enabledBorder:
                                                          InputBorder.none,
                                                      focusedBorder:
                                                          InputBorder.none))),
                                          ValueListenableBuilder<bool>(
                                              valueListenable: _canSend,
                                              builder: (_, written, __) => written
                                                  ? const SizedBox(width: 8)
                                                  : IconButton(
                                                      key: const ValueKey(
                                                          'chat-photo'),
                                                      onPressed: _attaching
                                                          ? null
                                                          : () => _pickMedia(
                                                              ChatMediaPicker
                                                                  .instance
                                                                  .gallery),
                                                      tooltip:
                                                          tr('Зураг, бичлэг илгээх'),
                                                      icon: SculptedIcon(
                                                          Icons.image_outlined,
                                                          size: 22,
                                                          color: AppColors
                                                              .textSecondary))),
                                          const SizedBox(width: 6),
                                        ]))),
                                const SizedBox(width: 10),
                                // SEND — gradient circle FAB 44 + glow.
                                // Composer хоосон үед: glow-гүй, бүдэг дүүргэлт, дарагдахгүй.
                                Padding(
                                    padding: const EdgeInsets.only(
                                        bottom: AppSpacing.x1),
                                    child: ValueListenableBuilder<bool>(
                                        valueListenable: _canSend,
                                        builder: (_, canSend, __) {
                                          if (!canSend &&
                                              !_sending &&
                                              VoiceRecorder
                                                  .instance.available) {
                                            return VoiceStartButton(
                                                onTap: _attaching
                                                    ? null
                                                    : () => setState(
                                                        () => _voice = true));
                                          }
                                          final lit = canSend || _sending;
                                          return Semantics(
                                              button: true,
                                              enabled: canSend && !_sending,
                                              label: tr('Мессеж илгээх'),
                                              child: Tooltip(
                                                  message: tr('Мессеж илгээх'),
                                                  child: _ScaleTap(
                                                    onTap:
                                                        (canSend && !_sending)
                                                            ? _send
                                                            : null,
                                                    child: AnimatedContainer(
                                                        duration: const Duration(
                                                            milliseconds: 180),
                                                        curve: Curves.easeOut,
                                                        width: 44,
                                                        height: 44,
                                                        decoration: BoxDecoration(
                                                            shape:
                                                                BoxShape.circle,
                                                            gradient: lit
                                                                ? AppColors
                                                                    .accentGradient
                                                                : null,
                                                            color: lit
                                                                ? null
                                                                : AppColors
                                                                    .bgSurface,
                                                            boxShadow: lit
                                                                ? AppColors.glowShadow(AppColors.accentStart,
                                                                    alpha: 0.45,
                                                                    blur: 18,
                                                                    offset: const Offset(
                                                                        0, 8))
                                                                : null),
                                                        child: _sending
                                                            ? const Padding(
                                                                padding:
                                                                    EdgeInsets.all(
                                                                        12),
                                                                child: CircularProgressIndicator(
                                                                    color: Colors
                                                                        .white,
                                                                    strokeWidth: 2))
                                                            : SculptedIcon(AppIcons.send, color: lit ? Colors.white : AppColors.textTertiary, size: 19, active: lit, onDark: lit)),
                                                  )));
                                        })),
                              ])),
                    if (_showEmoji && !_voice)
                      ChatEmojiPanel(
                          onEmoji: _addEmoji,
                          onSticker: (s) => _send(s)),
                  ]))),
        ]),
      ]),
    );
  }

  // created_at нь UTC — орон нутгийн огноогоор бүлэглэнэ
  bool _sameDay(String? a, String? b) {
    if (a == null || b == null) return false;
    final da = DateTime.parse(a).toLocal();
    final db = DateTime.parse(b).toLocal();
    return da.year == db.year && da.month == db.month && da.day == db.day;
  }

  String _timeStr(String? iso) {
    if (iso == null) return '';
    final d = DateTime.parse(iso).toLocal();
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }
}

class _GroupBubble extends StatelessWidget {
  final String text;
  final bool isMe;
  final String? senderName; // зөвхөн бүлгийн эхний мессежид
  final String senderInitial;
  final String? avatarUrl;
  final VoidCallback? onAvatarTap; // opens the sender's profile
  // Bubble GROUP байрлал — radius, зай, avatar, цаг эндээс шалтгаална
  final bool isFirstInGroup;
  final bool isLastInGroup;
  final String time;
  final String? mediaPath; // a photo, video, voice message or file
  final GroupPoll? poll;
  final void Function(GroupPoll poll, Set<int> choices)? onVote;
  final void Function(GroupPoll poll)? onClosePoll;
  final String? replyText; // the message this one answers
  final VoidCallback? onReplyTap;
  final bool unsent; // taken back: [text] says so
  const _GroupBubble({
    required this.text,
    this.replyText,
    this.onReplyTap,
    this.unsent = false,
    this.mediaPath,
    this.poll,
    this.onVote,
    this.onClosePoll,
    required this.isMe,
    required this.time,
    this.senderName,
    this.senderInitial = '?',
    this.avatarUrl,
    this.onAvatarTap,
    this.isFirstInGroup = true,
    this.isLastInGroup = true,
  });

  // Группийн байрлалаас хамаарсан radius — зөвхөн сүүлийнх нь "сүүл"-тэй
  BorderRadius get _radius {
    const r = Radius.circular(AppRadii.lg);
    const mid = Radius.circular(6);
    const tail = Radius.circular(4);
    if (isMe) {
      return BorderRadius.only(
          topLeft: r,
          bottomLeft: r,
          topRight: isFirstInGroup ? r : mid,
          bottomRight: isLastInGroup ? tail : mid);
    }
    return BorderRadius.only(
        topRight: r,
        bottomRight: r,
        topLeft: isFirstInGroup ? r : mid,
        bottomLeft: isLastInGroup ? tail : mid);
  }

  // Минийх — тунгалаг биш purpleGradient (цагаан текст 5.2:1+);
  // тэднийх — намуун өнгө. Хүрээ, сүүдэргүй.
  BoxDecoration get _decoration => BoxDecoration(
      gradient: isMe ? AppColors.purpleGradient : null,
      color: isMe ? null : AppColors.bgSurface,
      borderRadius: _radius);

  Widget _words(double maxWidth) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(maxWidth: maxWidth),
        decoration: _decoration,
        child: MessageText(text, isMe: isMe),
      );

  /// What was sent: words, or a poll, place, photo, video, voice message or
  /// file.
  Widget _content(BuildContext context) {
    final maxWidth = MediaQuery.sizeOf(context).width * kBubbleMaxWidthFactor;
    if (unsent) {
      return Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration:
              BoxDecoration(color: AppColors.quiet, borderRadius: _radius),
          child: Text(shownBody(text),
              style: AppTextStyles.bodyMd.copyWith(
                  color: AppColors.textSecondary,
                  fontStyle: FontStyle.italic)));
    }
    final poll = this.poll;
    if (poll != null) {
      return GroupPollCard(
          poll: poll,
          width: maxWidth,
          onVote: (choices) => onVote?.call(poll, choices),
          onClose: () => onClosePoll?.call(poll));
    }
    final place = locationIn(text);
    if (place != null) {
      return LocationMessageTile(
          at: place, name: placeNameIn(text), maxWidth: maxWidth);
    }
    final path = mediaPath;
    if (path == null || path.isEmpty) {
      if (isOwlSticker(text)) {
        return OwlSticker(text, size: 148, animated: true);
      }
      return isEmojiOnly(text)
          ? Text(text, style: const TextStyle(fontSize: 46))
          : withSharedCard(text,
              bubble: _words(maxWidth), maxWidth: maxWidth, isMe: isMe);
    }
    final url = chatMediaUrl(path);
    final kind = chatMediaKind(path);
    if (kind == ChatMediaKind.voice) {
      return VoiceMessageTile(
          key: ValueKey(path),
          url: url,
          length: voiceLengthIn(text),
          isMe: isMe,
          decoration: _decoration);
    }
    if (kind == ChatMediaKind.file) {
      return FileMessageTile(
          url: url,
          name: fileNameIn(text, path),
          isMe: isMe,
          decoration: _decoration,
          maxWidth: maxWidth);
    }
    final label = kind == ChatMediaKind.video ? chatVideoLabel : chatPhotoLabel;
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment:
            isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (kind == ChatMediaKind.video)
            ChatVideoTile(
                videoUrl: url,
                maxWidth: maxWidth * .85,
                onTap: () => showChatVideo(context, url,
                    onSave: savesMedia
                        ? () => saveChatMedia(context, url)
                        : null))
          else
            PhotoMessageTile(url: url, maxWidth: maxWidth * .85),
          if (text.isNotEmpty && text != label) ...[
            const SizedBox(height: AppSpacing.x1),
            _words(maxWidth),
          ],
        ]);
  }

  @override
  Widget build(BuildContext context) {
    final reply = replyText;
    final bubble = reply == null
        ? _content(context)
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment:
                isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: [
                QuotedMessage(reply,
                    maxWidth:
                        MediaQuery.sizeOf(context).width * kBubbleMaxWidthFactor,
                    onTap: onReplyTap),
                _content(context),
              ]);

    // Партнёрын мөр: группийн СҮҮЛИЙН bubble дээр л avatar 28 харагдана
    final row = isMe
        ? Align(alignment: Alignment.centerRight, child: bubble)
        : Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            if (isLastInGroup)
              GestureDetector(
                  key: const ValueKey('message-avatar'),
                  behavior: HitTestBehavior.opaque,
                  onTap: onAvatarTap,
                  child: AppAvatar(
                      imageUrl: avatarUrl, initial: senderInitial, size: 28))
            else
              const SizedBox(width: 28),
            const SizedBox(width: 8),
            Flexible(
                child: Align(alignment: Alignment.centerLeft, child: bubble)),
          ]);

    return Padding(
      // Ижил илгээгчийн дараалсан bubble-ууд 2px-ээр нягтарна
      padding: EdgeInsets.only(bottom: isLastInGroup ? 10 : 2),
      child: Column(
          crossAxisAlignment:
              isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            if (senderName != null)
              Padding(
                  padding: const EdgeInsets.only(left: 40, bottom: 3),
                  // Илгээгчийн нэр — группийн ЭХНИЙ bubble дээр (cyan micro)
                  child: Text('@$senderName',
                      style: AppTextStyles.bodyXs.copyWith(
                          color: AppColors.neonCyan,
                          fontWeight: FontWeight.w700))),
            row,
            // Цаг (micro) — зөвхөн группийн сүүлийн bubble дор
            if (isLastInGroup)
              Padding(
                  padding: EdgeInsets.only(
                      top: 3, left: isMe ? 0 : 42, right: isMe ? 6 : 0),
                  child: Text(time,
                      style: AppTextStyles.bodyXs
                          .copyWith(color: AppColors.textSecondary))),
          ]),
    );
  }
}

// ── Огнооны шилэн pill (Өнөөдөр / Өчигдөр / M/D) ──
class _DateChip extends StatelessWidget {
  final String label;
  const _DateChip({required this.label});
  @override
  Widget build(BuildContext context) {
    // Web perf — BackdropFilter-гүй glass chip
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration:
          BoxDecoration(color: AppColors.quiet, borderRadius: AppRadii.pillR),
      child: Text(label,
          style:
              AppTextStyles.labelSm.copyWith(color: AppColors.textSecondary)),
    );
  }
}

// ── Шилэн групп app bar — back circle · gradient групп avatar 42 · нэр + гишүүд micro ──
class _GroupGlassAppBar extends StatelessWidget implements PreferredSizeWidget {
  final double height;
  final String name;
  final String? photo;
  final int memberCount;
  final VoidCallback onBack;
  final VoidCallback onTapHeader;
  final VoidCallback onSearch;
  final ValueListenable<String?> writer;
  final String Function(Object? id) nameOf;
  const _GroupGlassAppBar(
      {required this.height,
      required this.name,
      required this.photo,
      required this.memberCount,
      required this.onBack,
      required this.onTapHeader,
      required this.onSearch,
      required this.writer,
      required this.nameOf});

  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top;
    // Web perf — BackdropFilter-гүй glass (өндөр alpha-аар)
    return ClipRRect(
      borderRadius:
          const BorderRadius.vertical(bottom: Radius.circular(AppRadii.lg)),
      child: Container(
          padding: EdgeInsets.fromLTRB(12, topPad + 6, 10, 8),
          decoration: BoxDecoration(
              color: AppColors.bgElevated,
              border: Border(bottom: BorderSide(color: AppColors.hairline2))),
          child: Row(children: [
            // Буцах — апп даяар нэг л хэлбэр (GlassIconButton)
            GlassIconButton(
                icon: AppIcons.back,
                iconSize: 24,
                tooltip: tr('Буцах'),
                onTap: onBack),
            const SizedBox(width: 6),
            Expanded(
                child: _HeaderTap(
                    onTap: onTapHeader,
                    child: Row(children: [
                      GroupAvatar(photo: photo, size: 42),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                            Text(name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyles.h2.copyWith(height: 1.2)),
                            const SizedBox(height: 2),
                            // I am a member myself: none means not read yet.
                            ValueListenableBuilder<String?>(
                                valueListenable: writer,
                                builder: (_, who, __) => Text(
                                    who != null
                                        ? tr('{0} бичиж байна…', [nameOf(who)])
                                        : memberCount == 0
                                            ? tr('Гишүүд · харах')
                                            : tr('{0} гишүүн · харах',
                                                [memberCount]),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyles.bodyXs.copyWith(
                                        color: who != null
                                            ? AppColors.accentText
                                            : AppColors.textTertiary,
                                        height: 1.2,
                                        fontWeight: FontWeight.w600))),
                          ])),
                    ]))),
            const SizedBox(width: 4),
            GlassIconButton(
                key: const ValueKey('group-search'),
                icon: AppIcons.search,
                iconSize: 20,
                tooltip: tr('Чатаас хайх'),
                onTap: onSearch),
            GlassIconButton(
                icon: Icons.people_alt_outlined,
                iconSize: 19,
                tooltip: tr('Гишүүд'),
                onTap: onTapHeader),
          ])),
    );
  }
}

// ── Aurora glow backdrop (radial cyan/magenta wash on void) ──
class _AuroraBackdrop extends StatelessWidget {
  const _AuroraBackdrop();
  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(color: AppColors.bgBase),
      child: Stack(children: [
        Positioned(
            top: -40,
            right: -30,
            child: _glow(220, AppColors.accentPurple.withValues(alpha: 0.18))),
        Positioned(
            bottom: -60,
            left: -40,
            child: _glow(240, AppColors.neonCyan.withValues(alpha: 0.10))),
      ]),
    );
  }

  Widget _glow(double size, Color c) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [c, Colors.transparent]),
        ),
      );
}

// ── App bar гарчиг дээр hover cursor нэмэх wrapper ──
class _HeaderTap extends StatelessWidget {
  final Widget child;
  final VoidCallback onTap;
  const _HeaderTap({required this.child, required this.onTap});
  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
            onTap: onTap, behavior: HitTestBehavior.opaque, child: child),
      );
}

// ── Web hover + дарахад агших tap wrapper (локал) ──
class _ScaleTap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const _ScaleTap({required this.child, this.onTap});
  @override
  State<_ScaleTap> createState() => _ScaleTapState();
}

class _ScaleTapState extends State<_ScaleTap> {
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      child: GestureDetector(
        onTap: widget.onTap,
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapUp: enabled ? (_) => setState(() => _down = false) : null,
        onTapCancel: enabled ? () => setState(() => _down = false) : null,
        behavior: HitTestBehavior.opaque,
        child: AnimatedScale(
          scale: _down ? 0.92 : 1,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: widget.child,
        ),
      ),
    );
  }
}

// ── Групп ачааллах skeleton ──
// The shared pulse: the same rhythm as every other loading page, and still
// for someone who turned motion off.
class _GroupSkeleton extends StatelessWidget {
  const _GroupSkeleton();

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.sizeOf(context).width;
    return SkeletonPulse(
      child: ListView(
        // Glass app bar-ын доороос эхэлнэ
        padding: EdgeInsets.fromLTRB(
            20,
            MediaQuery.paddingOf(context).top +
                chatToolbarHeight(context) +
                16,
            20,
            12),
        physics: const NeverScrollableScrollPhysics(),
        children: [
          for (var i = 0; i < 7; i++)
            Align(
                alignment:
                    i.isEven ? Alignment.centerLeft : Alignment.centerRight,
                child: Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  height: 38,
                  width: w * (0.32 + (i % 3) * 0.12),
                  decoration: BoxDecoration(
                      color: AppColors.bgSurface,
                      borderRadius: BorderRadius.circular(AppRadii.md)),
                )),
        ],
      ),
    );
  }
}

// ── Realtime stream алдаа — retry ──
class _GroupErrorState extends StatelessWidget {
  final VoidCallback onRetry;
  const _GroupErrorState({required this.onRetry});
  @override
  Widget build(BuildContext context) => Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
        SculptedIcon(Icons.wifi_off_rounded,
            color: AppColors.textTertiary, size: 44),
        const SizedBox(height: 12),
        Text(tr('Мессеж ачаалж чадсангүй'),
            style:
                AppTextStyles.bodyMd.copyWith(color: AppColors.textSecondary)),
        const SizedBox(height: 16),
        // Нэгдсэн primary CTA — GradientButton (md)
        GradientButton(
            label: tr('Дахин оролдох'),
            onPressed: onRetry,
            size: GradientButtonSize.md,
            fullWidth: false),
      ]));
}

/// Группд гишүүн нэмэх sheet — debounce хайлт + сонголт → id жагсаалт буцаана
class _AddMemberSheet extends StatefulWidget {
  final Set<String> existingIds;
  final String ownerId;
  final bool Function() isCurrent;
  const _AddMemberSheet(
      {required this.existingIds,
      required this.ownerId,
      required this.isCurrent});
  @override
  State<_AddMemberSheet> createState() => _AddMemberSheetState();
}

class _AddMemberSheetState extends State<_AddMemberSheet> {
  final _searchCtrl = TextEditingController();
  List<Map<String, dynamic>> _results = [];
  final Map<String, Map<String, dynamic>> _selected = {};
  bool _loading = false;
  bool _failed = false;
  Timer? _debounce;
  int _reqSeq = 0; // stale-response race-ээс сэргийлэх дараалал

  String get _myId => widget.ownerId;
  bool get _active => mounted && widget.isCurrent();

  @override
  void initState() {
    super.initState();
    _search('');
  }

  void _onChanged(String q) {
    if (!_active) return;
    _debounce?.cancel();
    ++_reqSeq;
    setState(() {
      _results = [];
      _loading = true;
      _failed = false;
    });
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(q));
  }

  Future<void> _search(String q) async {
    if (!_active) return;
    final seq = ++_reqSeq;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      // The people I follow first; a name finds everyone.
      const people = PeopleService();
      final rows = q.trim().isEmpty
          ? await people.following(_myId)
          : await people.search(q, _myId);
      if (!_active || seq != _reqSeq) return;
      setState(() {
        _results =
            rows.where((u) => !widget.existingIds.contains(u['id'])).toList();
        _loading = false;
      });
    } catch (_) {
      if (!_active || seq != _reqSeq) return;
      setState(() {
        _results = [];
        _loading = false;
        _failed = true;
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<AuthState>(
        stream: SupabaseService.client.auth.onAuthStateChange,
        // Full width: the M3 sheet's width is loose, so a lone Text would
        // shrink the whole sheet to a narrow card.
        builder: (_, __) => !_active
            ? SafeArea(
                child: SizedBox(
                    width: double.infinity,
                    child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(tr('Нэвтрэх хаяг өөрчлөгдсөн байна.'),
                            textAlign: TextAlign.center))))
            : Padding(
                padding: EdgeInsets.only(
                    bottom: MediaQuery.viewInsetsOf(context).bottom),
                child: SizedBox(
                  height: MediaQuery.sizeOf(context).height * 0.72,
                  // The theme's drag handle (showDragHandle) is the grabber.
                  child: Column(children: [
                    AppSheetHeader(title: tr('Гишүүн нэмэх')),
                    // Хайлт — апп даяарх нэгдсэн шилэн pill талбар (48)
                    Padding(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                        child: SearchField(
                            controller: _searchCtrl,
                            onChanged: _onChanged,
                            hint: tr('Хэрэглэгч хайх...'))),
                    Expanded(
                        child: _loading && _results.isEmpty
                            ? Center(
                                child: CircularProgressIndicator(
                                    color: AppColors.accentText,
                                    strokeWidth: 2))
                            : _failed
                                ? Center(
                                    child: TextButton(
                                        onPressed: () =>
                                            _search(_searchCtrl.text),
                                        child: Text(
                                            tr('Хайж чадсангүй. Дахин оролдох'))))
                                : _results.isEmpty
                                    ? Center(
                                        child: Text(tr('Хэрэглэгч олдсонгүй'),
                                            style: AppTextStyles.bodyMd
                                                .copyWith(
                                                    color: AppColors
                                                        .textSecondary)))
                                    : ListView.builder(
                                        itemCount: _results.length,
                                        itemBuilder: (_, i) {
                                          final u = _results[i];
                                          final id = u['id'] as String;
                                          final uname =
                                              (u['username'] as String? ??
                                                      'user')
                                                  .replaceAll('@', '');
                                          final sel = _selected.containsKey(id);
                                          return ListTile(
                                            onTap: () {
                                              if (!_active) return;
                                              setState(() => sel
                                                  ? _selected.remove(id)
                                                  : _selected[id] = u);
                                            },
                                            leading: AppAvatar(
                                                imageUrl:
                                                    u['avatar_url'] as String?,
                                                initial: uname.isNotEmpty
                                                    ? uname[0].toUpperCase()
                                                    : '?',
                                                size: 40),
                                            title: Text('@$uname',
                                                style: AppTextStyles.labelMd
                                                    .copyWith(
                                                        color: AppColors
                                                            .textPrimary)),
                                            trailing: Container(
                                                width: 24,
                                                height: 24,
                                                decoration: BoxDecoration(
                                                    shape: BoxShape.circle,
                                                    gradient: sel
                                                        ? AppColors
                                                            .accentGradient
                                                        : null,
                                                    border: sel
                                                        ? null
                                                        : Border.all(
                                                            color: AppColors
                                                                .hairline2,
                                                            width: 1.5)),
                                                child: sel
                                                    ? const SculptedIcon(
                                                        Icons.check,
                                                        size: 15,
                                                        color: Colors.white,
                                                        onDark: true)
                                                    : null),
                                          );
                                        })),
                    SafeArea(
                        top: false,
                        child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
                            // Primary товч — нэгдсэн GradientButton (DS-03).
                            // Sheet-ийг өөрийнх нь context-оор хаана.
                            child: GradientButton(
                                label: _selected.isEmpty
                                    ? tr('Хэрэглэгч сонгоно уу')
                                    : tr('Нэмэх ({0})', [_selected.length]),
                                onPressed: _selected.isEmpty
                                    ? null
                                    : () {
                                        if (_active) {
                                          Navigator.of(context)
                                              .pop(_selected.keys.toList());
                                        }
                                      }))),
                  ]),
                ),
              ));
  }
}

class _RenameGroupDialog extends StatefulWidget {
  final String name;
  const _RenameGroupDialog({required this.name});
  @override
  State<_RenameGroupDialog> createState() => _RenameGroupDialogState();
}

class _RenameGroupDialogState extends State<_RenameGroupDialog> {
  late final _ctrl = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(tr('Нэр солих')),
        content: TextField(
            key: const ValueKey('group-name'),
            controller: _ctrl,
            autofocus: true,
            maxLength: 60,
            decoration: InputDecoration(hintText: tr('Группийн нэр'))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('Болих'))),
          ValueListenableBuilder<TextEditingValue>(
              valueListenable: _ctrl,
              builder: (_, value, __) => TextButton(
                  key: const ValueKey('group-name-save'),
                  onPressed: value.text.trim().isEmpty
                      ? null
                      : () => Navigator.pop(context, value.text.trim()),
                  child: Text(tr('Хадгалах')))),
        ],
      );
}
