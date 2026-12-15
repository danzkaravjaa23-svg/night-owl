import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';

/// How tall a chat's text field grows before it scrolls inside itself, so a
/// long message can be read while it is being written.
const int chatComposerMaxLines = 6;

/// On a phone the return key starts a new line and only the send button
/// sends. With a computer's keyboard (the web app) Enter still sends.
const TextInputAction chatReturnKey =
    kIsWeb ? TextInputAction.send : TextInputAction.newline;

/// Takes the text that was just sent out of [controller]. The field stays
/// open (and the keyboard up) while a message is on its way, so what was
/// typed after it is the beginning of the next message and is kept. Text
/// that was changed in the meantime is left alone.
void clearSentText(TextEditingController controller, String sent) {
  final now = controller.text;
  if (now.trim() == sent) {
    controller.clear();
    return;
  }
  final start = now.indexOf(sent);
  if (start < 0 || now.substring(0, start).trim().isNotEmpty) return;
  final rest = now.substring(start + sent.length).trimLeft();
  controller.value = TextEditingValue(
      text: rest, selection: TextSelection.collapsed(offset: rest.length));
}
