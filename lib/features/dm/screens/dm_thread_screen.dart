import 'dart:async';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, mapEquals, ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/keyboard_dismiss_area.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/constants/stickers.dart';
import '../../../core/widgets/owl_sticker.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/providers/user_settings_provider.dart';
import '../widgets/chat_tokens.dart';
import '../widgets/chat_emoji_panel.dart';
import '../services/chat_typing.dart';
import '../services/chat_pages.dart';
import '../widgets/chat_search.dart';
import '../../discovery/services/discovery_service.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../../auth/providers/auth_provider.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/photo_viewer.dart';
import '../../../core/services/clipboard_image.dart';
import '../../../models/user_profile.dart';
import '../services/chat_unread.dart';
import '../services/chat_attachments.dart';
import '../services/chat_media.dart';
import '../services/chat_mutes.dart';
import '../services/chat_states.dart';
import '../../../core/services/screen_cache.dart';
import '../widgets/chat_attach_sheet.dart';
import '../widgets/chat_attachment_tiles.dart';
import '../widgets/chat_composer.dart';
import '../widgets/chat_dates.dart';
import '../widgets/chat_media_preview.dart';
import '../widgets/chat_video.dart';
import '../widgets/message_text.dart';
import '../widgets/voice_message.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthChangeEvent;
import '../../calls/screens/call_screen.dart' show CallScreen;
import '../../calls/widgets/call_log_tile.dart';
import '../../calls/widgets/incoming_call_watcher.dart' show startCallFlow;
import '../../live/services/media_service.dart';
import '../../../core/l10n/tr.dart';

class DmThreadScreen extends ConsumerStatefulWidget {
  final String threadId; // partner's user_id
  final String? replyNote; // note-д хариулж байгаа бол түүний текст
  const DmThreadScreen({super.key, required this.threadId, this.replyNote});

  /// A deleted chat must not come back from memory when it is opened again.
  static void forget(String me, String partner) {
    final key = ScreenCache.key(me, partner);
    _DmThreadScreenState._seen.remove(key);
    keepChatDraft(key, '');
  }

  /// Who a chat is with, as the list knows it: the first look at the chat has
  /// their name and picture, not "User", while the server is asked.
  static void introduce(String me, String partner, Map<String, dynamic> who) =>
      _DmThreadScreenState._people.put(ScreenCache.key(me, partner), who);

  @override
  ConsumerState<DmThreadScreen> createState() => _DmThreadScopeState();
}

class _DmThreadScopeState extends ConsumerState<DmThreadScreen> {
  late String? _replyOwner;

  @override
  void initState() {
    super.initState();
    _replyOwner = ref.read(sessionUserIdProvider);
  }

  @override
  void didUpdateWidget(covariant DmThreadScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.threadId != widget.threadId ||
        oldWidget.replyNote != widget.replyNote) {
      _replyOwner = ref.read(sessionUserIdProvider);
    }
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(sessionUserIdProvider);
    if (account == null) {
      return Scaffold(
          body: Center(child: Text(tr('Мессеж үзэхийн тулд нэвтэрнэ үү.'))));
    }
    // A reused route or a new account must never inherit another chat's state.
    return _ScopedDmThread(
        key: ValueKey((account, widget.threadId)),
        accountId: account,
        threadId: widget.threadId,
        replyNote: account == _replyOwner ? widget.replyNote : null);
  }
}

class _ScopedDmThread extends StatefulWidget {
  final String accountId, threadId;
  final String? replyNote;
  const _ScopedDmThread(
      {super.key,
      required this.accountId,
      required this.threadId,
      this.replyNote});
  @override
  State<_ScopedDmThread> createState() => _DmThreadScreenState();
}

