import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/image_crop.dart';
import '../../../core/widgets/network_video.dart';
import '../services/chat_media.dart';

/// What the person confirmed in the preview: the (edited) photo or the
/// video, and the text to send with it.
class ChatMediaDraft {
  final Uint8List? photo;
  final XFile? video;
  final String caption;
  const ChatMediaDraft({this.photo, this.video, this.caption = ''});
}

/// Shows a picked photo or video before it is sent, like Instagram: the
/// photo can be turned and cropped, a caption added, and nothing is sent
/// until Send is pressed. Returns null when the person backs out.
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
  /// Crop shapes: null keeps the picture's own shape.
  static const _shapes = <(String, double?)>[
    ('Эх', null),
    ('1:1', 1),
    ('4:5', 4 / 5),
    ('16:9', 16 / 9),
  ];

  late final _caption = TextEditingController(text: widget.caption);
  ui.Image? _image;
  bool _undecodable = false;
  int _turns = 0;
  double? _shape;
  bool _busy = false;

  // The crop is what shows inside the frame: the picture is laid out to
  // cover it (scale _cover) and the person zooms and drags it.
  TransformationController _view = TransformationController();
  String? _viewFor;
  Size _frame = Size.zero;
  double _cover = 1;

  @override
  void initState() {
    super.initState();
    final photo = widget.pick.photo;
    if (photo != null) _decode(photo);
  }

  Future<void> _decode(Uint8List photo) async {
    try {
      final image = await decodePicture(photo);
      if (!mounted) {
        image.dispose();
        return;
      }
      setState(() => _image = image);
    } catch (_) {
      // Unknown format: it can still be sent as it is.
      if (mounted) setState(() => _undecodable = true);
    }
  }

  @override
  void dispose() {
    _caption.dispose();
    _view.dispose();
    _image?.dispose();
    super.dispose();
  }

  /// The part of the turned picture inside the frame, in its pixels.
  Rect _cropRect() {
    final matrix = _view.value;
    final zoom = matrix.getMaxScaleOnAxis();
    final shift = matrix.getTranslation();
    final unit = zoom * _cover;
    return Rect.fromLTWH(-shift.x / unit, -shift.y / unit, _frame.width / unit,
        _frame.height / unit);
  }

  Future<void> _send() async {
    if (_busy) return;
    final caption = _caption.text.trim();
    final video = widget.pick.video;
    if (video != null) {
      Navigator.of(context).pop(ChatMediaDraft(video: video, caption: caption));
      return;
    }
    final original = widget.pick.photo!;
    final image = _image;
    if (image == null) {
      Navigator.of(context)
          .pop(ChatMediaDraft(photo: original, caption: caption));
      return;
    }
    final crop = _cropRect();
    final full = Offset.zero & turnedSize(image, _turns);
    final untouched = _turns == 0 &&
        (crop.left - full.left).abs() < 1.5 &&
        (crop.top - full.top).abs() < 1.5 &&
        (crop.right - full.right).abs() < 1.5 &&
        (crop.bottom - full.bottom).abs() < 1.5;
    if (untouched) {
      Navigator.of(context)
          .pop(ChatMediaDraft(photo: original, caption: caption));
      return;
    }
    setState(() => _busy = true);
    try {
      final edited =
          await cropPictureToJpeg(image, quarterTurns: _turns, crop: crop);
      if (!mounted) return;
      Navigator.of(context)
          .pop(ChatMediaDraft(photo: edited, caption: caption));
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Зургийг засаж чадсангүй. Дахин оролдоно уу.')));
    }
  }

  Widget _photo(BoxConstraints box) {
    final image = _image;
    if (image == null) {
      return _undecodable
          ? Image.memory(widget.pick.photo!, fit: BoxFit.contain)
          : const CircularProgressIndicator(color: Colors.white70);
    }
    final turned = turnedSize(image, _turns);
    final shape = _shape ?? turned.width / turned.height;
    final maxW = box.maxWidth, maxH = box.maxHeight;
    final width = maxW / maxH > shape ? maxH * shape : maxW;
    final frame = Size(width, width / shape);
    final cover = frame.width / turned.width > frame.height / turned.height
        ? frame.width / turned.width
        : frame.height / turned.height;
    final laid = Size(turned.width * cover, turned.height * cover);
    // A new shape, turn or screen size starts centered, at full view.
    final key = '${frame.width.toStringAsFixed(1)}x'
        '${frame.height.toStringAsFixed(1)}/$_turns';
    if (key != _viewFor) {
      final old = _view;
      _view = TransformationController(Matrix4.translationValues(
          -(laid.width - frame.width) / 2,
          -(laid.height - frame.height) / 2,
          0));
      _viewFor = key;
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    _frame = frame;
    _cover = cover;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.md),
      child: SizedBox.fromSize(
        size: frame,
        child: InteractiveViewer(
          key: ValueKey(key),
          transformationController: _view,
          constrained: false,
          minScale: 1,
          maxScale: 5,
          child: SizedBox.fromSize(
            size: laid,
            child: RotatedBox(
                quarterTurns: _turns,
                child: RawImage(
                    image: image,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.medium)),
          ),
        ),
      ),
    );
  }

  Widget _tools() => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(children: [
          TextButton.icon(
              key: const ValueKey('chat-preview-rotate'),
              onPressed: _busy
                  ? null
                  : () => setState(() => _turns = (_turns + 1) % 4),
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              icon: const Icon(Icons.rotate_90_degrees_cw_rounded, size: 20),
              label: const Text('Эргүүлэх')),
          const SizedBox(width: 6),
          for (final (label, shape) in _shapes)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: ChoiceChip(
                  key: ValueKey('chat-preview-shape-$label'),
                  label: Text(label),
                  selected: _shape == shape,
                  showCheckmark: false,
                  onSelected:
                      _busy ? null : (_) => setState(() => _shape = shape),
                  labelStyle: AppTextStyles.bodyXs.copyWith(
                      color: _shape == shape ? Colors.white : Colors.white70,
                      fontWeight: FontWeight.w600),
                  backgroundColor: Colors.white12,
                  selectedColor: AppColors.accentPurple,
                  side: BorderSide.none),
            ),
        ]),
      );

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
                      hintText: 'Тайлбар нэмэх…',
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
            label: 'Илгээх',
            child: Tooltip(
              message: 'Илгээх',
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
    final editable = video == null && _image != null;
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
                padding: const EdgeInsets.fromLTRB(4, 4, 16, 4),
                child: Row(children: [
                  IconButton(
                      tooltip: 'Болих',
                      onPressed:
                          _busy ? null : () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded,
                          color: Colors.white, size: 28)),
                  Expanded(
                      child: Text('${widget.recipient}-д илгээх',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.labelLg
                              .copyWith(color: Colors.white))),
                ]),
              ),
              Expanded(
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: LayoutBuilder(
                      builder: (context, box) => Center(
                          child: video != null
                              ? ClipRRect(
                                  borderRadius:
                                      BorderRadius.circular(AppRadii.md),
                                  child: NetworkVideo(
                                      key: const ValueKey('chat-preview-video'),
                                      url: video.path,
                                      autoplay: true,
                                      contain: true,
                                      showControls: true))
                              : _photo(box))),
                ),
              ),
              if (editable) ...[
                _tools(),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text('Хоёр хуруугаар томруулж, чирж тайрна',
                      style:
                          AppTextStyles.bodyXs.copyWith(color: Colors.white54)),
                ),
              ],
              const SizedBox(height: _captionRest),
            ]),
          ),
          Positioned(left: 0, right: 0, bottom: lift, child: _captionRow()),
        ]),
      ),
    );
  }
}
