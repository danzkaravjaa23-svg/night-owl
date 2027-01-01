import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/stickers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/phone_app.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/owl_sticker.dart';
import '../services/gif_search.dart';
import 'gif_picker.dart';

/// The room at the foot of a chat that the keyboard and the emoji panel share,
/// one after the other. The panel takes the height the keyboard leaves while
/// it goes, and holds it until the keyboard has come: the field above them
/// stays where it is.
class KeyboardPlace extends StatefulWidget {
  /// The panel stands here, not the keyboard.
  final bool open;

  /// What the keyboard writes into.
  final FocusNode field;
  final Widget child;
  const KeyboardPlace(
      {super.key,
      required this.open,
      required this.field,
      required this.child});

  @override
  State<KeyboardPlace> createState() => _KeyboardPlaceState();
}

class _KeyboardPlaceState extends State<KeyboardPlace>
    with WidgetsBindingObserver {
  /// Runs while the keyboard is on its way, and anew at each step of it. With
  /// real keys none comes; the room closes when this ends.
  Timer? _coming;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _coming?.cancel();
    super.dispose();
  }

  void _expect() {
    _coming?.cancel();
    _coming = Timer(const Duration(milliseconds: 600),
        () => setState(() => _coming = null));
  }

  @override
  void didUpdateWidget(KeyboardPlace old) {
    super.didUpdateWidget(old);
    if (widget.open) {
      _coming?.cancel();
      _coming = null;
    } else if (old.open && widget.field.hasFocus && isPhoneApp) {
      _expect();
    }
  }

  @override
  void didChangeMetrics() {
    if (_coming != null) _expect();
    if (widget.open || _coming != null) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.open && _coming == null) return const SizedBox.shrink();
    // Asked of the window: a page keeps the keyboard's height from its body.
    final window = View.of(context);
    final keyboard =
        math.max(0.0, window.viewInsets.bottom - window.viewPadding.bottom) /
            window.devicePixelRatio;
    const full = ChatEmojiPanel.height;
    return SizedBox(
        height: math.max(0.0, full - keyboard),
        child: ClipRect(
            child: OverflowBox(
                alignment: Alignment.topCenter,
                minHeight: full,
                maxHeight: full,
                child: widget.child)));
  }
}

/// Emoji, stickers, owls and GIFs under the message box of a chat or a group.
/// An emoji goes into the text; a sticker or a GIF is sent at once.
class ChatEmojiPanel extends ConsumerStatefulWidget {
  static const height = 250.0;
  final ValueChanged<String> onEmoji, onSticker;
  const ChatEmojiPanel(
      {super.key, required this.onEmoji, required this.onSticker});

  @override
  ConsumerState<ChatEmojiPanel> createState() => _ChatEmojiPanelState();
}

class _ChatEmojiPanelState extends ConsumerState<ChatEmojiPanel> {
  String _tab = 'emoji'; // 'emoji' | 'sticker' | 'owl'

  Future<void> _gif(String key) async {
    final gif = await showGifPicker(context, key);
    if (gif != null && mounted) widget.onSticker(gifBody(gif));
  }

  @override
  Widget build(BuildContext context) {
    final isSticker = _tab == 'sticker';
    final isOwl = _tab == 'owl';
    final items = isSticker ? _kStickers : _kEmojis;
    final gifKey = ref.watch(gifKeyProvider).valueOrNull;
    return Container(
      height: ChatEmojiPanel.height - 10,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      decoration:
          BoxDecoration(color: AppColors.bgSurface, borderRadius: AppRadii.lgR),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        Row(children: [
          _tabButton('emoji', 'Emoji'),
          _tabButton('sticker', 'Sticker'),
          // The app's own owl, not the system emoji.
          _tabButton('owl', 'Owl',
              icon: const OwlEmotion(mood: OwlMood.wink, size: 20)),
          if (gifKey != null)
            _tabButton('gif', 'GIF', onTap: () => _gif(gifKey)),
        ]),
        Divider(height: 1, color: AppColors.hairline),
        Expanded(
            child: isOwl
                ? GridView.count(
                    crossAxisCount: 4,
                    padding: const EdgeInsets.all(8),
                    mainAxisSpacing: 6,
                    crossAxisSpacing: 6,
                    children: [
                      for (final s in kOwlStickers)
                        _Tap(
                          key: ValueKey('owl-sticker-$s'),
                          onTap: () => widget.onSticker(s),
                          child: OwlSticker(s),
                        ),
                    ],
                  )
                : GridView.count(
                    crossAxisCount: isSticker ? 5 : 8,
                    padding: const EdgeInsets.all(8),
                    children: [
                      for (final e in items)
                        _Tap(
                          onTap: () => (isSticker
                              ? widget.onSticker
                              : widget.onEmoji)(e),
                          // Pictures, and as large as their places allow.
                          child: Center(
                              child: Text(e,
                                  textScaler: TextScaler.noScaling,
                                  style: TextStyle(
                                      fontSize: isSticker ? 40 : 26))),
                        ),
                    ],
                  )),
      ]),
    );
  }

  Widget _tabButton(String key, String label,
      {Widget? icon, VoidCallback? onTap}) {
    final active = _tab == key;
    return Expanded(
        // Read out as a tab that is chosen or not, and never lower than a
        // finger.
        child: Semantics(
            button: true,
            selected: active,
            child: GestureDetector(
                onTap: onTap ?? () => setState(() => _tab = key),
                behavior: HitTestBehavior.opaque,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  decoration: BoxDecoration(
                      border: Border(
                          bottom: BorderSide(
                              color: active
                                  ? AppColors.neonCyan
                                  : Colors.transparent,
                              width: 2))),
                  // Large text grows only as far as the tab is wide.
                  child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        if (icon != null) ...[icon, const SizedBox(width: 6)],
                        Text(label,
                            style: AppTextStyles.bodyMd.copyWith(
                                color: active
                                    ? AppColors.textPrimary
                                    : AppColors.textSecondary,
                                fontWeight: active
                                    ? FontWeight.w700
                                    : FontWeight.w500)),
                      ])),
                ))));
  }
}