class _DmThreadScreenState extends State<_ScopedDmThread>
    with WidgetsBindingObserver {
  late final _ctrl = TextEditingController(text: chatDraft(_seenKey));
  final _scroll = ScrollController();

  /// Илгээх товчны идэвх — товчлуур бүрт бүх дэлгэцийг setState хийхгүйн тулд
  /// зөвхөн энэ notifier дээр сонсогч (send FAB) дахин зурагдана.
  final _canSend = ValueNotifier<bool>(false);

  /// What is shown of [_pages]: without what I took back or deleted.
  List<Map<String, dynamic>> _msgs = [];
  final _pages = ChatPages();
  bool _lookingBack = false; // older messages are on their way

  String get _conversation => ([_myId, widget.threadId]..sort()).join('_');

  List<Map<String, dynamic>> _shownOf(List<Map<String, dynamic>> rows) =>
      _relationship.blocked
          ? []
          : rows
              .where((m) => !_unsent.contains(m['id']))
              .where((m) => !_hiddenForMe.contains(m['id']))
              .where(_visibleAfterHide)
              .toList();

  /// Brings the messages from before the oldest one here.
  Future<void> _loadOlder({int count = ChatPages.size}) async {
    if (_lookingBack || _pages.complete || _pages.rows.isEmpty) return;
    final oldest = ChatPages.at(_pages.rows.first);
    // From before I deleted the chat: nothing older is mine to see.
    if (_hiddenAt?.isAfter(oldest) ?? false) {
      setState(() {
        _pages.complete = true;
        _msgs = List.of(_msgs); // the calls from before come too
      });
      return;
    }
    _lookingBack = true;
    try {
      final data = await SupabaseService.client
          .from('messages')
          .select()
          .eq('conversation_id', _conversation)
          .lt('created_at', oldest.toUtc().toIso8601String())
          .order('created_at')
          .limit(count)
          .timeout(const Duration(seconds: 15));
      if (!_isCurrent) return;
      setState(() {
        _pages.older(data, asked: count);
        _msgs = _shownOf(_pages.rows);
      });
    } catch (_) {
      // Asked again as soon as the list moves.
    } finally {
      _lookingBack = false;
    }
  }

  /// Calls with this person, shown among the messages (newest 50).
  List<CallInfo> _calls = [];

  /// What [_timeline] last merged, and from which two lists. Both lists are
  /// always replaced, never changed in place, so the same two lists mean the
  /// same answer and a rebuild (typing, a reaction) does not sort again.
  List<Map<String, dynamic>>? _timelineRows, _timelineOfMsgs;
  List<CallInfo>? _timelineOfCalls;

  /// Messages and calls in time order; a call is a row with a '_call' key.
  List<Map<String, dynamic>> get _timeline {
    // Calls from before the messages that are here would stand among the
    // wrong ones: they come with the older messages.
    final from = _pages.complete || _msgs.isEmpty
        ? null
        : ChatPages.at(_msgs.first);
    final calls = from == null
        ? _calls
        : [for (final c in _calls) if (!c.createdAt.isBefore(from)) c];
    if (calls.isEmpty) return _msgs;
    final merged = _timelineRows;
    if (merged != null &&
        identical(_timelineOfMsgs, _msgs) &&
        identical(_timelineOfCalls, _calls)) {
      return merged;
    }
    // Each time is read once, not at every comparison of the sort.
    final times = Map<Map<String, dynamic>, DateTime>.identity();
    DateTime at(Map<String, dynamic> row) => times[row] ??=
        DateTime.tryParse(row['created_at'] as String? ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);
    final rows = [
      ..._msgs,
      for (final call in calls)
        {
          'id': 'call:${call.id}',
          'sender_id': '__call__',
          'created_at': call.createdAt.toUtc().toIso8601String(),
          '_call': call,
        },
    ];
    rows.sort((a, b) => at(a).compareTo(at(b)));
    _timelineOfMsgs = _msgs;
    _timelineOfCalls = _calls;
    return _timelineRows = rows;
  }

  /// A call screen closed (it ticks while being disposed): reload after.
  void _onCallHistory() => Future.microtask(_loadCalls);

  Future<void> _loadCalls() async {
    if (!_isCurrent) return;
    try {
      final calls = await ProviderScope.containerOf(context, listen: false)
          .read(mediaServiceProvider)
          .callsWith(_myId, widget.threadId);
      if (_isCurrent) setState(() => _calls = calls);
    } catch (_) {
      // History is extra: the chat works without it.
    }
  }

  /// messageId -> userId -> emoji (Instagram-style reactions).
  Map<String, Map<String, String>> _reactions = {};
  int _reactionsFor = -1; // how many messages there were at the last answer
  int _reactionsAsked = 0; // only the answer to the newest question counts
  int _reacting = 0; // reactions of mine on their way to the server
  static const _reactionChoices = ['❤️', '😂', '😮', '😢', '😡', '👍'];

  Future<void> _loadReactions() async {
    // Before my own reaction has arrived the answer would lack it.
    if (!_isCurrent || _reacting > 0) return;
    final asked = ++_reactionsAsked;
    final count = _msgs.length;
    try {
      final rows = await SupabaseService.client.rpc('conversation_reactions',
          params: {
            'p_partner': widget.threadId
          }).timeout(const Duration(seconds: 10));
      if (!mounted || !_isCurrent || rows is! List) return;
      if (asked != _reactionsAsked) return;
      _reactionsFor = count;
      final next = <String, Map<String, String>>{};
      for (final row in rows) {
        if (row is! Map) continue;
        final m = row['message_id'], u = row['user_id'], e = row['emoji'];
        if (m is String && u is String && e is String) {
          next.putIfAbsent(m, () => {})[u] = e;
        }
      }
      // Asked every 15 s: the same answer must not rebuild the whole chat.
      if (next.length != _reactions.length ||
          next.entries.any((e) => !mapEquals(e.value, _reactions[e.key]))) {
        setState(() => _reactions = next);
      }
    } catch (_) {
      // Reactions are optional (older backends do not have them).
    }
  }

  Future<void> _react(String messageId, String? emoji) async {
    final me = _myId;
    final previous = _reactions;
    final mine = previous[messageId]?[me];
    final next = emoji == mine ? null : emoji; // same emoji again removes it
    // Felt under the finger, like a like in the feed.
    HapticFeedback.lightImpact();
    ++_reactionsAsked; // an answer on its way is from before this one
    ++_reacting;
    setState(() {
      final copy = {
        for (final e in previous.entries) e.key: {...e.value}
      };
      final forMessage = copy.putIfAbsent(messageId, () => {});
      next == null ? forMessage.remove(me) : forMessage[me] = next;
      _reactions = copy;
    });
    try {
      await SupabaseService.client.rpc('react_to_message', params: {
        'p_message': messageId,
        'p_emoji': next
      }).timeout(const Duration(seconds: 10));
      _typing?.reacted();
    } catch (_) {
      if (mounted) setState(() => _reactions = previous);
    } finally {
      --_reacting;
    }
  }

  /// Message being answered (Instagram swipe/long-press reply).
  Map<String, dynamic>? _replyTo;

  /// "Delete chat" for me: older messages stay hidden on every device.
  DateTime? _hiddenAt;
  bool _pinned = false;
  bool _archived = false;

  /// This chat's message notifications are off (see [MutedChats]).
  bool _muted = false;
  bool _sendingPhoto = false; // a photo or video is being uploaded

  static const photoLabel = chatPhotoLabel;

  bool _chatStateKnown = false;

  Future<void> _loadChatState() async {
    try {
      final states = await loadChatStates(_myId, (rows) {
        if (!mounted) return;
        ProviderScope.containerOf(context, listen: false)
            .read(mutedChatsProvider.notifier)
            .absorb(rows);
      });
      if (mounted) setState(() => _applyChatState(states));
    } catch (_) {
      // What is known stays; when nothing is, the periodic check asks again.
    }
  }

  void _applyChatState(ChatStates states) {
    final state = states[widget.threadId];
    _chatStateKnown = true;
    _hiddenAt = DateTime.tryParse(state?['hidden_at'] as String? ?? '');
    _pinned = state?['pinned_at'] != null;
    _archived = state?['archived_at'] != null;
    _muted = state?['muted_at'] != null;
    if (_hiddenAt != null) _msgs = _msgs.where(_visibleAfterHide).toList();
  }

  bool _visibleAfterHide(Map<String, dynamic> m) {
    final hidden = _hiddenAt;
    if (hidden == null) return true;
    final at = DateTime.tryParse(m['created_at'] as String? ?? '');
    return at == null || at.isAfter(hidden);
  }

  Future<void> _setChatState({bool? pinned, bool hide = false}) async {
    try {
      await SupabaseService.client.rpc('set_chat_state', params: {
        'p_partner': widget.threadId,
        'p_pinned': pinned,
        'p_hide': hide,
      }).timeout(const Duration(seconds: 10));
      noteChatState(_myId, widget.threadId, pinned: pinned, hide: hide);
      if (hide) DmThreadScreen.forget(_myId, widget.threadId);
      if (!mounted) return;
      if (hide) {
        _forgotten = true; // nor kept when this page closes
        context.canPop() ? context.pop() : context.go('/dm');
        return;
      }
      setState(() => _pinned = pinned ?? _pinned);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(_pinned ? tr('Чатыг дээр pin хийлээ') : tr('Pin-ийг болиулав')),
          duration: const Duration(seconds: 2)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              e.toString().contains('Pin limit')
                  ? tr('Дээд тал нь 3 чат pin хийж болно.')
                  : tr('Амжилтгүй боллоо. Дахин оролдоно уу.'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    }
  }

  /// Archive keeps the chat out of the main list until it is restored.
  Future<void> _setArchived(bool archived) async {
    try {
      await SupabaseService.client.rpc('archive_chat', params: {
        'p_partner': widget.threadId,
        'p_archived': archived,
      }).timeout(const Duration(seconds: 10));
      noteChatState(_myId, widget.threadId, archived: archived);
      if (!mounted) return;
      setState(() {
        _archived = archived;
        if (archived) _pinned = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content:
              Text(archived ? tr('Чатыг архивлалаа') : tr('Чатыг архиваас гаргалаа')),
          duration: const Duration(seconds: 2)));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Амжилтгүй боллоо. Дахин оролдоно уу.'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    }
  }

  /// Turns this chat's message notifications off or on again.
  Future<void> _setMuted(bool muted) async {
    final ok = await ProviderScope.containerOf(context, listen: false)
        .read(mutedChatsProvider.notifier)
        .setMuted(widget.threadId, muted);
    if (!mounted) return;
    if (ok) setState(() => _muted = muted);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(ok
          ? SnackBar(
              content: Text(muted
                  ? tr('Энэ чатын мэдэгдлийг хаалаа')
                  : tr('Энэ чатын мэдэгдлийг нээлээ')),
              duration: const Duration(seconds: 2))
          : SnackBar(
              content: Text(tr('Амжилтгүй боллоо. Дахин оролдоно уу.'),
                  style: const TextStyle(color: Colors.white)),
              backgroundColor: AppColors.dangerFill));
  }

  Future<void> _confirmDeleteChat() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: AppColors.bgElevated,
        title: Text(tr('Чатыг устгах уу?'), style: AppTextStyles.h3),
        content: Text(
            tr('Энэ чат зөвхөн таны жагсаалтаас устана. Нөгөө хүн шинэ мессеж бичвэл дахин гарч ирнэ.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text(tr('Болих'))),
          // Устгах баталгаажуулалт — dangerFill дээр цагаан (DS-03).
          FilledButton(
              onPressed: () => Navigator.pop(d, true),
              style: FilledButton.styleFrom(
                  backgroundColor: AppColors.dangerFill,
                  foregroundColor: Colors.white),
              child: Text(tr('Устгах'))),
        ],
      ),
    );
    if (ok == true) await _setChatState(hide: true);
  }

  String? _photoUrl(Map<String, dynamic> m) {
    final path = m['media_path'] as String?;
    if (path == null || path.isEmpty) return null;
    return chatMediaUrl(path);
  }

  /// A voice message or a file; null for words, photos and videos.
  ChatMediaKind? _fileKind(Map<String, dynamic> m) {
    final path = m['media_path'] as String?;
    if (path == null || path.isEmpty) return null;
    final kind = chatMediaKind(path);
    return kind == ChatMediaKind.voice || kind == ChatMediaKind.file
        ? kind
        : null;
  }

  void _startReply(Map<String, dynamic> m) {
    HapticFeedback.selectionClick();
    // Replying ends an edit in progress and gives the draft back, so the
    // edited message's text is never sent as the reply.
    _cancelEdit();
    setState(() {
      _replyTo = m;
      _showEmoji = false;
    });
    // The sheet this was chosen from closed the keyboard; a reply is typed.
    _composerFocus.requestFocus();
  }

  // Kept for what is said after the chat was left: an upload takes a while.
  late ScaffoldMessengerState _messenger;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.of(context);
  }

  void _mediaFailed(String message, {bool settings = false}) {
    if (!_messenger.mounted || SupabaseService.currentUser?.id != _myId) return;
    if (settings) {
      _messenger.showSnackBar(permissionHint(message));
      return;
    }
    // dangerFill дээр цагаан текст (DS-01).
    _messenger.showSnackBar(SnackBar(
        content: Text(message, style: const TextStyle(color: Colors.white)),
        backgroundColor: AppColors.dangerFill));
  }

  /// Sends the message for an uploaded photo or video.
  Future<void> _sendMedia(String path, String caption) async {
    await SupabaseService.client.rpc('send_chat_message', params: {
      'p_receiver': widget.threadId,
      'p_body': caption,
      'p_media_path': path,
      'p_reply': _replyTo?['id'],
    }).timeout(const Duration(seconds: 20),
        onTimeout: () => throw const MaybeSent());
    if (!mounted) return;
    setState(() => _replyTo = null);
    await _loadPartner(force: true);
  }

  /// Nothing is sent straight from the picker (Instagram): the photo or
  /// video opens in a preview first, where a photo can be cropped and
  /// turned and a caption added. What could not be sent opens there again,
  /// with its edits and words; what may have been sent does not, as the chat
  /// has to be looked at first. True when a message was sent.
  Future<bool> _previewAndSend(ChatMediaPick pick) async {
    final typed = _editing == null ? _ctrl.text.trim() : '';
    var caption = typed;
    while (true) {
      if (!mounted || !_isCurrent || !_relationship.canSend) return false;
      final draft = await showChatMediaPreview(context, pick,
          recipient:
              (_partner?['username'] as String? ?? 'User').replaceAll('@', ''),
          caption: caption);
      if (draft == null || !mounted || !_isCurrent) return false;
      final video = draft.video;
      final sent = video != null
          ? await _sendUpload(
              () => ChatMediaPicker.instance.uploadVideo(video, _myId),
              draft.caption,
              tr('Бичлэг илгээж чадсангүй. Дахин оролдоно уу.'))
          : await _sendUpload(
              () => ChatMediaPicker.instance.uploadPhoto(draft.photo!, _myId),
              draft.caption,
              tr('Зураг илгээж чадсангүй. Дахин оролдоно уу.'));
      if (sent == null) return false;
      if (sent) {
        // What was typed in the composer went along as the caption.
        if (typed.isEmpty) return true;
        if (!mounted) {
          dropSentDraft(_seenKey, typed);
        } else if (_ctrl.text.trim() == typed) {
          _ctrl.clear();
        }
        return true;
      }
      pick = draft.pick;
      caption = draft.caption;
    }
  }

  Future<void> _pick(Future<ChatMediaPick?> Function() source, String failure,
      {bool settings = false}) async {
    if (_sendingPhoto || !_relationship.canSend) return;
    ChatMediaPick? pick;
    try {
      pick = await source();
    } catch (_) {
      _mediaFailed(failure, settings: settings);
      return;
    }
    if (pick != null) await _previewAndSend(pick);
  }

  /// A photo or a video from the library.
  Future<void> _pickPhoto() => _pick(ChatMediaPicker.instance.gallery,
      tr('Зураг, бичлэг сонгож чадсангүй. Зөвшөөрлөө шалгана уу.'));

  /// Uploads a photo, video, voice message or file and sends it with [body].
  /// True when it was sent, null when it may have been ([MaybeSent]).
  Future<bool?> _sendUpload(Future<String> Function() upload, String body,
      String failure) async {
    if (!_isCurrent || _sendingPhoto || !_relationship.canSend) return false;
    setState(() => _sendingPhoto = true);
    try {
      await _sendMedia(await upload(), body);
      return true;
    } on ChatVideoTooLarge {
      _mediaFailed(tr('Хэт том байна. 50MB хүртэл илгээнэ.'));
      return false;
    } on MaybeSent {
      _mediaFailed(MaybeSent.text);
      return null;
    } catch (_) {
      _mediaFailed(failure);
      return false;
    } finally {
      if (mounted) setState(() => _sendingPhoto = false);
    }
  }

  // ── Voice message: the recorder takes the composer's place ──
  bool _voice = false;

  void _startVoice() => setState(() {
        _voice = true;
        _showEmoji = false;
      });

  Future<bool> _sendVoice(VoiceClip clip) async =>
      await _sendUpload(
          () => ChatMediaPicker.instance.uploadVoice(clip, _myId),
          voiceBody(clip.length),
          tr('Дуут мессеж илгээж чадсангүй. Дахин оролдоно уу.')) ==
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

  Future<void> _pickFile() async {
    ChatFile? file;
    try {
      file = await ChatFiles.instance.pick();
    } catch (_) {
      _mediaFailed(tr('Файл сонгож чадсангүй.'));
      return;
    }
    final chosen = file;
    if (chosen == null) return;
    await _sendUpload(
        () => ChatMediaPicker.instance.uploadFile(chosen, _myId),
        fileBody(chosen.name),
        tr('Файл илгээж чадсангүй. Дахин оролдоно уу.'));
  }

  Future<void> _sendLocation() async {
    final at = await chooseChatLocation(context);
    if (at == null || !_isCurrent || !_relationship.canSend) return;
    try {
      await SupabaseService.client.rpc('send_chat_message', params: {
        'p_receiver': widget.threadId,
        'p_body': locationBody(at.at, name: at.name),
        'p_reply': _replyTo?['id'],
      }).timeout(const Duration(seconds: 20));
      if (!mounted) return;
      setState(() => _replyTo = null);
      await _loadPartner(force: true);
    } on TimeoutException {
      _mediaFailed(MaybeSent.text);
    } catch (_) {
      _mediaFailed(tr('Байршил илгээж чадсангүй. Дахин оролдоно уу.'));
    }
  }

  /// The "+" button: the camera, a file or a place on the map.
  Future<void> _attach() async {
    final what = await showChatAttachSheet(context);
    if (what == null || !mounted) return;
    final camera =
        tr('Камер нээж чадсангүй. Тохиргооноос камерын зөвшөөрлөө шалгана уу.');
    switch (what) {
      case ChatAttachment.cameraPhoto:
        await _pick(ChatMediaPicker.instance.cameraPhoto, camera,
            settings: true);
      case ChatAttachment.cameraVideo:
        await _pick(ChatMediaPicker.instance.cameraVideo, camera,
            settings: true);
      case ChatAttachment.gallery:
        await _pickPhoto();
      case ChatAttachment.file:
        await _pickFile();
      case ChatAttachment.location:
        await _sendLocation();
      case ChatAttachment.poll:
        break; // only groups have polls
    }
  }

  Future<void> _pastePhoto() async {
    final bytes = await ClipboardImage.read();
    if (bytes == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(tr('Хуулсан зураг олдсонгүй'))));
      }
      return;
    }
    // The offer stays until the picture is really sent, so a failed send
    // (or backing out of the preview) can be retried from it.
    final sent = await _previewAndSend(ChatMediaPick.photo(bytes));
    if (sent && mounted && _clipboardImage != null) _dismissClipboardOffer();
  }

  // ── Pinned message (one per chat, shared by both people) ──
  Map<String, dynamic>? _pinnedMessage;
  final Map<String, GlobalKey> _messageKeys = {};
  String? _flashId;
  static const _pinnedBarHeight = 48.0;

  Future<void> _loadPinnedMessage() async {
    try {
      final row = await SupabaseService.client.rpc('chat_pinned_message',
          params: {
            'p_partner': widget.threadId
          }).timeout(const Duration(seconds: 10));
      if (!mounted) return;
      final next = row is Map ? Map<String, dynamic>.from(row) : null;
      if (next?['id'] != _pinnedMessage?['id']) {
        setState(() => _pinnedMessage = next);
      }
    } catch (_) {/* older backend: no pinned message */}
  }

  Future<void> _pinMessage(String messageId, bool pinned) async {
    try {
      await SupabaseService.client.rpc('pin_chat_message', params: {
        'p_message': messageId,
        'p_pinned': pinned
      }).timeout(const Duration(seconds: 10));
      await _loadPinnedMessage();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(pinned ? tr('Мессежийг pin хийлээ') : tr('Pin-ийг болиулав'))));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Pin хийж чадсангүй. Дахин оролдоно уу.'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    }
  }

  Future<void> _showPinnedMessage() async {
    final id = _pinnedMessage?['id'] as String?;
    if (id == null) return;
    final shown = await _showMessage(id);
    if (!mounted || shown) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(tr('Pin хийсэн мессеж энэ чатад харагдахгүй байна'))));
  }

  /// Goes to a message, however old, and flashes it. False when it is gone.
  Future<bool> _showMessage(String id) async {
    int place() => _timeline.indexWhere((m) => m['id'] == id);
    // 200 at a time, five thousand at most.
    for (var i = 0; i < 25 && place() < 0 && !_pages.complete; i++) {
      final before = _pages.rows.length;
      await _loadOlder(count: 200);
      if (!mounted) return true;
      if (_pages.rows.length == before && !_pages.complete) break; // no network
    }
    if (place() < 0) return false;
    await WidgetsBinding.instance.endOfFrame;
    final shown = await showChatRow(_scroll,
        ago: _timeline.length - 1 - place(),
        count: _timeline.length,
        contextOf: () => _messageKeys[id]?.currentContext,
        // Smaller places are older, further up.
        isOlder: () => _timeline
            .take(place())
            .every((m) => _messageKeys[m['id']]?.currentContext == null));
    if (!mounted || !shown) return shown;
    setState(() => _flashId = id);
    Future<void>.delayed(const Duration(milliseconds: 1400), () {
      if (mounted && _flashId == id) setState(() => _flashId = null);
    });
    return true;
  }

  Future<void> _searchChat() async {
    final found = await showChatSearch(context,
        nameOf: (m) => m['sender_id'] == _myId
            ? tr('Та')
            : (_partner?['username'] as String? ?? '').replaceAll('@', ''),
        search: (words) async => [
              for (final m in _shownOf(await SupabaseService.client
                  .from('messages')
                  .select('id, sender_id, body, created_at')
                  .eq('conversation_id', _conversation)
                  .ilike('body', likeWords(words))
                  .order('created_at')
                  .limit(100)
                  .timeout(const Duration(seconds: 15))))
                // A shared post is a link nobody typed.
                if (!_postLink.hasMatch(m['body'] as String? ?? '')) m
            ]);
    if (found != null && mounted) await _showMessage(found['id'] as String);
  }

  Widget _pinnedBar() {
    final pinned = _pinnedMessage!;
    final id = pinned['id'] as String;
    final body = (pinned['body'] as String? ?? '').trim();
    final label = _postLink.hasMatch(body)
        ? tr('📷 Хуваалцсан пост')
        : shownBody(body.isEmpty ? photoLabel : body);
    return Material(
      color: AppColors.bgElevated.withValues(alpha: 0.97),
      child: InkWell(
        key: const ValueKey('pinned-message-bar'),
        onTap: _showPinnedMessage,
        child: Container(
          height: _pinnedBarHeight,
          padding: const EdgeInsets.only(left: 16),
          decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: AppColors.hairline))),
          child: Row(children: [
            const Icon(Icons.push_pin_rounded,
                size: 18, color: AppColors.accentPurple),
            const SizedBox(width: 10),
            Expanded(
                child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Text(tr('Pin хийсэн мессеж'),
                      style: AppTextStyles.bodyXs.copyWith(
                          color: AppColors.accentPurple,
                          fontWeight: FontWeight.w700)),
                  Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.bodySm
                          .copyWith(color: AppColors.textPrimary)),
                ])),
            IconButton(
                tooltip: tr('Pin-ийг болиулах'),
                onPressed: () => _pinMessage(id, false),
                icon: Icon(AppIcons.close,
                    size: 18, color: AppColors.textSecondary)),
          ]),
        ),
      ),
    );
  }

  // ── Copied picture waiting on the clipboard (offered above the composer) ──
  int? _clipboardImage; // pasteboard change count of the offered picture
  static int? _clipboardDismissed; // closed once: not offered in other chats

  Future<void> _checkClipboard() async {
    final change = await ClipboardImage.pendingImage();
    if (!mounted) return;
    final offer =
        change != null && change != _clipboardDismissed ? change : null;
    if (offer != _clipboardImage) setState(() => _clipboardImage = offer);
  }

  void _dismissClipboardOffer() => setState(() {
        _clipboardDismissed = _clipboardImage;
        _clipboardImage = null;
      });

  // Messages I unsent in this session; hidden even if the stream replays them.
  final Set<String> _unsent = {};
  static final _postLink = RegExp(
      r'/#/post/([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})');

  Future<void> _unsend(String messageId) async {
    final before = _msgs;
    setState(() {
      _unsent.add(messageId);
      _msgs = _msgs.where((m) => m['id'] != messageId).toList();
    });
    if (_editing?['id'] == messageId) _cancelEdit();
    try {
      await SupabaseService.client.rpc('unsend_message', params: {
        'p_message': messageId
      }).timeout(const Duration(seconds: 10));
      // Unsending a pinned message removes its pin on the server.
      if (mounted && _pinnedMessage?['id'] == messageId) {
        setState(() => _pinnedMessage = null);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _unsent.remove(messageId);
        _msgs = before;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Мессежийг буцааж авч чадсангүй'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    }
  }

  // Messages I deleted for myself in this session; hidden even if the
  // stream replays them (the server no longer returns them to me).
  final Set<String> _hiddenForMe = {};

  /// "Delete for you": gone on my side only; the other person keeps it.
  Future<void> _deleteForMe(String messageId) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        backgroundColor: AppColors.bgElevated,
        title: Text(tr('Зөвхөн танаас устгах уу?'), style: AppTextStyles.h3),
        content: Text(
            tr('Энэ мессеж зөвхөн таны талд устана. Нөгөө хүнд хэвээр харагдана.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(d, false),
              child: Text(tr('Болих'))),
          // Устгах баталгаажуулалт — dangerFill дээр цагаан (DS-03).
          FilledButton(
              key: const ValueKey('confirm-delete-for-me'),
              onPressed: () => Navigator.pop(d, true),
              style: FilledButton.styleFrom(
                  backgroundColor: AppColors.dangerFill,
                  foregroundColor: Colors.white),
              child: Text(tr('Устгах'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final before = _msgs;
    setState(() {
      _hiddenForMe.add(messageId);
      _msgs = _msgs.where((m) => m['id'] != messageId).toList();
      if (_pinnedMessage?['id'] == messageId) _pinnedMessage = null;
      if (_replyTo?['id'] == messageId) _replyTo = null;
    });
    if (_editing?['id'] == messageId) _cancelEdit();
    try {
      await SupabaseService.client.rpc('hide_chat_message', params: {
        'p_message': messageId
      }).timeout(const Duration(seconds: 10));
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _hiddenForMe.remove(messageId);
        _msgs = before;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Мессежийг устгаж чадсангүй. Дахин оролдоно уу.'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    }
  }

  // ── Edit my own text message (Instagram: for 15 minutes) ──
  Map<String, dynamic>? _editing;
  String _beforeEdit = ''; // the draft to put back when editing ends
  static const _editWindow = Duration(minutes: 15);

  bool _canEdit(Map<String, dynamic> m) {
    if (m['sender_id'] != _myId || _photoUrl(m) != null) return false;
    final body = m['body'] as String? ?? '';
    if (_postLink.hasMatch(body) ||
        isOwlSticker(body) ||
        locationIn(body) != null) {
      return false;
    }
    final at = DateTime.tryParse(m['created_at'] as String? ?? '');
    return at != null &&
        DateTime.now().toUtc().difference(at.toUtc()) < _editWindow;
  }

  void _composerText(String text) => _ctrl.value = TextEditingValue(
      text: text, selection: TextSelection.collapsed(offset: text.length));

  void _startEdit(Map<String, dynamic> m) {
    if (_editing == null) _beforeEdit = _ctrl.text;
    setState(() {
      _editing = m;
      _replyTo = null;
      _showEmoji = false;
    });
    _composerText(m['body'] as String? ?? '');
    _composerFocus.requestFocus();
  }

  void _cancelEdit() {
    if (_editing == null) return;
    setState(() => _editing = null);
    _composerText(_beforeEdit);
  }

  Future<void> _saveEdit() async {
    final m = _editing;
    final text = _ctrl.text.trim();
    if (m == null || text.isEmpty || _sending || !_isCurrent) return;
    if (text == (m['body'] as String? ?? '').trim()) {
      _cancelEdit();
      return;
    }
    setState(() => _sending = true);
    try {
      await SupabaseService.client.rpc('edit_chat_message', params: {
        'p_message': m['id'],
        'p_body': text
      }).timeout(const Duration(seconds: 10));
      if (!mounted) return;
      // Shown at once; the stream then confirms it.
      setState(() {
        _msgs = [
          for (final x in _msgs)
            x['id'] == m['id']
                ? {
                    ...x,
                    'body': text,
                    'edited_at': DateTime.now().toUtc().toIso8601String()
                  }
                : x
        ];
        _editing = null;
      });
      if (_ctrl.text.trim() == text) _composerText(_beforeEdit);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              '$error'.contains('Edit window closed')
                  ? tr('Засах хугацаа (15 минут) дууссан байна.')
                  : tr('Мессежийг засаж чадсангүй. Дахин оролдоно уу.'),
              style: const TextStyle(color: Colors.white)),
          backgroundColor: AppColors.dangerFill));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _messageMenu(String messageId, bool isMe) async {
    final mine = _reactions[messageId]?[_myId];
    final m = _msgs.where((x) => x['id'] == messageId).firstOrNull;
    if (m == null) return;
    final words = messageWords(m);
    final editable = _canEdit(m);
    // showAppSheet (DS-02): root navigator; the theme draws the handle.
    await showAppSheet<void>(
      context: context,
      builder: (sheet) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.8),
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      for (final emoji in _reactionChoices)
                        Semantics(
                          button: true,
                          selected: mine == emoji,
                          label: tr('Хариу үйлдэл {0}', [emoji]),
                          child: InkWell(
                            key: ValueKey('reaction-$emoji'),
                            borderRadius: BorderRadius.circular(AppRadii.lg),
                            onTap: () {
                              Navigator.pop(sheet);
                              _react(messageId, emoji);
                            },
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: mine == emoji
                                      ? AppColors.silver.withValues(alpha: .18)
                                      : Colors.transparent),
                              child: Text(emoji,
                                  style: const TextStyle(fontSize: 28)),
                            ),
                          ),
                        ),
                    ]),
              ),
              ListTile(
                key: const ValueKey('reply-message'),
                leading: const Icon(Icons.reply_rounded),
                title: Text(tr('Хариулах')),
                onTap: () {
                  Navigator.pop(sheet);
                  _startReply(m);
                },
              ),
              if (words.isNotEmpty)
                ListTile(
                  key: const ValueKey('copy-message'),
                  leading: const Icon(Icons.copy_rounded),
                  title: Text(tr('Хуулах')),
                  onTap: () {
                    Navigator.pop(sheet);
                    copyMessageWords(context, words);
                  },
                ),
              if (editable)
                ListTile(
                  key: const ValueKey('edit-message'),
                  leading: const Icon(Icons.edit_outlined),
                  title: Text(tr('Засах')),
                  subtitle: Text(tr('Илгээснээс хойш 15 минутын дотор')),
                  onTap: () {
                    Navigator.pop(sheet);
                    _startEdit(m);
                  },
                ),
              ListTile(
                key: const ValueKey('pin-message'),
                leading: Icon(_pinnedMessage?['id'] == messageId
                    ? Icons.push_pin_outlined
                    : Icons.push_pin_rounded),
                title: Text(_pinnedMessage?['id'] == messageId
                    ? tr('Pin-ийг болиулах')
                    : tr('Pin хийх')),
                subtitle: Text(tr('Чатын дээд талд хоёуланд харагдана')),
                onTap: () {
                  Navigator.pop(sheet);
                  _pinMessage(messageId, _pinnedMessage?['id'] != messageId);
                },
              ),
              if (isMe)
                ListTile(
                  key: const ValueKey('unsend-message'),
                  leading: const Icon(Icons.undo_rounded),
                  title: Text(tr('Буцааж авах')),
                  subtitle: Text(tr('Хоёр талаас устана')),
                  onTap: () {
                    Navigator.pop(sheet);
                    _unsend(messageId);
                  },
                ),
              ListTile(
                key: const ValueKey('delete-for-me'),
                leading: const Icon(Icons.delete_outline_rounded),
                title: Text(tr('Зөвхөн надаас устгах')),
                subtitle: Text(tr('Нөгөө хүнд хэвээр харагдана')),
                onTap: () {
                  Navigator.pop(sheet);
                  _deleteForMe(messageId);
                },
              ),
              if (!isMe)
                ListTile(
                  leading: const Icon(Icons.flag_outlined),
                  title: Text(tr('Мессежийг мэдээлэх')),
                  onTap: () {
                    Navigator.pop(sheet);
                    showReportSheet(context,
                        targetType: 'message',
                        targetId: messageId,
                        authorId: widget.threadId,
                        authorName: (_partner?['username'] as String?)
                            ?.replaceAll('@', ''));
                  },
                ),
            ]),
          ),
        ),
      ),
    );
  }

  Map<String, dynamic>? _partner;
  bool _loading = true;
  bool _sending = false;
  SocialRelationship _relationship = const SocialRelationship();
  bool _relationshipKnown = false; // the server has answered, now or before
  bool _relationshipError = false;
  String _presenceShown = ''; // the presence label of the last build
  Future<void>? _relationshipRequest;
  bool _responding = false;
  Timer? _relationshipTimer;
  bool _showEmoji = false;
  bool _streamError = false; // realtime stream алдаа гарсан эсэх
  bool _firstLoad =
      true; // stream-ийн анхны emission эсэх (анх нээхэд уншсан болгоно)
  bool _markedUnread =
      false; // хэрэглэгч гараар "уншаагүй" болгосон — авто-read түр зогсооно

  StreamSubscription? _sub;
  StreamSubscription? _authSub;
  Timer? _rejoin; // set while the live channel is lost
  bool _reading = false; // the messages were asked for and have not come yet
  String? _pendingNote; // note-д хариулж байгаа эсэх
  ChatTyping? _typing; // once we may write to each other
  int _checks = 0; // every 15 s

  String get _myId => widget.accountId;
  bool get _isCurrent =>
      mounted && SupabaseService.currentUser?.id == widget.accountId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final n = widget.replyNote?.trim();
    if (n != null && n.isNotEmpty) _pendingNote = n;
    _ctrl.addListener(_syncCanSend);
    _scroll.addListener(_onScroll);
    // A chat opened right after a cold start can be answered while the
    // sign-in is still being renewed, as if by a stranger ("messages are
    // restricted", no name). Ask again the moment the renewal lands instead
    // of leaving that on screen until the next periodic check.
    _authSub = SupabaseService.client.auth.onAuthStateChange.listen((state) {
      if (state.event == AuthChangeEvent.tokenRefreshed && _isCurrent) {
        _loadPartner(force: true);
        _loadChatState();
        _loadPinnedMessage();
        if (_rejoin != null) _subscribe();
      }
      // A renewal that failed on a weak signal: the person is still signed in.
    }, onError: (Object _) {});
    _restoreSeen();
    final states = knownChatStates(_myId); // from the list of chats
    if (states != null) _applyChatState(states);
    _loadPartner();
    _subscribe();
    _loadChatState();
    _loadPinnedMessage();
    _checkClipboard();
    CallScreen.history.addListener(_onCallHistory);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadCalls());
    _relationshipTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (_isCurrent &&
          (lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
          ModalRoute.of(context)?.isCurrent == true) {
        _loadPartner();
        _loadPinnedMessage();
        // The other phone tells of a reaction at once; this is for one that
        // could not (an older build, a lost signal).
        if (++_checks % 4 == 0) _loadReactions();
        if (!_chatStateKnown) _loadChatState();
      }
    });
  }

  /// Chats opened earlier in this session: opening one again shows its
  /// last messages at once (no loading page) while the live copy arrives.
  static final _seen = ScreenCache<_ThreadSeen>(capacity: 20);
  static const _seenMessages = 80;
  static final _people = ScreenCache<Map<String, dynamic>>(capacity: 60);

  String? get _seenKey => ScreenCache.key(_myId, widget.threadId);

  void _restoreSeen() {
    final seen = _seen.get(_seenKey);
    if (seen == null) {
      _partner = _people.get(_seenKey);
      return;
    }
    _msgs = seen.messages;
    _pages.rows = seen.messages;
    _partner = seen.partner;
    _relationship = seen.relationship;
    _relationshipKnown = true;
    _loading = false;
    _syncCanSend();
  }

  bool _forgotten = false;

  void _rememberSeen() {
    final partner = _partner;
    if (partner == null ||
        _forgotten ||
        _loading ||
        _streamError ||
        _relationship.blocked) {
      return;
    }
    final from =
        _msgs.length > _seenMessages ? _msgs.length - _seenMessages : 0;
    _seen.put(
        _seenKey,
        _ThreadSeen(
            messages: _msgs.sublist(from),
            partner: partner,
            relationship: _relationship));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The socket closes while the app is away, and the sign-in may run out:
    // the return joins anew.
    if (state == AppLifecycleState.paused) _unsubscribe();
    if (state != AppLifecycleState.resumed || !_isCurrent) return;
    if (_sub == null) _subscribe();
    if (ModalRoute.of(context)?.isCurrent == true) {
      _loadPartner();
      _loadReactions();
      _checkClipboard();
    }
  }

  // Composer хоосон эсэхээс илгээх товчны төлөв хамаарна
  void _syncCanSend() {
    final written = _ctrl.text.trim().isNotEmpty;
    _canSend.value = _isCurrent && _relationship.canSend && written;
    // Not told by somebody who hides when they are here.
    if (written &&
        _composerFocus.hasFocus &&
        _editing == null &&
        ProviderScope.containerOf(context, listen: false)
            .read(userSettingsProvider)
            .activity) {
      _typing?.typed();
    }
  }

  void _syncTyping() {
    if (_relationship.dmState != 'accepted' || _relationship.blocked) {
      _typing?.dispose();
      _typing = null;
    } else {
      _typing ??= ChatTyping(
          conversation: _conversation,
          me: _myId,
          onReaction: _loadReactions);
    }
  }

  Future<void> _loadPartner({bool force = false}) async {
    final pending = _relationshipRequest;
    if (pending != null) {
      await pending;
      if (!force) return;
    }
    if (!_isCurrent) return;
    final request = _fetchPartner();
    _relationshipRequest = request;
    try {
      await request;
    } finally {
      if (identical(_relationshipRequest, request)) _relationshipRequest = null;
    }
  }

  Future<void> _fetchPartner() async {
    try {
      // Both at once: on a weak signal each can take many seconds.
      final (p, relation) = await (
        SupabaseService.client
            .from('profiles')
            .select('id, username, full_name, avatar_url, last_seen_at')
            .eq('id', widget.threadId)
            .maybeSingle()
            .timeout(const Duration(seconds: 15)),
        DiscoveryService().relationship(widget.threadId),
      ).wait;
      if (_isCurrent) {
        final wasBlocked = _relationship.blocked;
        final partner = p == null ? null : UserProfile.withShownName(p);
        // Asked every 15 s: the same answer must not rebuild the whole chat,
        // unless the presence label aged meanwhile ("онлайн" → "2м өмнө").
        if (!_relationshipKnown ||
            _relationshipError ||
            relation != _relationship ||
            !mapEquals(partner, _partner) ||
            _presenceLabel != _presenceShown) {
          setState(() {
            _partner = partner;
            _relationship = relation;
            _relationshipKnown = true;
            _relationshipError = false;
            if (relation.blocked) {
              _msgs = [];
              _loading = false;
              // Nor from memory the next time this chat is opened.
              _seen.remove(_seenKey);
            }
          });
        }
        _syncCanSend();
        _syncTyping();
        _markRead();
        if (wasBlocked && !relation.blocked) _retrySubscribe();
      }
    } catch (_) {
      // The last answer stays, so a weak signal does not lock the composer;
      // the server still checks every message.
      if (_isCurrent && !_relationshipError) {
        setState(() => _relationshipError = true);
      }
    }
  }

  Future<void> _respond(bool accept) async {
    if (!_isCurrent || _responding) return;
    setState(() => _responding = true);
    try {
      await DiscoveryService().respondMessage(widget.threadId, accept);
      await _loadPartner(force: true);
    } catch (error) {
      if (mounted && _isCurrent) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(discoveryError(error))));
      }
    } finally {
      if (_isCurrent) setState(() => _responding = false);
    }
  }

  void _unsubscribe() {
    _rejoin?.cancel();
    _rejoin = null;
    _sub?.cancel();
    _sub = null;
  }

  /// Joins the live channel, or joins it anew; what is on screen stays
  /// meanwhile.
  void _subscribe() {
    _unsubscribe();
    if (!_isCurrent) return;
    _reading = true;
    _pages.joined();
    final me = _myId;
    _sub = SupabaseService.client
        .from('messages')
        .stream(primaryKey: ['id'])
        .eq('conversation_id', _conversation)
        .order('created_at')
        .limit(ChatPages.size)
        .listen((data) {
          _reading = false;
          if (!_isCurrent) return;
          _pages.live(data);
          final msgs = _shownOf(_pages.rows);
          final prevLen = _msgs.length;
          // The list is built anew after loading or an error, at the top.
          final rebuilt = _loading || _streamError;
          final wasNearBottom = _isNearBottom();
          final grew = msgs.length > prevLen;
          final newestMine = msgs.isNotEmpty && msgs.last['sender_id'] == me;
          final incomingNew = grew && !newestMine; // партнёроос ШИНЭ мессеж
          // Партнёроос шинэ мессеж ирвэл "уншаагүй" төлөв дуусна
          if (incomingNew) {
            _markedUnread = false;
            _typing?.stopped();
          }
          // Sent before the chat was left and opened again: it has arrived.
          if (grew &&
              newestMine &&
              !_sending &&
              _editing == null &&
              msgs.last['body'] == _ctrl.text.trim()) {
            _ctrl.clear();
          }
          setState(() {
            _msgs = msgs;
            _loading = false;
            _streamError = false;
          });
          // Rows that left the chat free their keys; if the pinned message
          // was among them (the other person unsent it), drop its bar now.
          final ids = {for (final m in msgs) m['id']};
          _messageKeys.removeWhere((id, _) => !ids.contains(id));
          if (msgs.length < prevLen && _pinnedMessage != null) {
            _loadPinnedMessage();
          }
          if (_reactionsFor != msgs.length) _loadReactions();
          // Уншиж байх үед (дээшээ гүйлгэсэн) read-receipt эсвэл ирсэн мессеж
          // хэрэглэгчийг доош "татахгүй" — зөвхөн шинэ мессеж нэмэгдсэн бөгөөд
          // хэрэглэгч аль хэдийн доор байгаа, эсвэл шинэ мессеж минийх бол гүйлгэнэ.
          if (rebuilt) {
            _jumpToBottom();
          } else if (grew && (wasNearBottom || newestMine)) {
            _scrollToBottom();
          }
          // Уншсан болгох: зөвхөн анх нээхэд ЭСВЭЛ партнёроос шинэ мессеж ирэхэд.
          // Гараар "уншаагүй болгосон" бол stream-ийн UPDATE эргэж уншсан болгодог
          // байсныг зогсоов (шинэ мессеж иртэл, эсвэл дахин нээх хүртэл хэвээр).
          if (!_markedUnread && (_firstLoad || incomingNew)) _markRead();
          _firstLoad = false;
        }, onError: (Object _) => _streamLost(), onDone: () {
          _reading = false; // refused, or no network
          _streamLost();
        });
  }

  /// The signal is gone, or the channel was refused with an old sign-in. The
  /// messages stay readable and it is joined again quietly; only a chat with
  /// nothing to show says that it could not load.
  void _streamLost() {
    if (!_isCurrent) return;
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
    if (!_isCurrent) return;
    setState(() {
      _loading = true;
      _streamError = false;
    });
    _subscribe();
  }

  /// The list is anchored at its bottom (reverse), so offset 0 is the newest
  /// message: the keyboard, a late-loading photo or a new row never push it
  /// out of view.
  void _jumpToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isCurrent && _scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  // Хэрэглэгч жагсаалтын доод хэсэгт (уншиж дуусаад) байгаа эсэх
  bool _isNearBottom() {
    if (!_scroll.hasClients) return true;
    return _scroll.offset < 120;
  }

  /// Сүүлийн 2 минутад идэвхтэй байсан бол online гэж үзнэ
  bool get _partnerOnline {
    final iso = _partner?['last_seen_at'] as String?;
    if (iso == null) return false;
    final t = DateTime.tryParse(iso);
    if (t == null) return false;
    return DateTime.now().toUtc().difference(t.toUtc()).inMinutes < 2;
  }

  /// Offline үед "сүүлд идэвхтэй Xм өмнө" гэх мэт бичвэр
  String get _presenceLabel {
    if (_partner == null && !_relationshipKnown) return '';
    final iso = _partner?['last_seen_at'] as String?;
    if (iso == null) return tr('офлайн');
    final t = DateTime.tryParse(iso);
    if (t == null) return tr('офлайн');
    final d = DateTime.now().toUtc().difference(t.toUtc());
    if (d.inMinutes < 2) return tr('онлайн');
    if (d.inMinutes < 60) return tr('{0} минутын өмнө', [d.inMinutes]);
    if (d.inHours < 24) return tr('{0} цагийн өмнө', [d.inHours]);
    return tr('{0} өдрийн өмнө', [d.inDays]);
  }

  // Партнёроос ирсэн мессежийг "уншсан" болгож тэмдэглэнэ. A request that
  // still waits for a yes is not read by looking at it.
  Future<void> _markRead() async {
    if (!_isCurrent ||
        _markedUnread ||
        const {'incoming', 'requested', 'blocked'}
            .contains(_relationship.dmState) ||
        ModalRoute.of(context)?.isCurrent != true ||
        (WidgetsBinding.instance.lifecycleState != null &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed)) {
      return;
    }
    final me = _myId;
    if (me.isEmpty) return;
    try {
      await SupabaseService.client
          .from('messages')
          .update({'is_read': true})
          .eq('sender_id', widget.threadId)
          .eq('receiver_id', me)
          .eq('is_read', false);
    } catch (_) {}
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isCurrent && _scroll.hasClients) {
        _scroll.animateTo(0,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  // Партнёрын мессежийг "уншаагүй" болгоно (жагсаалт руу буцахад тодрох)
  Future<void> _markUnread() async {
    if (!_isCurrent) return;
    final me = _myId;
    if (me.isEmpty) return;
    _markedUnread =
        true; // stream-ийн авто-read-ийг зогсооно (доор эргэж уншуулахгүй)
    try {
      await markChatUnread(me: me, partner: widget.threadId);
      if (mounted && _isCurrent) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('Уншаагүй болголоо')),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 2)));
      }
    } catch (_) {
      if (!_isCurrent) return;
      _markedUnread = false; // амжилтгүй — авто-read-ийг дахин зөвшөөрнө
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('Амжилтгүй боллоо. Дахин оролдоно уу.'),
                style: const TextStyle(color: Colors.white)),
            backgroundColor: AppColors.dangerFill));
      }
    }
  }

  // App bar-ийн "Бусад" (…) товч — Профайл / Уншаагүй болгох
  void _showThreadOptions() {
    final username =
        (_partner?['username'] as String? ?? 'User').replaceAll('@', '');
    // showAppSheet (DS-02): бариул, дэвсгэрийг theme өгнө. Sheet-ийг зөвхөн
    // өөрийнх нь sheetCtx-ээр хаана, дараа нь хуудасны context-оор шилжинэ.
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
                AppSheetHeader(title: username),
                ListTile(
                    leading: SculptedIcon(AppIcons.profile,
                        color: AppColors.textSecondary, size: 22),
                    title: Text(tr('Профайл харах'),
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.textPrimary)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      context.push('/creator/${widget.threadId}');
                    }),
                ListTile(
                    key: const ValueKey('thread-search'),
                    leading: SculptedIcon(AppIcons.search,
                        color: AppColors.textSecondary, size: 22),
                    title: Text(tr('Чатаас хайх'),
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.textPrimary)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _searchChat();
                    }),
                ListTile(
                    key: const ValueKey('thread-pin'),
                    leading: SculptedIcon(
                        _pinned
                            ? Icons.push_pin_outlined
                            : Icons.push_pin_rounded,
                        color: AppColors.textSecondary,
                        size: 22),
                    title: Text(
                        _pinned ? tr('Pin-ийг болиулах') : tr('Чатыг дээр pin хийх'),
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.textPrimary)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _setChatState(pinned: !_pinned);
                    }),
                ListTile(
                    key: const ValueKey('thread-archive'),
                    leading: SculptedIcon(
                        _archived
                            ? Icons.unarchive_outlined
                            : Icons.archive_outlined,
                        color: AppColors.textSecondary,
                        size: 22),
                    title: Text(
                        _archived ? tr('Архиваас гаргах') : tr('Чатыг архивлах'),
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.textPrimary)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _setArchived(!_archived);
                    }),
                ListTile(
                    key: const ValueKey('thread-mute'),
                    leading: SculptedIcon(
                        _muted
                            ? Icons.notifications_active_outlined
                            : Icons.notifications_off_outlined,
                        color: AppColors.textSecondary,
                        size: 22),
                    title: Text(_muted ? tr('Мэдэгдлийг нээх') : tr('Мэдэгдлийг хаах'),
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.textPrimary)),
                    subtitle: Text(
                        _muted
                            ? tr('Энэ хүний мессеж ирэхэд дахин мэдэгдэнэ')
                            : tr('Мессеж нь чатад ирсээр байна, зөвхөн мэдэгдэл ирэхгүй. Дуудлага дуугарна.'),
                        style: AppTextStyles.bodyXs
                            .copyWith(color: AppColors.textSecondary)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _setMuted(!_muted);
                    }),
                ListTile(
                    key: const ValueKey('thread-delete'),
                    leading: Icon(Icons.delete_outline_rounded,
                        color: AppColors.danger),
                    title: Text(tr('Чатыг устгах'),
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.danger)),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      _confirmDeleteChat();
                    }),
                ListTile(
                    leading: SculptedIcon(Icons.mark_chat_unread_outlined,
                        color: AppColors.textSecondary, size: 22),
                    title: Text(tr('Уншаагүй болгох'),
                        style: AppTextStyles.bodyMd
                            .copyWith(color: AppColors.textPrimary)),
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      await _markUnread();
                    }),
                ListTile(
                    leading: const Icon(Icons.flag_outlined),
                    title: Text(tr('Хэрэглэгчийг мэдээлэх / блоклох')),
                    subtitle: Text(
                        tr('Тодорхой мессежийг мэдээлэхдээ дээр нь удаан дарна уу.')),
                    onTap: () {
                      Navigator.pop(sheetCtx);
                      showUserOptionsSheet(context,
                          userId: widget.threadId, username: username);
                    }),
                const SizedBox(height: 12),
              ])))),
    );
  }

  Future<void> _send() => _editing != null
      ? _saveEdit()
      : _sendText(_ctrl.text, fromComposer: true);

  final _composerFocus = FocusNode();

  // ── The day of the messages on screen, shown while scrolling up ──
  // A notifier: the chip comes and goes while the list is moving, and only
  // the chip is rebuilt then, not the whole chat under the finger.
  final _scrollDay = ValueNotifier<String?>(null); // null: hidden
  String _scrollDayShown = ''; // kept for the fade-out
  Timer? _scrollDayTimer;
  Timer? _scrollDayCheck;

  double get _threadTop =>
      MediaQuery.paddingOf(context).top +
      chatToolbarHeight(context) +
      (_pinnedMessage == null ? 0 : _pinnedBarHeight);

  /// The day of the highest message row on screen.
  String? _topVisibleDay() {
    final top = _threadTop;
    for (final m in _msgs) {
      final box = _messageKeys[m['id']]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      if (box.localToGlobal(Offset.zero).dy + box.size.height > top) {
        return chatDayLabelOf(m['created_at'] as String?);
      }
    }
    return null;
  }

  /// Looks at most once every 120 ms while the list moves, and always
  /// once after the last movement (a timer, so never during a frame).
  void _onScroll() {
    if (!mounted || _msgs.isEmpty) return;
    if (_scroll.position.extentAfter < 800) _loadOlder();
    _scrollDayCheck ??= Timer(const Duration(milliseconds: 120), () {
      _scrollDayCheck = null;
      _updateScrollDay();
    });
  }

  void _updateScrollDay() {
    if (!mounted || !_scroll.hasClients || _msgs.isEmpty) return;
    // At the newest messages the day is plain; it matters further up.
    final day = _scroll.offset > 200 ? _topVisibleDay() : null;
    if (day != _scrollDay.value) {
      if (day != null) _scrollDayShown = day;
      _scrollDay.value = day;
    }
    _scrollDayTimer?.cancel();
    if (day != null) {
      _scrollDayTimer = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) _scrollDay.value = null;
      });
    }
  }

  Future<void> _sendText(String raw, {bool fromComposer = false}) async {
    final text = raw.trim();
    if (!_isCurrent || text.isEmpty || _sending || !_relationship.canSend) {
      return;
    }
    final noteRef = _pendingNote; // эхний мессежид л note ишлэлийг хавсаргана
    var refused = false;
    setState(() {
      _sending = true;
    });
    try {
      final reply = _replyTo?['id'] as String?;
      if (reply != null && noteRef == null) {
        await SupabaseService.client.rpc('send_chat_message', params: {
          'p_receiver': widget.threadId,
          'p_body': text,
          'p_reply': reply,
        }).timeout(const Duration(seconds: 15));
      } else {
        await DiscoveryService().send(widget.threadId, text, note: noteRef);
      }
      if (!mounted && fromComposer) dropSentDraft(_seenKey, text);
      if (!_isCurrent) return;
      if (mounted && reply != null) setState(() => _replyTo = null);
      // Keep the draft until the server accepts it. Stickers must not erase
      // independently typed text, and a newer programmatic draft is retained.
      if (fromComposer) clearSentText(_ctrl, text);
      if (_pendingNote == noteRef) setState(() => _pendingNote = null);
    } catch (error) {
      refused = error is! TimeoutException;
      // Илгээж чадаагүй үед ноорог болон note ишлэл хэвээр үлдэнэ
      if (mounted && _isCurrent) {
        // The composer and note were never cleared; failure cannot overwrite
        // text entered after this request began.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                // It may still have arrived: a blind resend would double it.
                error is TimeoutException
                    ? MaybeSent.text
                    : discoveryError(error),
                style: const TextStyle(color: Colors.white)),
            backgroundColor: AppColors.dangerFill));
      }
    }
    if (!_isCurrent) return;
    setState(() => _sending = false);
    // A first message, a waiting request or a refused send (say, a block just
    // now) can change what may be sent next. Not awaited, so the next message
    // never waits.
    if (refused || _relationship.dmState != 'accepted') {
      _loadPartner(force: true);
    }
  }

  /// The emoji panel stands where the keyboard stands, never above it:
  /// opening it puts the keyboard away, and its keyboard button brings the
  /// keyboard back.
  void _toggleEmoji() {
    final open = !_showEmoji;
    setState(() => _showEmoji = open);
    if (open) {
      closeKeyboard();
    } else {
      _composerFocus.requestFocus();
    }
  }

  void _addEmoji(String e) {
    if (_sending || !_isCurrent) return;
    _ctrl.text += e;
    _ctrl.selection =
        TextSelection.fromPosition(TextPosition(offset: _ctrl.text.length));
  }

  void _sendSticker(String s) {
    if (!_sending && _isCurrent) _sendText(s);
  }

  @override
  void dispose() {
    _rememberSeen();
    // While a message is being edited its text is no draft.
    if (_isCurrent && !_forgotten) {
      keepChatDraft(_seenKey, _editing == null ? _ctrl.text : _beforeEdit);
    }
    WidgetsBinding.instance.removeObserver(this);
    CallScreen.history.removeListener(_onCallHistory);
    _relationshipTimer?.cancel();
    _unsubscribe();
    _typing?.dispose();
    _authSub?.cancel();
    _ctrl.removeListener(_syncCanSend);
    _ctrl.dispose();
    _canSend.dispose();
    _scrollDayTimer?.cancel();
    _scrollDayCheck?.cancel();
    _scrollDay.dispose();
    _composerFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Nobody is named before it is known who it is.
    final username = _partner?['username'] as String? ??
        (_relationshipKnown ? 'User' : '');
    final avatarUrl = _partner?['avatar_url'] as String?;
    final initial = username.replaceAll('@', '').isNotEmpty
        ? username.replaceAll('@', '')[0].toUpperCase()
        : '?';
    _presenceShown = _presenceLabel;
    // Өөрийн илгээсэн хамгийн сүүлийн мессеж (түүн дор "Үзсэн" харуулна)
    final items = _relationship.blocked ? _msgs : _timeline;
    final lastMineIdx = items.lastIndexWhere((m) => m['sender_id'] == _myId);
    void Function()? callBack(bool video) => _relationship.dmState != 'accepted'
        ? null
        : () => startCallFlow(context,
            partnerId: widget.threadId,
            partnerName: username,
            partnerAvatar: avatarUrl,
            video: video);

    return PopScope(
      // Android's back button closes the open emoji panel first. The iPhone
      // has none, and its edge swipe would stop working.
      canPop: !_showEmoji || defaultTargetPlatform != TargetPlatform.android,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) setState(() => _showEmoji = false);
      },
      child: Scaffold(
      backgroundColor: AppColors.bgBase,
      extendBodyBehindAppBar: true,
      appBar: _GlassAppBar(
        height: chatToolbarHeight(context),
        username: username,
        avatarUrl: avatarUrl,
        initial: initial,
        online: _partnerOnline,
        presenceLabel: _presenceLabel,
        typing: _typing?.other,
        onBack: () => context.canPop() ? context.pop() : context.go('/dm'),
        onTapPeer: () => context.push('/creator/${widget.threadId}'),
        onCall: _relationship.dmState != 'accepted'
            ? null
            : () => startCallFlow(context,
                partnerId: widget.threadId,
                partnerName: username,
                partnerAvatar: avatarUrl,
                video: false),
        onVideoCall: _relationship.dmState != 'accepted'
            ? null
            : () => startCallFlow(context,
                partnerId: widget.threadId,
                partnerName: username,
                partnerAvatar: avatarUrl,
                video: true),
        // Holding the picture shows it large; a tap opens the profile.
        onHoldAvatar: () {
          final url = avatarUrl;
          if (url == null || url.isEmpty || url.startsWith('nightowl://')) {
            return;
          }
          showPhotoViewer(context, url,
              actionLabel: tr('Профайл харах'),
              onAction: () => context.push('/creator/${widget.threadId}'));
        },
        onMore: _showThreadOptions,
      ),
      body: Stack(children: [
        // ── Aurora glow backdrop ──
        const Positioned.fill(child: _AuroraBackdrop()),
        Column(children: [
          Expanded(
              child: Stack(children: [
            Positioned.fill(
                child: KeyboardDismissArea(
                onDismiss: () {
                  if (_showEmoji) setState(() => _showEmoji = false);
                },
                child: _loading
                    ? const _ThreadSkeleton()
                    : _streamError
                        ? _ThreadErrorState(onRetry: _retrySubscribe)
                        : items.isEmpty
                            // Хоосон thread — profile hero 96 + presence шилэн pill.
                            // Below the app bar, and scrollable: with the
                            // keyboard up the space is short.
                            ? Padding(
                                padding: EdgeInsets.only(
                                    top: MediaQuery.paddingOf(context).top +
                                        chatToolbarHeight(context)),
                                child: Center(
                                child: SingleChildScrollView(
                                child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                    AppAvatar(
                                        imageUrl: avatarUrl,
                                        initial: initial,
                                        size: 96,
                                        showRing: true,
                                        showOnlineDot: _partnerOnline),
                                    const SizedBox(height: 16),
                                    Text(username, style: AppTextStyles.h1),
                                    const SizedBox(height: 8),
                                    Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 12, vertical: 5),
                                        decoration: BoxDecoration(
                                            color: AppColors.quiet,
                                            borderRadius: AppRadii.pillR),
                                        child: Text(_presenceLabel,
                                            style: AppTextStyles.bodyXs
                                                .copyWith(
                                                    color: _partnerOnline
                                                        ? AppColors.lime
                                                        : AppColors
                                                            .textSecondary,
                                                    fontWeight:
                                                        FontWeight.w600))),
                                    const SizedBox(height: 12),
                                    Text(tr('Яриа эхлүүлээрэй!'),
                                        style: AppTextStyles.bodyMd.copyWith(
                                            color: AppColors.textSecondary)),
                                  ]))))
                            : Align(
                                alignment: Alignment.topCenter,
                                child: ListView.builder(
                                    controller: _scroll,
                                    // Newest at offset 0: stays in view when the
                                    // keyboard opens or a photo finishes loading.
                                    reverse: true,
                                    shrinkWrap: true,
                                    // Дээд padding — glass app bar-ын доор эхэлж, гүйлгэхэд
                                    // мессежүүд bar-ын АРААР шилжин орно
                                    padding: EdgeInsets.fromLTRB(
                                        20,
                                        MediaQuery.paddingOf(context).top +
                                            chatToolbarHeight(context) +
                                            (_pinnedMessage == null
                                                ? 0
                                                : _pinnedBarHeight) +
                                            12,
                                        20,
                                        12),
                                    itemCount: items.length +
                                        (_pages.complete ? 0 : 1),
                                    itemBuilder: (_, index) {
                                      if (index == items.length) {
                                        return const OlderMessagesComing();
                                      }
                                      final i = items.length - 1 - index;
                                      final m = items[i];
                                      final isMe = m['sender_id'] == _myId;
                                      final rawText =
                                          m['body'] as String? ?? '';
                                      final sharedPost = _postLink
                                          .firstMatch(rawText)
                                          ?.group(1);
                                      final text = sharedPost == null
                                          ? rawText
                                          : tr('📷 Хуваалцсан пост\nДарж үзнэ үү ›');
                                      final time = m['created_at'] as String?;
                                      // Date separator
                                      final showDate = i == 0 ||
                                          !_sameDay(
                                              time,
                                              items[i - 1]['created_at']
                                                  as String?);
                                      // Bubble GROUP — дараалсан ижил илгээгчийн мессежүүдийг
                                      // нягт багцална (өдөр солигдоход групп таслагдана)
                                      final nextSameDay =
                                          i < items.length - 1 &&
                                              _sameDay(
                                                  items[i + 1]['created_at']
                                                      as String?,
                                                  time);
                                      final prevSame = !showDate &&
                                          items[i - 1]['sender_id'] ==
                                              m['sender_id'];
                                      final nextSame = nextSameDay &&
                                          items[i + 1]['sender_id'] ==
                                              m['sender_id'];
                                      final call = m['_call'] as CallInfo?;
                                      if (call != null) {
                                        return Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.stretch,
                                            children: [
                                              if (showDate)
                                                Center(
                                                    child: Padding(
                                                        padding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                                vertical: 12),
                                                        child: _DateChip(
                                                            label:
                                                                chatDayLabelOf(
                                                                    time)))),
                                              CallLogTile(
                                                  call: call,
                                                  me: _myId,
                                                  time: _timeStr(time),
                                                  onCallBack:
                                                      callBack(call.video)),
                                            ]);
                                      }
                                      final messageId = m['id'] as String;
                                      final mediaUrl = _photoUrl(m);
                                      final mediaPath =
                                          m['media_path'] as String?;
                                      final isVideo = mediaUrl != null &&
                                          isChatVideo(mediaPath);
                                      return AnimatedContainer(
                                          key: _messageKeys.putIfAbsent(
                                              messageId, GlobalKey.new),
                                          duration:
                                              const Duration(milliseconds: 300),
                                          decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(AppRadii.md),
                                              color: _flashId == messageId
                                                  ? AppColors.accentPurple
                                                      .withValues(alpha: 0.22)
                                                  : Colors.transparent),
                                          child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.stretch,
                                              children: [
                                                if (showDate)
                                                  Center(
                                                      child: Padding(
                                                          padding:
                                                              const EdgeInsets
                                                                  .symmetric(
                                                                  vertical: 12),
                                                          child: _DateChip(
                                                              label:
                                                                  chatDayLabelOf(
                                                                      time)))),
                                                Tooltip(
                                                    message: isMe
                                                        ? ''
                                                        : tr('Удаан дараад хариу үйлдэл эсвэл мэдээлэх'),
                                                    child: Semantics(
                                                        customSemanticsActions:
                                                            isMe
                                                                ? null
                                                                : {
                                                                    CustomSemanticsAction(
                                                                        label:
                                                                            tr('Мессежийг мэдээлэх')): () => showReportSheet(
                                                                        context,
                                                                        targetType:
                                                                            'message',
                                                                        targetId:
                                                                            m['id']
                                                                                as String),
                                                                  },
                                                        child: GestureDetector(
                                                            onTap: sharedPost != null
                                                                ? () => context.push(
                                                                    '/post/$sharedPost')
                                                                : linkTap(
                                                                    context,
                                                                    text),
                                                            onHorizontalDragEnd:
                                                                (d) {
                                                              if ((d.primaryVelocity ??
                                                                      0) >
                                                                  250) {
                                                                _startReply(m);
                                                              }
                                                            },
                                                            onDoubleTap: () =>
                                                                _react(
                                                                    m['id']
                                                                        as String,
                                                                    '❤️'),
                                                            onLongPress: () =>
                                                                _messageMenu(
                                                                    m['id']
                                                                        as String,
                                                                    isMe),
                                                            child: _Bubble(
                                                                text:
                                                                    mediaUrl != null && (text == chatPhotoLabel || text == chatVideoLabel)
                                                                        ? ''
                                                                        : text,
                                                                filePath: _fileKind(m) == null
                                                                    ? null
                                                                    : mediaPath,
                                                                photoUrl: isVideo ||
                                                                        _fileKind(m) != null
                                                                    ? null
                                                                    : mediaUrl,
                                                                videoUrl: isVideo ? mediaUrl : null,
                                                                onPhotoTap: mediaUrl == null ? null : () => isVideo ? showChatVideo(context, mediaUrl) : showPhotoViewer(context, mediaUrl),
                                                                edited: m['edited_at'] != null,
                                                                replyText: m['reply_to'] == null ? null : shownBody(_msgs.where((x) => x['id'] == m['reply_to']).firstOrNull?['body'] as String? ?? (_pages.complete ? tr('Мессеж устсан') : tr('Өмнөх мессеж'))),
                                                                onReplyTap: m['reply_to'] == null ? null : () => _showMessage(m['reply_to'] as String),
                                                                isMe: isMe,
                                                                time: _timeStr(time),
                                                                storyMediaUrl: m['story_media_url'] as String?,
                                                                noteText: m['note_text'] as String?,
                                                                isFirstInGroup: !prevSame,
                                                                isLastInGroup: !nextSame,
                                                                avatarUrl: avatarUrl,
                                                                onAvatarTap: () => context.push('/creator/${widget.threadId}'),
                                                                senderInitial: initial)))),
                                                if ((_reactions[m['id']] ??
                                                        const {})
                                                    .isNotEmpty)
                                                  Align(
                                                    alignment: isMe
                                                        ? Alignment.centerRight
                                                        : Alignment.centerLeft,
                                                    child: Padding(
                                                      padding: EdgeInsets.only(
                                                          left: isMe ? 0 : 44,
                                                          right: isMe ? 8 : 0,
                                                          bottom: 6),
                                                      child: Container(
                                                        key: ValueKey(
                                                            'reactions-${m['id']}'),
                                                        padding:
                                                            const EdgeInsets
                                                                .symmetric(
                                                                horizontal: 7,
                                                                vertical: 2),
                                                        decoration: BoxDecoration(
                                                            color: AppColors
                                                                .bgSurface,
                                                            borderRadius:
                                                                AppRadii.pillR,
                                                            border: Border.all(
                                                                color: AppColors
                                                                    .bgBase,
                                                                width: 2)),
                                                        child: Text(
                                                            _reactions[m['id']]!
                                                                .values
                                                                .toSet()
                                                                .join(' '),
                                                            style:
                                                                const TextStyle(
                                                                    fontSize:
                                                                        13)),
                                                      ),
                                                    ),
                                                  ),
                                                // "Үзсэн" — зөвхөн өөрийн сүүлийн мессеж уншигдсан үед
                                                if (isMe &&
                                                    i == lastMineIdx &&
                                                    (m['is_read'] == true))
                                                  Padding(
                                                      padding:
                                                          const EdgeInsets.only(
                                                              right: 4,
                                                              bottom: 8),
                                                      child: Row(
                                                          mainAxisAlignment:
                                                              MainAxisAlignment
                                                                  .end,
                                                          children: [
                                                            SculptedIcon(
                                                                Icons
                                                                    .done_all_rounded,
                                                                size: 14,
                                                                color: AppColors
                                                                    .neonCyan),
                                                            const SizedBox(
                                                                width: 4),
                                                            Text(tr('Үзсэн'),
                                                                style: AppTextStyles.bodyXs.copyWith(
                                                                    color: AppColors
                                                                        .neonCyan,
                                                                    fontWeight:
                                                                        FontWeight
                                                                            .w600)),
                                                          ])),
                                              ]));
                                    })))),
            if (!_loading && !_streamError && _msgs.isNotEmpty)
              Positioned(
                  top: _threadTop + 8,
                  left: 0,
                  right: 0,
                  child: IgnorePointer(
                      child: Center(
                          child: ValueListenableBuilder<String?>(
                              valueListenable: _scrollDay,
                              builder: (_, day, __) => AnimatedOpacity(
                                  key: const ValueKey('scroll-day'),
                                  opacity: day == null ? 0 : 1,
                                  duration: const Duration(milliseconds: 180),
                                  child:
                                      _DateChip(label: _scrollDayShown)))))),
            if (_pinnedMessage != null &&
                !_loading &&
                !_streamError &&
                !_relationship.blocked)
              Positioned(
                  top: MediaQuery.paddingOf(context).top +
                      chatToolbarHeight(context),
                  left: 0,
                  right: 0,
                  child: _pinnedBar()),
          ])),

          // ── Composer dock — дээд булан 28 шилэн панел (note ишлэл + input + emoji нэг дор) ──
          Container(
              decoration: BoxDecoration(
                  color: AppColors.bgElevated.withValues(alpha: 0.9),
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(AppRadii.xl)),
                  border: Border(top: BorderSide(color: AppColors.hairline2)),
                  boxShadow: AppColors.shadowDock),
              child: SafeArea(
                  top: false,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const SizedBox(height: 10),
                    if (_relationshipError)
                      ListTile(
                          title:
                              Text(tr('Мессежийн эрхийг шалгаж чадсангүй')),
                          trailing: IconButton(
                              tooltip: tr('Дахин шалгах'),
                              onPressed: _loadPartner,
                              icon: const Icon(Icons.refresh))),
                    if (_relationship.dmState == 'new')
                      ListTile(
                          leading: const Icon(Icons.mark_chat_unread_outlined),
                          title: Text(tr('Эхний мессеж хүсэлт болж очно'))),
                    if (_relationship.dmState == 'requested')
                      ListTile(
                          leading: const Icon(Icons.hourglass_empty),
                          title: Text(
                              tr('Хүсэлт илгээгдсэн · Зөвшөөрөл хүлээж байна')),
                          subtitle: _relationship.canSend
                              ? Text(
                                  tr('Зөвшөөрөхөөс нь өмнө ч үргэлжлүүлэн бичиж болно'))
                              : null),
                    if (_relationship.dmState == 'incoming')
                      ListTile(
                          title: Text(tr('Мессежийн хүсэлт')),
                          trailing:
                              Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                                tooltip: tr('Татгалзах'),
                                onPressed:
                                    _responding ? null : () => _respond(false),
                                icon: const Icon(AppIcons.close)),
                            IconButton(
                                tooltip: tr('Зөвшөөрөх'),
                                onPressed:
                                    _responding ? null : () => _respond(true),
                                icon: const Icon(Icons.check)),
                            IconButton(
                                tooltip: tr('Блоклох, мэдээлэх'),
                                onPressed: () => showUserOptionsSheet(context,
                                        userId: widget.threadId,
                                        username: username, onBlocked: () {
                                      _loadPartner();
                                      _retrySubscribe();
                                    }),
                                icon: const Icon(Icons.shield_outlined))
                          ])),
                    if (_relationshipKnown &&
                        !_relationshipError &&
                        {'blocked', 'closed'}.contains(_relationship.dmState))
                      ListTile(
                          leading: const Icon(Icons.lock_outline),
                          title: Text(
                              tr('Нууцлалын тохиргоогоор мессеж хязгаарлагдсан'))),
                    // Note-д хариулж байгаа бол ишлэл харуулна
                    if (_pendingNote != null)
                      Container(
                        margin: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                        decoration: BoxDecoration(
                            color: AppColors.bgSurface,
                            borderRadius: AppRadii.mdR),
                        child: Row(children: [
                          Container(
                              width: 3,
                              height: 32,
                              decoration: BoxDecoration(
                                  color: AppColors.neonCyan,
                                  borderRadius: BorderRadius.circular(2))),
                          const SizedBox(width: 10),
                          Expanded(
                              child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(tr('{0}-ийн note-д хариулж байна', [username]),
                                    style: AppTextStyles.bodyXs.copyWith(
                                        color: AppColors.neonCyan,
                                        fontWeight: FontWeight.w600)),
                                Text(_pendingNote!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyles.bodyXs.copyWith(
                                        color: AppColors.textSecondary)),
                              ])),
                          IconButton(
                              tooltip: tr('Note ишлэл арилгах'),
                              onPressed: _sending
                                  ? null
                                  : () => setState(() => _pendingNote = null),
                              icon: SculptedIcon(AppIcons.close,
                                  size: 18, color: AppColors.textTertiary)),
                        ]),
                      ),
                    if (_clipboardImage != null && _relationship.canSend)
                      ListTile(
                          key: const ValueKey('paste-photo-offer'),
                          dense: true,
                          leading: const Icon(Icons.content_paste_rounded,
                              color: AppColors.accentPurple),
                          title: Text(tr('Хуулсан зургийг илгээх')),
                          onTap: _sendingPhoto ? null : _pastePhoto,
                          trailing: IconButton(
                              tooltip: tr('Хаах'),
                              onPressed: _dismissClipboardOffer,
                              icon: const Icon(AppIcons.close, size: 18))),
                    if (_sendingPhoto)
                      Padding(
                        key: const ValueKey('media-sending'),
                        padding: const EdgeInsets.fromLTRB(20, 6, 20, 2),
                        child: Row(children: [
                          const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2)),
                          const SizedBox(width: 10),
                          Text(tr('Илгээж байна…'),
                              style: AppTextStyles.bodyXs
                                  .copyWith(color: AppColors.textSecondary)),
                        ]),
                      ),
                    if (_editing != null)
                      Container(
                        key: const ValueKey('edit-preview'),
                        margin: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                        padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                        decoration: BoxDecoration(
                            color: AppColors.bgSurface.withValues(alpha: .8),
                            borderRadius: BorderRadius.circular(AppRadii.md)),
                        child: Row(children: [
                          const Icon(Icons.edit_rounded,
                              size: 18, color: AppColors.accentPurple),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(tr('Мессеж засаж байна'),
                                      style: AppTextStyles.bodyXs.copyWith(
                                          color: AppColors.accentPurple,
                                          fontWeight: FontWeight.w600)),
                                  Text(_editing!['body'] as String? ?? '',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyles.bodyXs.copyWith(
                                          color: AppColors.textSecondary)),
                                ]),
                          ),
                          IconButton(
                              tooltip: tr('Засахыг болих'),
                              onPressed: _sending ? null : _cancelEdit,
                              icon: SculptedIcon(AppIcons.close,
                                  size: 18, color: AppColors.textTertiary)),
                        ]),
                      ),
                    if (_replyTo != null)
                      Container(
                        key: const ValueKey('reply-preview'),
                        margin: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                        padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
                        decoration: BoxDecoration(
                            color: AppColors.bgSurface.withValues(alpha: .8),
                            borderRadius: BorderRadius.circular(AppRadii.md)),
                        child: Row(children: [
                          Container(
                              width: 3,
                              height: 30,
                              decoration: BoxDecoration(
                                  color: AppColors.neonCyan,
                                  borderRadius: BorderRadius.circular(2))),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                      _replyTo!['sender_id'] == _myId
                                          ? tr('Өөртөө хариулж байна')
                                          : tr('{0}-д хариулж байна', [username]),
                                      style: AppTextStyles.bodyXs.copyWith(
                                          color: AppColors.neonCyan,
                                          fontWeight: FontWeight.w600)),
                                  Text(
                                      shownBody(
                                          _replyTo!['body'] as String? ?? ''),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyles.bodyXs.copyWith(
                                          color: AppColors.textSecondary)),
                                ]),
                          ),
                          IconButton(
                              tooltip: tr('Хариултыг болих'),
                              onPressed: () => setState(() => _replyTo = null),
                              icon: SculptedIcon(AppIcons.close,
                                  size: 18, color: AppColors.textTertiary)),
                        ]),
                      ),
                    // ── Messenger input: шилэн pill 52 + тусдаа gradient send FAB 44 ──
                    if (_voice)
                      VoiceRecordBar(onSend: _sendVoice, onClose: _closeVoice)
                    else
                      Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            // "+" (camera, file, place) on the left; it makes room
                            // for the text while something is being typed.
                            ValueListenableBuilder<TextEditingValue>(
                                valueListenable: _ctrl,
                                builder: (_, value, __) =>
                                    value.text.trim().isNotEmpty ||
                                            _editing != null
                                        ? const SizedBox.shrink()
                                        : Padding(
                                            padding: const EdgeInsets.only(
                                                right: 8, bottom: 4),
                                            child: _attachButton())),
                            // Шилэн pill — зүүн талд emoji toggle, текст сунадаг
                            Expanded(
                                child: Container(
                              constraints: const BoxConstraints(minHeight: 52),
                              decoration: BoxDecoration(
                                  color: AppColors.bgSurface,
                                  borderRadius: AppRadii.lgR),
                              // The buttons stay beside the last line while
                              // a long message makes the field taller.
                              child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                const SizedBox(width: 4),
                                // Emoji/sticker панел toggle (нээлттэй үед keyboard icon)
                                IconButton(
                                    onPressed: _sending
                                        ? null
                                        : _toggleEmoji,
                                    tooltip: 'Emoji / Sticker',
                                    icon: SculptedIcon(
                                        _showEmoji
                                            ? Icons.keyboard_outlined
                                            : Icons.emoji_emotions_outlined,
                                        size: 22,
                                        color: _showEmoji
                                            ? AppColors.neonCyan
                                            : AppColors.textSecondary)),
                                Expanded(
                                    child: TextField(
                                        controller: _ctrl,
                                        focusNode: _composerFocus,
                                        minLines: 1,
                                        maxLines: chatComposerMaxLines,
                                        // The server refuses anything longer.
                                        maxLength: 2000,
                                        style: AppTextStyles.bodyMd.copyWith(
                                            color: AppColors.textPrimary),
                                        textInputAction: chatReturnKey,
                                        cursorColor: AppColors.neonCyan,
                                        onTap: () {
                                          _checkClipboard();
                                          if (_showEmoji) {
                                            setState(() => _showEmoji = false);
                                          }
                                        },
                                        // Sending keeps the keyboard: the
                                        // default would close it each time.
                                        onEditingComplete: () {},
                                        onSubmitted: (_) => _send(),
                                        decoration: InputDecoration(
                                            counterText: '',
                                            hintText: tr('Мессеж бичих…'),
                                            hintStyle: AppTextStyles.bodyMd
                                                .copyWith(
                                                    color:
                                                        AppColors.textTertiary),
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                                    horizontal: 4,
                                                    vertical: 15),
                                            isDense: true,
                                            // The pill is the field's
                                            // background; no second fill.
                                            filled: false,
                                            border: InputBorder.none,
                                            enabledBorder: InputBorder.none,
                                            focusedBorder: InputBorder.none),
                                        contextMenuBuilder: (ctx, editable) =>
                                            AdaptiveTextSelectionToolbar
                                                .buttonItems(
                                              anchors:
                                                  editable.contextMenuAnchors,
                                              buttonItems: [
                                                ...editable
                                                    .contextMenuButtonItems,
                                                // Only the iPhone app can
                                                // read a copied picture.
                                                if (!kIsWeb &&
                                                    defaultTargetPlatform ==
                                                        TargetPlatform.iOS)
                                                  ContextMenuButtonItem(
                                                    label: tr('Зураг буулгах'),
                                                    onPressed: () {
                                                      ContextMenuController
                                                          .removeAny();
                                                      _pastePhoto();
                                                    },
                                                  ),
                                              ],
                                            ))),
                                ValueListenableBuilder<TextEditingValue>(
                                    valueListenable: _ctrl,
                                    builder: (_, value, __) => _sendingPhoto
                                        ? const Padding(
                                            padding: EdgeInsets.all(14),
                                            child: SizedBox(
                                                width: 20,
                                                height: 20,
                                                child:
                                                    CircularProgressIndicator(
                                                        strokeWidth: 2)))
                                        : value.text.trim().isNotEmpty ||
                                                _editing != null
                                            ? const SizedBox.shrink()
                                            : IconButton(
                                                key: const ValueKey(
                                                    'chat-photo'),
                                                onPressed: _sending
                                                    ? null
                                                    : _pickPhoto,
                                                tooltip: tr('Зураг, бичлэг илгээх'),
                                                icon: SculptedIcon(
                                                    Icons.image_outlined,
                                                    size: 22,
                                                    color: AppColors
                                                        .textSecondary))),
                                const SizedBox(width: 6),
                              ]),
                            )),
                            const SizedBox(width: 10),
                            // SEND — gradient circle FAB 44 + glow, дарахад агшина.
                            // Composer хоосон үед: glow-гүй, бүдэг дүүргэлт, дарагдахгүй.
                            Padding(
                                // In line with "+", in the middle of the pill.
                                padding: const EdgeInsets.only(bottom: 4),
                                child: ValueListenableBuilder<bool>(
                                valueListenable: _canSend,
                                builder: (_, canSend, __) {
                                  // Nothing written: speak instead.
                                  if (!canSend &&
                                      !_sending &&
                                      _editing == null &&
                                      _ctrl.text.trim().isEmpty &&
                                      _relationship.canSend &&
                                      VoiceRecorder.instance.available) {
                                    return VoiceStartButton(
                                        onTap: _sendingPhoto
                                            ? null
                                            : _startVoice);
                                  }
                                  final lit = canSend || _sending;
                                  return Semantics(
                                      button: true,
                                      enabled: canSend && !_sending,
                                      label: tr('Мессеж илгээх'),
                                      child: Tooltip(
                                          message: tr('Мессеж илгээх'),
                                          child: _ScaleTap(
                                            onTap: (canSend && !_sending)
                                                ? _send
                                                : null,
                                            child: AnimatedContainer(
                                                duration: const Duration(
                                                    milliseconds: 180),
                                                curve: Curves.easeOut,
                                                width: 44,
                                                height: 44,
                                                decoration: BoxDecoration(
                                                    shape: BoxShape.circle,
                                                    gradient: lit
                                                        ? AppColors
                                                            .accentGradient
                                                        : null,
                                                    color: lit
                                                        ? null
                                                        : AppColors.bgSurface,
                                                    boxShadow: lit
                                                        ? AppColors.glowShadow(AppColors.accentStart,
                                                            alpha: 0.45,
                                                            blur: 18,
                                                            offset:
                                                                const Offset(
                                                                    0, 8))
                                                        : null),
                                                child: _sending
                                                    ? const Padding(
                                                        padding: EdgeInsets.all(12),
                                                        child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                                                    : SculptedIcon(_editing != null ? Icons.check_rounded : AppIcons.send, color: lit ? Colors.white : AppColors.textTertiary, size: 19, active: lit, onDark: lit)),
                                          )));
                                })),
                          ]),
                    ),
                    if (_showEmoji)
                      ChatEmojiPanel(
                          onEmoji: _addEmoji, onSticker: _sendSticker),
                  ]))),
        ]),
      ]),
    ));
  }

  Widget _attachButton() {
    final enabled = !_sendingPhoto && !_sending && _relationship.canSend;
    return Semantics(
        button: true,
        enabled: enabled,
        label: tr('Нэмэх'),
        child: Tooltip(
            message: tr('Камер, файл, байршил'),
            child: _ScaleTap(
                key: const ValueKey('chat-attach'),
                onTap: enabled ? _attach : null,
                child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: enabled ? AppColors.accentGradient : null,
                        color: enabled
                            ? null
                            : AppColors.bgSurface.withValues(alpha: 0.7)),
                    child: Icon(Icons.add_rounded,
                        size: 24,
                        color: enabled
                            ? Colors.white
                            : AppColors.textTertiary)))));
  }

  // created_at нь UTC — орон нутгийн (UB, UTC+8) огноогоор бүлэглэнэ.
  // Эс тэгвээс шөнө 00:00–08:00-д илгээсэн мессежүүд өмнөх өдөрт бүлэглэгддэг.
  bool _sameDay(String? a, String? b) {
    if (a == null || b == null) return false;
    final da = DateTime.parse(a).toLocal();
    final db = DateTime.parse(b).toLocal();
    return da.year == db.year && da.month == db.month && da.day == db.day;
  }

  String _timeStr(String? iso) {
    if (iso == null) return '';
    final d = DateTime.parse(iso).toLocal();
    final h = d.hour.toString().padLeft(2, '0');
    final m = d.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}

