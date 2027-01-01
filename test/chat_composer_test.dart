import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/widgets/tab_swipe.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_composer.dart';

void main() {
  group('after a message was sent', () {
    String left(String now, String sent) {
      final field = TextEditingController(text: now);
      clearSentText(field, sent);
      final text = field.text;
      field.dispose();
      return text;
    }

    test(
        'the field is empty again', () => expect(left(' hello ', 'hello'), ''));
    test('what was typed meanwhile stays, without the sent words',
        () => expect(left('hello\nand more', 'hello'), 'and more'));
    test('a text that was changed is left alone', () {
      expect(left('help', 'hello'), 'help');
      expect(left('so hello', 'hello'), 'so hello');
    });
  });

  test('an emoji goes where the cursor is, in place of what is selected', () {
    final field = TextEditingController(text: 'good night');
    addTearDown(field.dispose);
    writeEmoji(field, '🌙'); // never touched: at the end
    expect(field.text, 'good night🌙');
    field.selection = const TextSelection.collapsed(offset: 4);
    writeEmoji(field, '🔥');
    writeEmoji(field, '✨');
    expect(field.text, 'good🔥✨ night🌙');
    field.selection = const TextSelection(baseOffset: 4, extentOffset: 0);
    writeEmoji(field, '🦉');
    expect(field.text, '🦉🔥✨ night🌙');
    expect(field.selection, const TextSelection.collapsed(offset: 2));
  });

  test('return starts a new line on a phone', () {
    expect(chatReturnKey, TextInputAction.newline);
    expect(chatComposerMaxLines, greaterThan(3));
  });

  testWidgets('pulling sideways goes to the next and the previous tab',
      (tester) async {
    var tab = 0;
    await tester.pumpWidget(MaterialApp(
        home: StatefulBuilder(
            builder: (context, setState) => TabSwipe(
                index: tab,
                count: 3,
                onChanged: (next) => setState(() => tab = next),
                child: ListView(children: [
                  for (var i = 0; i < 40; i++)
                    SizedBox(height: 60, child: Text('row $i'))
                ])))));
    final page = find.byType(ListView);
    Future<void> pull(Offset by) async {
      await tester.timedDrag(page, by, const Duration(milliseconds: 800));
      await tester.pumpAndSettle();
    }

    await pull(const Offset(200, 0));
    expect(tab, 0, reason: 'there is nothing before the first tab');
    await pull(const Offset(-200, 0));
    expect(tab, 1);
    await pull(const Offset(-40, 0));
    expect(tab, 1, reason: 'too short');
    await tester.fling(page, const Offset(-60, 0), 900);
    await tester.pumpAndSettle();
    expect(tab, 2);
    await pull(const Offset(-200, 0));
    expect(tab, 2, reason: 'there is nothing after the last tab');
    await pull(const Offset(200, 10));
    expect(tab, 1);
    // Up and down still scrolls.
    expect(find.text('row 0'), findsOneWidget);
    await pull(const Offset(0, -400));
    expect(tab, 1);
    expect(find.text('row 0'), findsNothing);
  });
}
