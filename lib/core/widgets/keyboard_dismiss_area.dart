import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// True while a text field holds the focus, which is what keeps the keyboard
/// on screen.
bool textFieldHasFocus() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  return context.widget is EditableText ||
      context.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// Puts the keyboard away: the text field that holds the focus gives it up,
/// and the phone is told to hide the keyboard even if nothing in Flutter
/// thinks it is open. Safe to call at any time.
void closeKeyboard() {
  final focused = FocusManager.instance.primaryFocus;
  if (focused != null && focused is! FocusScopeNode && textFieldHasFocus()) {
    focused.unfocus();
  }
  SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
}

/// The messages of a chat. Pulling them down, or tapping between them, puts
/// the keyboard away so the conversation under it can be read (testers:
/// "when I pull down, the typing part stays and I can't see the chat").
///
/// The pull is read from the raw touch, not from the list's scrolling, so it
/// also works in a chat too short to scroll. Dragging up, toward the newest
/// messages, keeps the keyboard.
class KeyboardDismissArea extends StatefulWidget {
  final Widget child;

  /// Called together with the keyboard closing, to close what else stands in
  /// the keyboard's place (the emoji panel).
  final VoidCallback? onDismiss;

  const KeyboardDismissArea({super.key, required this.child, this.onDismiss});

  /// How far down a finger travels before it counts as a pull.
  static const pullDistance = 28.0;

  @override
  State<KeyboardDismissArea> createState() => _KeyboardDismissAreaState();
}

class _KeyboardDismissAreaState extends State<KeyboardDismissArea> {
  int? _pointer;
  Offset _start = Offset.zero;

  void _dismiss() {
    closeKeyboard();
    widget.onDismiss?.call();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _dismiss,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            if (_pointer != null) return; // a second finger is not a pull
            _pointer = event.pointer;
            _start = event.position;
          },
          onPointerMove: (event) {
            if (event.pointer != _pointer) return;
            final moved = event.position - _start;
            if (moved.dy < KeyboardDismissArea.pullDistance ||
                moved.dy < moved.dx.abs()) {
              return;
            }
            _pointer = null; // one pull closes once
            _dismiss();
          },
          onPointerUp: (event) {
            if (event.pointer == _pointer) _pointer = null;
          },
          onPointerCancel: (event) {
            if (event.pointer == _pointer) _pointer = null;
          },
          child: widget.child,
        ),
      );
}