class _Tap extends StatelessWidget {
  final VoidCallback onTap;
  final Widget child;
  const _Tap({super.key, required this.onTap, required this.child});

  @override
  Widget build(BuildContext context) => PressFeedback(
      child: GestureDetector(
          behavior: HitTestBehavior.opaque, onTap: onTap, child: child));
}

// Эмодзи / стикер жагсаалт (UB шөнийн амьдралын сэдэвт тохируулсан)
const _kEmojis = [
  '😀',
  '😁',
  '😂',
  '🤣',
  '😊',
  '😍',
  '😘',
  '😎',
  '🤩',
  '🥳',
  '😜',
  '😏',
  '😢',
  '😭',
  '😡',
  '😴',
  '🤔',
  '😅',
  '🙄',
  '😱',
  '🥰',
  '😋',
  '🤤',
  '🤗',
  '👍',
  '👎',
  '👏',
  '🙏',
  '💪',
  '🙌',
  '🤙',
  '✌️',
  '👌',
  '🤝',
  '🫶',
  '👀',
  '🔥',
  '✨',
  '🎉',
  '💯',
  '❤️',
  '🧡',
  '💛',
  '💚',
  '💙',
  '💜',
  '🖤',
  '💔',
  '🍻',
  '🍺',
  '🍷',
  '🍸',
  '🍹',
  '🥂',
  '🍾',
  '🎶',
  '🎵',
  '🎤',
  '🎧',
  '🎸',
  '🕺',
  '💃',
  '🌃',
  '🌙',
  '⭐',
  '🎂',
  '🎁',
  '📸',
  '💋',
  '💎',
  '🚬',
  '🥃',
];
const _kStickers = [
  '🎉',
  '🔥',
  '❤️',
  '😂',
  '👍',
  '🥳',
  '🍻',
  '🌃',
  '🎶',
  '💃',
  '🕺',
  '💯',
  '😍',
  '🙌',
  '✨',
  '😎',
  '💋',
  '🥂',
  '🤩',
  '🫶',
  '🥰',
  '😘',
  '😭',
  '🤣',
  '😅',
  '😴',
  '🤯',
  '😈',
  '👻',
  '🤡',
  '🤭',
  '🙈',
  '👀',
  '👑',
  '🍾',
  '🍸',
  '🍺',
  '🎤',
  '🎧',
  '🎸',
  '🚕',
  '🌙',
  '⭐',
  '🌈',
  '💜',
  '💔',
  '🎂',
  '🎁',
  '🍕',
  '🍔',
  '🐺',
  '🐎',
  '🦅',
  '🏆',
];

// Зөвхөн эмодзиос бүрдсэн богино мессежийг том (sticker) хэлбэрээр харуулна.
// "??" and "_!_" are words, not pictures: every sign has to be an emoji.
final _emojiSigns = RegExp(
    // ignore: valid_regexps, the check does not know unicode: true
    r'^(?:\p{Extended_Pictographic}|\p{Emoji_Modifier}|\p{Regional_Indicator}'
    r'|[\u200d\ufe0f\s])+$',
    unicode: true);

bool isEmojiOnly(String s) {
  final t = s.trim();
  return t.isNotEmpty && t.runes.length <= 8 && _emojiSigns.hasMatch(t);
}
