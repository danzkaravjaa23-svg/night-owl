import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/stickers.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/owl_sticker.dart';
import '../services/gif_search.dart';
import 'gif_picker.dart';

/// Emoji, stickers, owls and GIFs under the message box of a chat or a group.
/// An emoji goes into the text; a sticker or a GIF is sent at once.
class ChatEmojiPanel extends ConsumerStatefulWidget {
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
      height: 240,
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
                          child: Center(
                              child: Text(e,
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
                  child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (icon != null) ...[icon, const SizedBox(width: 6)],
                        Text(label,
                            style: AppTextStyles.bodyMd.copyWith(
                                color: active
                                    ? AppColors.textPrimary
                                    : AppColors.textSecondary,
                                fontWeight: active
                                    ? FontWeight.w700
                                    : FontWeight.w500)),
                      ]),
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
