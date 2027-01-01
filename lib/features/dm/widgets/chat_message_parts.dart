import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/l10n/tr.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/sculpted_icon.dart';
import 'message_text.dart';

/// The same six the server takes (react_to_message, react_to_group_message).
const chatReactions = ['❤️', '😂', '😮', '😢', '😡', '👍'];

/// The reactions on top of a message's menu; [mine] is the one I gave.
class ReactionChoices extends StatelessWidget {
  final String? mine;
  final void Function(String emoji) onPick;
  const ReactionChoices({super.key, required this.mine, required this.onPick});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child:
            Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
          for (final emoji in chatReactions)
            Semantics(
              button: true,
              selected: mine == emoji,
              label: tr('Хариу үйлдэл {0}', [emoji]),
              child: InkWell(
                key: ValueKey('reaction-$emoji'),
                borderRadius: BorderRadius.circular(AppRadii.lg),
                onTap: () => onPick(emoji),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: mine == emoji
                          ? AppColors.silver.withValues(alpha: .18)
                          : Colors.transparent),
                  // Six have to fit beside each other, however large the text.
                  child: Text(emoji,
                      textScaler: TextScaler.noScaling,
                      style: const TextStyle(fontSize: 28)),
                ),
              ),
            ),
        ]),
      );
}

/// [message] with the reactions it was [given] on its lower edge, as on
/// Instagram: under the time they looked like the next message's.
class ReactedMessage extends StatelessWidget {
  final Widget message;
  final Iterable<String> given;
  final bool isMe;
  final String id;
  final VoidCallback? onTap;
  const ReactedMessage(
      {super.key,
      required this.message,
      required this.given,
      required this.isMe,
      required this.id,
      this.onTap});

  @override
  Widget build(BuildContext context) {
    final kinds = given.toSet();
    // Always in a Stack: taken out of it and put back, a voice message would
    // be made anew with the first reaction and stop playing.
    return Stack(children: [
      Padding(
          padding: EdgeInsets.only(
              bottom: given.isEmpty
                  ? 0
                  : MediaQuery.textScalerOf(context).scale(16) + 2),
          child: message),
      if (given.isNotEmpty)
        Positioned(
          bottom: 0,
          left: isMe ? null : 46,
          right: isMe ? 10 : null,
          child: GestureDetector(
            key: ValueKey('reactions-$id'),
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                  color: AppColors.bgSurface,
                  borderRadius: AppRadii.pillR,
                  border: Border.all(color: AppColors.bgBase, width: 2)),
              child: Text(
                  [...kinds, if (given.length > kinds.length) '${given.length}']
                      .join(' '),
                  style: AppTextStyles.bodyXs
                      .copyWith(fontSize: 13, color: AppColors.textSecondary)),
            ),
          ),
        ),
    ]);
  }
}

/// Above the composer: the message being answered.
class ReplyPreview extends StatelessWidget {
  final String title, body;
  final VoidCallback onClose;
  const ReplyPreview(
      {super.key,
      required this.title,
      required this.body,
      required this.onClose});

  @override
  Widget build(BuildContext context) => Container(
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
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  style: AppTextStyles.bodyXs.copyWith(
                      color: AppColors.neonCyan, fontWeight: FontWeight.w600)),
              Text(shownBody(body),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodyXs
                      .copyWith(color: AppColors.textSecondary)),
            ]),
          ),
          IconButton(
              tooltip: tr('Хариултыг болих'),
              onPressed: onClose,
              icon: SculptedIcon(AppIcons.close,
                  size: 18, color: AppColors.textTertiary)),
        ]),
      );
}

/// Above a bubble: the message it answers. A tap goes there.
class QuotedMessage extends StatelessWidget {
  final String text;
  final double maxWidth;
  final VoidCallback? onTap;
  const QuotedMessage(this.text,
      {super.key, required this.maxWidth, this.onTap});

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          constraints: BoxConstraints(maxWidth: maxWidth),
          margin: const EdgeInsets.only(bottom: 3),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
              color: AppColors.bgSurface.withValues(alpha: 0.8),
              borderRadius: BorderRadius.circular(AppRadii.md),
              border:
                  Border(left: BorderSide(color: AppColors.neonCyan, width: 3))),
          child: Text(text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTextStyles.bodyXs
                  .copyWith(color: AppColors.textSecondary)),
        ),
      );
}

/// A message pulled to the right is answered. It follows the finger, and an
/// arrow says when letting go is enough.
class SwipeToReply extends StatefulWidget {
  /// Null: there is no answering here, and the message stays where it is.
  final VoidCallback? onReply;
  final Widget child;
  const SwipeToReply({super.key, required this.onReply, required this.child});