const _nobodyWrites = AlwaysStoppedAnimation<bool>(false);

// ── Glass app bar (chevron back · neon-ring avatar w/ live dot · name + 'онлайн' · phone/video/more) ──
/// What a chat showed last time (see [ScreenCache]).
class _ThreadSeen {
  final List<Map<String, dynamic>> messages;
  final Map<String, dynamic> partner;
  final SocialRelationship relationship;
  const _ThreadSeen(
      {required this.messages,
      required this.partner,
      required this.relationship});
}

class _GlassAppBar extends StatelessWidget implements PreferredSizeWidget {
  final double height;
  final String username;
  final String? avatarUrl;
  final String initial;
  final bool online;
  final String presenceLabel;

  /// Whether they are writing now; that is said instead of the presence.
  final ValueListenable<bool>? typing;
  final VoidCallback onBack;
  final VoidCallback onTapPeer;
  final VoidCallback? onHoldAvatar;
  final VoidCallback onMore;
  // Calls, when this person may be called (Instagram's phone and camera).
  final VoidCallback? onCall, onVideoCall;
  const _GlassAppBar({
    required this.height,
    required this.username,
    required this.avatarUrl,
    required this.initial,
    required this.online,
    required this.presenceLabel,
    this.typing,
    required this.onBack,
    required this.onTapPeer,
    this.onHoldAvatar,
    required this.onMore,
    this.onCall,
    this.onVideoCall,
  });

  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top;
    // Web perf — BackdropFilter-гүй glass (өндөр alpha-аар)
    return ClipRRect(
      borderRadius: const BorderRadius.vertical(bottom: Radius.circular(AppRadii.lg)),
      child: Container(
        padding: EdgeInsets.fromLTRB(12, topPad + 6, 10, 8),
        decoration: BoxDecoration(
          // Solid: messages scrolled under it showed through the clock.
          color: AppColors.bgElevated,
          border: Border(bottom: BorderSide(color: AppColors.hairline2)),
        ),
        child: Row(children: [
          // round glass back button — апп даяар нэг л хэлбэр
          GlassIconButton(
            icon: AppIcons.back,
            iconSize: 24,
            tooltip: tr('Буцах'),
            onTap: onBack,
          ),
          const SizedBox(width: 6),
          // avatar in neon ring + жинхэнэ presence-ээр цэг
          GestureDetector(
            key: const ValueKey('chat-peer-avatar'),
            onTap: onTapPeer,
            onLongPress: onHoldAvatar,
            child: Semantics(
              button: true,
              label: tr('Профайл харах'),
              child: AppAvatar(
                  imageUrl: avatarUrl,
                  initial: initial,
                  size: 42,
                  showRing: true,
                  showOnlineDot: online),
            ),
          ),
          const SizedBox(width: 10),
          // name + presence sub (жинхэнэ last_seen_at-аас)
          Expanded(
              child: GestureDetector(
            onTap: onTapPeer,
            behavior: HitTestBehavior.opaque,
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(username,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTextStyles.h2.copyWith(height: 1.2)),
                  const SizedBox(height: 2),
                  Row(children: [
                    if (online) ...[
                      Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                              color: AppColors.lime, shape: BoxShape.circle)),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                        child: ValueListenableBuilder<bool>(
                            valueListenable: typing ?? _nobodyWrites,
                            builder: (_, writing, __) => Text(
                                writing ? tr('бичиж байна…') : presenceLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyles.bodyXs.copyWith(
                                    color: writing
                                        ? AppColors.accentText
                                        : online
                                            ? AppColors.lime
                                            : AppColors.textTertiary,
                                    fontWeight: FontWeight.w600,
                                    height: 1.2)))),
                  ]),
                ]),
          )),
          if (onCall != null) ...[
            GlassIconButton(
                key: const ValueKey('chat-call-audio'),
                icon: Icons.call_outlined,
                iconSize: 20,
                tooltip: tr('Дуут дуудлага'),
                onTap: onCall!),
            const SizedBox(width: 4),
          ],
          if (onVideoCall != null) ...[
            GlassIconButton(
                key: const ValueKey('chat-call-video'),
                icon: Icons.videocam_outlined,
                iconSize: 20,
                tooltip: tr('Видео дуудлага'),
                onTap: onVideoCall!),
            const SizedBox(width: 4),
          ],
          const SizedBox(width: 4),
          GlassIconButton(
              icon: AppIcons.more,
              iconSize: 20,
              tooltip: tr('Бусад'),
              onTap: onMore),
        ]),
      ),
    );
  }
}

