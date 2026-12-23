import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/network_video.dart';
import '../../../core/widgets/photo_editor.dart';
import '../services/chat_media.dart';
import '../../../core/l10n/tr.dart';

/// What the person confirmed in the preview: the (edited) photo or the
/// video, and the text to send with it.
class ChatMediaDraft {
  final Uint8List? photo;
  final XFile? video;
  final String caption;
  const ChatMediaDraft({this.photo, this.video, this.caption = ''});

  /// The same photo or video, to be shown again when it could not be sent.
  ChatMediaPick get pick =>
      video == null ? ChatMediaPick.photo(photo!) : ChatMediaPick.video(video!);
}

/// Shows a picked photo or video before it is sent, like Instagram: the
/// photo can be cropped, given a colour look, drawn and written on, a caption
/// added, and nothing is sent until Send is pressed. Returns null when the person backs out.
Future<ChatMediaDraft?> showChatMediaPreview(
        BuildContext context, ChatMediaPick pick,
        {required String recipient, String caption = ''}) =>
    Navigator.of(context, rootNavigator: true).push<ChatMediaDraft>(
        MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => ChatMediaPreview(
                pick: pick, recipient: recipient, caption: caption)));

class ChatMediaPreview extends StatefulWidget {
  final ChatMediaPick pick;
  final String recipient, caption;
  const ChatMediaPreview(
      {super.key,
      required this.pick,
      required this.recipient,
      this.caption = ''});

  @override
  State<ChatMediaPreview> createState() => _ChatMediaPreviewState();
}

class _ChatMediaPreviewState extends State<ChatMediaPreview> {
  late final _caption = TextEditingController(text: widget.caption);

  /// The photo's crop, colour look and drawings; null for a video.
  late final PhotoEditorController? _edit = switch (widget.pick.photo) {
    final photo? => PhotoEditorController(photo),
    null => null,
  };
  bool _busy = false;

  @override
  void dispose() {
    _caption.dispose();
    _edit?.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    final caption = _caption.text.trim();
    final edit = _edit;
    if (edit == null) {
      Navigator.of(context)
          .pop(ChatMediaDraft(video: widget.pick.video, caption: caption));
      return;
    }
    setState(() => _busy = true);
    try {
      final photo = await edit.render();
      if (!mounted) return;
      Navigator.of(context).pop(ChatMediaDraft(photo: photo, caption: caption));
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(tr('Зургийг засаж чадсангүй. Дахин оролдоно уу.'))));
    }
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
                      : const Icon(Icons.send_rounded,
                          color: Colors.white, size: 21),
                ),
              ),
            ),
          ),
        ]),
      );

  /// Height the caption row takes at rest (one line).
  static const _captionRest = 70.0;

  @override
  Widget build(BuildContext context) {
    final video = widget.pick.video;
    final edit = _edit;
    final media = MediaQuery.of(context);
    // How far the keyboard rises above the safe area's bottom edge.
    final lift = (media.viewInsets.bottom - media.viewPadding.bottom)
        .clamp(0.0, double.infinity);
    return Scaffold(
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
                      onPressed:
                          _busy ? null : () => Navigator.of(context).pop(),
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
                                  contain: true,
                                  showControls: true))),
                ),
              ),
              if (edit != null)
                PhotoEditorTools(controller: edit, enabled: !_busy),
              const SizedBox(height: _captionRest),
            ]),
          ),
          Positioned(left: 0, right: 0, bottom: lift, child: _captionRow()),
        ]),
      ),
    );
  }
}
