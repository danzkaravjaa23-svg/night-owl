import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';

import '../../../core/services/screen_cache.dart';

/// How tall a chat's text field grows before it scrolls inside itself, so a
/// long message can be read while it is being written.
const int chatComposerMaxLines = 6;

/// On a phone the return key starts a new line and only the send button
/// sends. With a computer's keyboard (the web app) Enter still sends.
const TextInputAction chatReturnKey =
    kIsWeb ? TextInputAction.send : TextInputAction.newline;

/// What was typed in a chat and not sent, for the next time the chat is
/// opened. In memory only, like the messages of a chat opened before.
final _drafts = ScreenCache<String>(capacity: 20);

String? chatDraft(String? chat) => _drafts.get(chat);

/// Keeps what is in the field of [chat] as it is left; nothing when empty.
void keepChatDraft(String? chat, String text) =>
    text.trim().isEmpty ? _drafts.remove(chat) : _drafts.put(chat, text);

/// [text] arrived after [chat] was left: it does not wait there any more.
void dropSentDraft(String? chat, String text) {
  if (_drafts.get(chat)?.trim() == text) _drafts.remove(chat);
}

/// Writes [emoji] at the cursor of [controller], in place of what is selected.
/// A field that was never touched has no cursor: then at the end.
void writeEmoji(TextEditingController controller, String emoji) {
  final text = controller.text;
  final at = controller.selection.isValid
      ? controller.selection
      : TextSelection.collapsed(offset: text.length);
  controller.value = TextEditingValue(
      text: at.textBefore(text) + emoji + at.textAfter(text),
      selection: TextSelection.collapsed(offset: at.start + emoji.length));
}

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