// ── Web дээр hover cursor + дарахад агших tap wrapper (локал) ──
class _ScaleTap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const _ScaleTap({super.key, required this.child, this.onTap});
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

// ── Thread ачааллах skeleton — ээлжлэн зүүн/баруун bubble хэлбэрүүд ──
// The shared pulse: the same rhythm as every other loading page, and still
// for someone who turned motion off.
class _ThreadSkeleton extends StatelessWidget {
  const _ThreadSkeleton();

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
                  height: 40,
                  width: w * (0.35 + (i % 3) * 0.12),
                  decoration: BoxDecoration(
                      color: AppColors.bgSurface,
                      borderRadius: BorderRadius.circular(AppRadii.lg)),
                )),
        ],
      ),
    );
  }
}

// ── Realtime stream алдаа — retry товчтой ──
class _ThreadErrorState extends StatelessWidget {
  final VoidCallback onRetry;
  const _ThreadErrorState({required this.onRetry});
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

// ── Centered glass date-divider chip ──
class _DateChip extends StatelessWidget {
  final String label;
  const _DateChip({required this.label});
  @override
  Widget build(BuildContext context) {
    // Web perf — BackdropFilter-гүй glass chip
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
          color: AppColors.quiet, borderRadius: AppRadii.pillR),
      child: Text(label,
          style:
              AppTextStyles.labelSm.copyWith(color: AppColors.textSecondary)),
    );
  }
}

