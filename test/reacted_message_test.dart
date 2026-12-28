import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_message_parts.dart';

/// Stands in for a voice message: thrown away, it would stop playing.
class _Playing extends StatefulWidget {
  const _Playing();
  @override
  State<_Playing> createState() => _PlayingState();
}

class _PlayingState extends State<_Playing> {
  @override
  Widget build(BuildContext context) =>
      const SizedBox(key: ValueKey('message'), width: 200, height: 60);
}

void main() {
  Future<void> show(WidgetTester tester, List<String> given,
          {double scale = 1}) =>
      tester.pumpWidget(MaterialApp(
          home: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: Align(
                  alignment: Alignment.topLeft,
                  child: ReactedMessage(
                      id: 'm',
                      message: const _Playing(),
                      given: given,
                      isMe: false)))));

  testWidgets('a message stays the same one when reactions come and go',
      (tester) async {
    await show(tester, const []);
    final playing = tester.state(find.byType(_Playing));
    final plain = tester.getSize(find.byType(ReactedMessage));
    for (final given in [
      ['❤️'],
      ['❤️', '😂'],
      <String>[]
    ]) {
      await show(tester, given);
      expect(tester.state(find.byType(_Playing)), same(playing));
      expect(find.byKey(const ValueKey('reactions-m')),
          given.isEmpty ? findsNothing : findsOneWidget);
    }
    expect(tester.getSize(find.byType(ReactedMessage)), plain);
  });

  testWidgets('large text: the reaction leaves the words free', (tester) async {
    for (final scale in [1.0, 1.5, 2.0]) {
      await show(tester, ['❤️'], scale: scale);
      final over = tester.getRect(find.byKey(const ValueKey('message'))).bottom -
          tester.getRect(find.byKey(const ValueKey('reactions-m'))).top;
      // The words end 10 above the edge of their bubble.
      expect(over, inInclusiveRange(1, 10), reason: 'text ${scale}x');
    }
  });
}