  @override
  State<SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<SwipeToReply>
    with SingleTickerProviderStateMixin {
  static const _enough = 56.0;
  late final _pull = AnimationController(
      vsync: this,
      upperBound: _enough * 1.4,
      duration: const Duration(milliseconds: 160));

  void _drag(DragUpdateDetails d) {
    final before = _pull.value;
    _pull.value = before + d.delta.dx;
    if (before < _enough && _pull.value >= _enough) {
      HapticFeedback.selectionClick();
    }
  }

  void _letGo(DragEndDetails d) {
    // A quick flick is enough too, as before.
    if (_pull.value >= _enough || (d.primaryVelocity ?? 0) > 250) {
      widget.onReply?.call();
    }
    _pull.animateBack(0, curve: Curves.easeOut);
  }

  @override
  void dispose() {
    _pull.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        onHorizontalDragUpdate: widget.onReply == null ? null : _drag,
        onHorizontalDragEnd: widget.onReply == null ? null : _letGo,
        onHorizontalDragCancel: () => _pull.animateBack(0),
        child: AnimatedBuilder(
          animation: _pull,
          child: widget.child,
          builder: (_, child) => Stack(
              alignment: Alignment.centerLeft,
              clipBehavior: Clip.none,
              children: [
                if (_pull.value > 0)
                  Opacity(
                      opacity: (_pull.value / _enough).clamp(0.0, 1.0),
                      child: Icon(Icons.reply_rounded,
                          size: 22, color: AppColors.neonCyan)),
                Transform.translate(
                    offset: Offset(_pull.value, 0), child: child),
              ]),
        ),
      );
}

/// Back to the newest message, once the chat was scrolled away from it. It
/// counts what came meanwhile; [newest] is the id of the last message.
class ToLatestButton extends StatefulWidget {
  final ScrollController scroll;
  final Object? newest;
  final int count;
  const ToLatestButton(
      {super.key,
      required this.scroll,
      required this.newest,
      required this.count});

  @override
  State<ToLatestButton> createState() => _ToLatestButtonState();
}

class _ToLatestButtonState extends State<ToLatestButton> {
  bool _far = false;
  int _seen = 0; // how many messages there were when the end was last seen

  @override
  void initState() {
    super.initState();
    _seen = widget.count;
    widget.scroll.addListener(_moved);
  }

  @override
  void didUpdateWidget(ToLatestButton old) {
    super.didUpdateWidget(old);
    // Older messages were added at the other end: they are not news.
    if (!_far) {
      _seen = widget.count;
    } else if (old.newest == widget.newest) {
      _seen += widget.count - old.count;
    }
  }

  void _moved() {
    if (!widget.scroll.hasClients) return;
    final far = widget.scroll.offset > 480;
    if (far == _far) return;
    setState(() {
      _far = far;
      _seen = widget.count;
    });
  }

  @override
  void dispose() {
    widget.scroll.removeListener(_moved);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final news = _far ? (widget.count - _seen).clamp(0, 99) : 0;
    return Positioned(
      right: AppSpacing.x4,
      bottom: AppSpacing.x3,
      child: IgnorePointer(
        ignoring: !_far,
        child: AnimatedOpacity(
          opacity: _far ? 1 : 0,
          duration: const Duration(milliseconds: 160),
          child: Badge(
            isLabelVisible: news > 0,
            backgroundColor: AppColors.accentStart,
            textColor: Colors.white,
            label: Text('$news'),
            child: Material(
              color: AppColors.bgElevated,
              shape: const CircleBorder(),
              elevation: 3,
              child: IconButton(
                  key: const ValueKey('to-latest'),
                  tooltip: tr('Сүүлийн мессеж рүү'),
                  onPressed: () => widget.scroll.jumpTo(0),
                  icon: Icon(Icons.keyboard_arrow_down_rounded,
                      size: 26, color: AppColors.textPrimary)),
            ),
          ),
        ),
      ),
    );
  }
}

/// The day above its messages: small quiet words, no ground behind them.
class ChatDay extends StatelessWidget {
  final String label;
  const ChatDay({super.key, required this.label});

  @override
  Widget build(BuildContext context) => Text(label,
      style: AppTextStyles.labelSm.copyWith(color: AppColors.textTertiary));
}

/// Who the chat is with: above its very first message, and alone in the
/// middle while there is none.
class ChatStart extends StatelessWidget {
  final Widget avatar;
  final String name, action;
  final VoidCallback onAction;
  const ChatStart(
      {super.key,
      required this.avatar,
      required this.name,
      required this.action,
      required this.onAction});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.x4),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          avatar,
          const SizedBox(height: AppSpacing.x3),
          Text(name, style: AppTextStyles.h2, textAlign: TextAlign.center),
          const SizedBox(height: AppSpacing.x2),
          TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                  backgroundColor: AppColors.quiet,
                  foregroundColor: AppColors.textPrimary,
                  textStyle: AppTextStyles.labelSm,
                  minimumSize: const Size(0, 36),
                  padding:
                      const EdgeInsets.symmetric(horizontal: AppSpacing.x4)),
              child: Text(action)),
        ]),
      );
}