class _Bubble extends StatelessWidget {
  final String? photoUrl;

  /// A voice message or a file; [text] then says which one it is.
  final String? filePath;

  /// Poster of a video message (the video opens on tap).
  final String? videoUrl;

  /// Shows "edited" under a message whose text was changed after sending.
  final bool edited;
  final VoidCallback? onPhotoTap;
  final String? replyText;

  /// Goes to the message that was answered.
  final VoidCallback? onReplyTap;
  final String text, time;
  final bool isMe;
  final String? storyMediaUrl;
  final String? noteText;
  // Bubble GROUP байрлал — radius, зай, avatar, цаг эндээс шалтгаална
  final bool isFirstInGroup;
  final bool isLastInGroup;
  final String? avatarUrl; // партнёрын avatar (группийн сүүлийн bubble дээр)
  final VoidCallback? onAvatarTap; // opens their profile
  final String senderInitial;
  const _Bubble(
      {this.photoUrl,
      this.filePath,
      this.videoUrl,
      this.edited = false,
      this.onPhotoTap,
      this.replyText,
      this.onReplyTap,
      required this.text,
      required this.isMe,
      required this.time,
      this.storyMediaUrl,
      this.noteText,
      this.isFirstInGroup = true,
      this.isLastInGroup = true,
      this.avatarUrl,
      this.onAvatarTap,
      this.senderInitial = '?'});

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

