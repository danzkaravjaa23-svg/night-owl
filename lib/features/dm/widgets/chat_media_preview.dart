import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/ask_leave.dart';
import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/photo_editor.dart';
import '../services/chat_media.dart';
import '../../../core/l10n/tr.dart';

/// What the person confirmed in the preview: the (edited) photos and the
/// videos, and the text to send with them.
class ChatMediaDraft {
  final List<ChatMediaPick> picks;
  final String caption;
  const ChatMediaDraft(this.picks, {this.caption = ''});
}

/// Shows the picked photos and videos before they are sent, like Instagram: a
/// photo can be cropped, given a colour look, drawn and written on, a caption
/// added, and nothing is sent until Send is pressed. Several stand in a row
/// below, where each can be opened or taken out. Returns null when the person
/// backs out. [typed] are words that stand in the chat's field as well.
Future<ChatMediaDraft?> showChatMediaPreview(
        BuildContext context, List<ChatMediaPick> picks,
        {required String recipient, String caption = '', String typed = ''}) =>
    Navigator.of(context, rootNavigator: true).push<ChatMediaDraft>(
        MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => ChatMediaPreview(
                picks: picks,
                recipient: recipient,
                caption: caption,
                typed: typed)));

/// Sends [picks] one after another from the preview, the caption with the
/// last. [send] answers true when it was sent, null when it may have been and
/// false when not: what is left then opens in the preview again, with its
/// edits and words. What may have been sent does not, as the chat has to be
/// looked at first. True when the last, and so the caption, was sent.
///
/// Once the chat was left ([left]) nobody can be asked: what was not sent is
/// tried once more, the rest goes on, and [lost] is told how many stayed.
Future<bool> previewAndSendMedia(
  List<ChatMediaPick> picks, {
  required String caption,
  required Future<ChatMediaDraft?> Function(
          List<ChatMediaPick> picks, String caption)
      preview,
  required Future<bool?> Function(ChatMediaPick pick, String caption) send,
  required bool Function() left,
  required void Function(int count) lost,
}) async {
  bool? sent;
  while (picks.isNotEmpty) {
    final draft = await preview(picks, caption);
    if (draft == null) return false;
    picks = [...draft.picks];
    caption = draft.caption;
    var stayed = 0;
    do {
      final words = picks.length == 1 ? caption : '';
      sent = await send(picks.first, words);
      if (sent == false && left()) {
        sent = await send(picks.first, words);
        if (sent == false) stayed++;
      }
      if (sent != false || left()) picks.removeAt(0);
    } while ((sent == true || left()) && picks.isNotEmpty);
    if (stayed > 0) lost(stayed);
  }
  return sent == true;
}

class ChatMediaPreview extends StatefulWidget {
  final List<ChatMediaPick> picks;
  final String recipient, caption, typed;
  const ChatMediaPreview(
      {super.key,
      required this.picks,
      required this.recipient,
      this.caption = '',
      this.typed = ''});

  @override
  State<ChatMediaPreview> createState() => _ChatMediaPreviewState();
}

class _ChatMediaPreviewState extends State<ChatMediaPreview> {
  late final _caption = TextEditingController(text: widget.caption);

  late final _picks = [...widget.picks];
  int _at = 0;

  /// The crop, colour look and drawings of the photos that were opened.
  final _edits = <ChatMediaPick, PhotoEditorController>{};

  /// Of the one that shows; null for a video.
  PhotoEditorController? get _edit => switch (_picks[_at]) {
        ChatMediaPick(:final photo?) && final pick => _edits[pick] ??=
            PhotoEditorController(photo),
        _ => null,
      };
  bool _busy = false;

  @override
  void dispose() {
    _caption.dispose();
    for (final edit in _edits.values) {
      edit.dispose();
    }
    super.dispose();
  }

  void _remove() => setState(() {
        _picks.removeAt(_at);
        if (_at == _picks.length) _at--;
      });

  Future<void> _send() async {
    if (_busy) return;
    final caption = _caption.text.trim();
    setState(() => _busy = true);
    try {
      final picks = [
        for (final pick in _picks)
          switch (_edits[pick]) {
            final edit? => ChatMediaPick.photo(await edit.render()),
            null => pick,
          }
      ];
      if (!mounted) return;
      Navigator.of(context).pop(ChatMediaDraft(picks, caption: caption));
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Зургийг засаж чадсангүй. Дахин оролдоно уу.'))));
    }
  }

  /// The cross, and Android's back. What was chosen together, edited or
  /// written is not thrown away unasked, nor while it is being prepared.
  Future<void> _leave() async {
    if (_busy) return;
    final worked = _picks.length > 1 ||
        _caption.text.trim() != widget.typed ||
        _edits[_picks[_at]]?.untouched == false;
    if (worked && !await askToLeave(context)) return;
    if (mounted) Navigator.of(context).pop();
  }

