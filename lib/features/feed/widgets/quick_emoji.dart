import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/l10n/tr.dart';

/// Emoji that go into a comment with one tap, above its box.
class QuickEmoji extends StatelessWidget {
  final TextEditingController controller;
  const QuickEmoji({super.key, required this.controller});

  static const choices = ['😂', '❤️', '🔥', '😍', '👏', '😮', '🙌', '🍻'];

  void _add(String emoji) {
    HapticFeedback.selectionClick();
    final text = '${controller.text}$emoji';
    controller.value = TextEditingValue(
        text: text, selection: TextSelection.collapsed(offset: text.length));
  }

  @override
  Widget build(BuildContext context) => Row(children: [
        for (final emoji in choices)
          Expanded(
              child: Semantics(
                  button: true,
                  label: tr('{0} нэмэх', [emoji]),
                  excludeSemantics: true,
                  child: InkResponse(
                      onTap: () => _add(emoji),
                      radius: 24,
                      child: SizedBox(
                          height: 44,
                          child: Center(
                              child: MediaQuery.withNoTextScaling(
                                  child: Text(emoji,
                                      style:
                                          const TextStyle(fontSize: 24)))))))),
      ]);
}