  // Тэдний (партнёрын) bubble — намуун өнгө, хүрээгүй
  BoxDecoration get _themGlass => BoxDecoration(
        color: AppColors.bgSurface,
        borderRadius: _radius,
      );

  // Миний bubble — тунгалаг биш purpleGradient (цагаан текст Day, Night
  // хоёуланд 5.2:1+), сүүдэргүй
  BoxDecoration get _meGrad => BoxDecoration(
        gradient: AppColors.purpleGradient,
        borderRadius: _radius,
      );

  @override
  Widget build(BuildContext context) {
    final body = _buildBody(context);
    // Партнёрын мөр: группийн СҮҮЛИЙН bubble дээр л avatar 28 харагдана,
    // бусад мөрөнд ижил өргөнтэй хоосон зай (bubble-ууд шулуун эгнэнэ)
    final row = isMe
        ? Align(alignment: Alignment.centerRight, child: body)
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
                child: Align(alignment: Alignment.centerLeft, child: body)),
          ]);
    return Padding(
      // Ижил илгээгчийн дараалсан bubble-ууд 2px-ээр нягтарна
      padding: EdgeInsets.only(bottom: isLastInGroup ? 10 : 2),
      child: Column(
          crossAxisAlignment:
              isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            row,
            // Цаг (micro) — зөвхөн группийн сүүлийн bubble дор; an edited
            // message always says so.
            if (isLastInGroup || edited)
              Padding(
                  padding: EdgeInsets.only(
                      top: 3,
                      left: isMe ? 0 : 42,
                      right: isMe ? 6 : 0,
                      bottom: isLastInGroup ? 0 : 3),
                  child: Text(
                      edited
                          ? (isLastInGroup
                              ? tr('Засварласан · {0}', [time])
                              : tr('Засварласан'))
                          : time,
                      style: AppTextStyles.bodyXs
                          .copyWith(color: AppColors.textSecondary))),
          ]),
    );
  }

  // Мессежийн агуулга — төрлөөс (note/story/sticker/энгийн) хамаарна
  Widget _buildBody(BuildContext context) {
    final maxW = MediaQuery.sizeOf(context).width * kBubbleMaxWidthFactor;
    final photo = photoUrl;
    final video = videoUrl;
    if (photo == null && video == null && replyText == null) {
      return _buildCore(context, maxW);
    }
    return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment:
            isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (replyText != null)
            GestureDetector(
              onTap: onReplyTap,
              child: Container(
              constraints: BoxConstraints(maxWidth: maxW),
              margin: const EdgeInsets.only(bottom: 3),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                  color: AppColors.bgSurface.withValues(alpha: 0.8),
                  borderRadius: BorderRadius.circular(AppRadii.md),
                  border: Border(
                      left: BorderSide(color: AppColors.neonCyan, width: 3))),
              child: Text(replyText!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodyXs
                      .copyWith(color: AppColors.textSecondary)),
            )),
          if (photo != null)
            // Named for a screen reader, as the video below is.
            Semantics(
              button: true,
              image: true,
              label: tr('Зураг томруулж харах'),
              child: GestureDetector(
              onTap: onPhotoTap,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadii.md),
                child: ConstrainedBox(
                  constraints:
                      BoxConstraints(maxWidth: maxW * .85, maxHeight: 320),
                  child: AuthorizedImage(
                      imageUrl: photo,
                      fit: BoxFit.cover,
                      memCacheWidth: 900,
                      errorWidget: (_, __, ___) => Container(
                          width: 160,
                          height: 120,
                          color: AppColors.bgSurface,
                          child: Icon(Icons.broken_image_outlined,
                              color: AppColors.textTertiary))),
                ),
              ),
            )),
          if (video != null)
            ChatVideoTile(
                videoUrl: video, maxWidth: maxW * .85, onTap: onPhotoTap),
          if (text.isNotEmpty) ...[
            if (photo != null || video != null) const SizedBox(height: 4),
            _buildCore(context, maxW),
          ],
        ]);
  }

  Widget _buildCore(BuildContext context, double maxW) {
    final file = filePath;
    if (file != null) {
      final url = chatMediaUrl(file);
      final decoration = isMe ? _meGrad : _themGlass;
      return chatMediaKind(file) == ChatMediaKind.voice
          ? VoiceMessageTile(
              key: ValueKey(file),
              url: url,
              length: voiceLengthIn(text),
              isMe: isMe,
              decoration: decoration)
          : FileMessageTile(
              url: url,
              name: fileNameIn(text, file),
              isMe: isMe,
              decoration: decoration,
              maxWidth: maxW);
    }
    final place = locationIn(text);
    if (place != null) {
      return LocationMessageTile(
          at: place, name: placeNameIn(text), maxWidth: maxW);
    }
    // 📝 Note-д хариулсан → note ишлэл + хариу bubble
    if (noteText != null && noteText!.trim().isNotEmpty) {
      return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment:
              isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Text(isMe ? tr('Note-д хариулсан') : tr('Таны note-д хариулсан'),
                style: AppTextStyles.bodyXs.copyWith(
                    color: AppColors.textTertiary,
                    fontStyle: FontStyle.italic)),
            const SizedBox(height: 3),
            // Note ишлэл
            Container(
              constraints: BoxConstraints(maxWidth: maxW),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                  color: AppColors.bgSurface.withValues(alpha: 0.8),
                  borderRadius: BorderRadius.circular(AppRadii.md),
                  border: Border(
                      left: BorderSide(color: AppColors.neonCyan, width: 3))),
              child: Text(noteText!,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodyXs
                      .copyWith(color: AppColors.textSecondary)),
            ),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              constraints: BoxConstraints(maxWidth: maxW),
              decoration: isMe ? _meGrad : _themGlass,
              child: MessageText(text, isMe: isMe),
            ),
          ]);
    }
    // 📷 Story-д хариулсан → story thumbnail + тэмдэг + хариу bubble
    if (storyMediaUrl != null) {
      return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment:
              isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(AppRadii.sm),
                child: SizedBox(
                    width: 30,
                    height: 42,
                    child: AuthorizedImage(
                        imageUrl: storyMediaUrl!,
                        fit: BoxFit.cover,
                        memCacheWidth: 200,
                        errorWidget: (_, __, ___) => Container(
                            color: AppColors.bgSurface,
                            child: SculptedIcon(AppIcons.imageBroken,
                                size: 16, color: AppColors.textTertiary)))),
              ),
              const SizedBox(width: 6),
              Text(isMe ? tr('Story-д хариулсан') : tr('Таны story-д хариулсан'),
                  style: AppTextStyles.bodyXs.copyWith(
                      color: AppColors.textTertiary,
                      fontStyle: FontStyle.italic)),
            ]),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              constraints: BoxConstraints(maxWidth: maxW),
              decoration: (isMe ? _meGrad : _themGlass).copyWith(
                  border: Border(
                      left: BorderSide(
                          color: isMe ? Colors.white54 : AppColors.neonCyan,
                          width: 3))),
              child: MessageText(text, isMe: isMe),
            ),
          ]);
    }
    // 🦉 Owl sticker → its picture, without a bubble
    if (isOwlSticker(text)) {
      return OwlSticker(text, size: 148, animated: true);
    }
    // Sticker / emoji-only → дэвсгэргүй, том хэмжээгээр
    if (isEmojiOnly(text)) {
      return Text(text, style: const TextStyle(fontSize: 46));
    }
    // Энгийн текст bubble
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      constraints: BoxConstraints(maxWidth: maxW),
      decoration: isMe ? _meGrad : _themGlass,
      child: MessageText(text, isMe: isMe),
    );
  }
}