  /// The caption field and the send button.
  Widget _captionRow() => Container(
        color: Colors.black,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Container(
              constraints: const BoxConstraints(minHeight: 48),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                  color: Colors.white12,
                  borderRadius: BorderRadius.circular(AppRadii.lg)),
              child: TextField(
                  key: const ValueKey('chat-preview-caption'),
                  controller: _caption,
                  enabled: !_busy,
                  minLines: 1,
                  maxLines: 4,
                  maxLength: 2000,
                  textCapitalization: TextCapitalization.sentences,
                  style: AppTextStyles.bodyMd.copyWith(color: Colors.white),
                  cursorColor: Colors.white,
                  decoration: InputDecoration(
                      hintText: tr('Тайлбар нэмэх…'),
                      hintStyle:
                          AppTextStyles.bodyMd.copyWith(color: Colors.white54),
                      counterText: '',
                      filled: false,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 13),
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none)),
            ),
          ),
          const SizedBox(width: 10),
          Semantics(
            button: true,
            label: tr('Илгээх'),
            child: Tooltip(
              message: tr('Илгээх'),
              child: InkWell(
                key: const ValueKey('chat-preview-send'),
                customBorder: const CircleBorder(),
                onTap: _busy ? null : _send,
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: const BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: AppColors.accentGradient),
                  child: _busy
                      ? const Padding(
                          padding: EdgeInsets.all(13),
                          child: CircularProgressIndicator(
                              color: Colors.white, strokeWidth: 2))
                      : Center(
                          child: Badge(
                              isLabelVisible: _picks.length > 1,
                              label: Text('${_picks.length}'),
                              backgroundColor: Colors.white,
                              textColor: Colors.black,
                              offset: const Offset(12, -12),
                              child: const Icon(Icons.send_rounded,
                                  color: Colors.white, size: 21))),
                ),
              ),
            ),
          ),
        ]),
      );

  /// All that go together: a tap opens one, one more takes it out.
  Widget _row() => SizedBox(
        height: 64,
        child: ListView.separated(
          key: const ValueKey('chat-preview-row'),
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          itemCount: _picks.length,
          separatorBuilder: (_, __) => const SizedBox(width: 6),
          itemBuilder: (_, index) => _tile(index),
        ),
      );

  Widget _tile(int index) {
    final photo = _picks[index].photo, chosen = index == _at;
    return Semantics(
      button: true,
      selected: chosen,
      label: '${index + 1}/${_picks.length}',
      child: GestureDetector(
        key: ValueKey('chat-preview-item-$index'),
        onTap: _busy
            ? null
            : () => chosen ? _remove() : setState(() => _at = index),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.sm),
          child: SizedBox.square(
            dimension: 56,
            child: Stack(fit: StackFit.expand, children: [
              photo == null
                  ? const ColoredBox(
                      color: Colors.white12,
                      child: Icon(Icons.videocam_rounded, color: Colors.white))
                  : Image.memory(photo,
                      fit: BoxFit.cover,
                      cacheWidth: 168,
                      gaplessPlayback: true),
              if (chosen)
                ColoredBox(
                    color: Colors.black54,
                    child: Icon(Icons.delete_outline_rounded,
                        semanticLabel: tr('Хасах'),
                        color: Colors.white,
                        size: 22)),
            ]),
          ),
        ),
      ),
    );
  }

  /// Height the caption row takes at rest (one line).
  static const _captionRest = 70.0;

  @override
  Widget build(BuildContext context) {
    final video = _picks[_at].video;
    final edit = _edit;
    final media = MediaQuery.of(context);
    // How far the keyboard rises above the safe area's bottom edge.
    final lift = (media.viewInsets.bottom - media.viewPadding.bottom)
        .clamp(0.0, double.infinity);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (popped || _busy) return;
        // Also a line that was drawn from the edge of the screen.
        edit?.tool == PhotoTool.draw ? edit!.use(PhotoTool.crop) : _leave();
      },
      child: DarkSystemUi(
      child: Scaffold(
      backgroundColor: Colors.black,
      // The picture keeps its place and size when the keyboard opens: only
      // the caption row rides up over it. Resizing the picture area would
      // start the crop over, losing what the person had just framed.
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        maintainBottomViewPadding: true,
        child: Stack(children: [
          Positioned.fill(
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
                child: Row(children: [
                  IconButton(
                      tooltip: tr('Болих'),
                      onPressed: _busy ? null : _leave,
                      icon: const Icon(Icons.close_rounded,
                          color: Colors.white, size: 28)),
                  Expanded(
                      child: Text(tr('{0}-д илгээх', [widget.recipient]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.labelLg
                              .copyWith(color: Colors.white))),
                  if (edit != null)
                    PhotoEditorActions(controller: edit, enabled: !_busy),
                ]),
              ),
              Expanded(
                child: Padding(
                  key: ObjectKey(_picks[_at]),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: edit != null
                      ? PhotoEditorCanvas(controller: edit)
                      : Center(
                          child: ClipRRect(
                              borderRadius: BorderRadius.circular(AppRadii.md),
                              child: NetworkVideo(
                                  key: const ValueKey('chat-preview-video'),
                                  url: video!.path,
                                  autoplay: true,
                                  showControls: true))),
                ),
              ),
              if (edit != null)
                PhotoEditorTools(controller: edit, enabled: !_busy),
              if (_picks.length > 1) _row(),
              const SizedBox(height: _captionRest),
            ]),
          ),
          Positioned(left: 0, right: 0, bottom: lift, child: _captionRow()),
        ]),
      ),
    )));
  }
}
