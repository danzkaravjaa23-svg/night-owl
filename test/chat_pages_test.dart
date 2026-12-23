import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/dm/services/chat_pages.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_emoji_panel.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_message_parts.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_search.dart';

final _start = DateTime.utc(2026, 12, 1);
ChatRow _row(int n) => {
      'id': '$n',
      'body': 'message $n',
      'sender_id': n.isEven ? 'me' : 'you',
      'created_at': _start.add(Duration(minutes: n)).toIso8601String(),
    };

/// The rows [from] to [to], newest first, as the server gives them.
List<ChatRow> _server(int from, int to) =>
    [for (var n = to; n >= from; n--) _row(n)];

List<String> _ids(ChatPages pages) =>
    [for (final row in pages.rows) row['id'] as String];
List<String> _span(int from, int to) => [for (var n = from; n <= to; n++) '$n'];

void main() {
  test('only emoji are drawn large', () {
    for (final s in ['😂', '❤️❤️', '👍🏽', '🇲🇳', '👨‍👩‍👧', ' 🔥 🔥 ']) {
      expect(isEmojiOnly(s), isTrue, reason: s);
    }
    for (final s in [
      '??',
      '_!_',
      '...',
      'за 👍',
      '123',
      '',
      ':)',
      '😂😂😂😂😂😂😂😂😂'
    ]) {
      expect(isEmojiOnly(s), isFalse, reason: s);
    }
  });

  const size = ChatPages.size;

  test('a short chat is whole at once, and a message taken back leaves it', () {
    final pages = ChatPages()..live(_server(1, 5));
    expect(_ids(pages), _span(1, 5));
    expect(pages.complete, isTrue);
    pages.live([..._server(2, 5)]); // the first one was unsent
    expect(_ids(pages), _span(2, 5));
    pages.live(const []);
    expect(_ids(pages), isEmpty);
  });

  test('older pages stay while new messages come', () {
    final pages = ChatPages()..live(_server(201, 200 + size));
    expect(pages.complete, isFalse);
    pages.older(_server(201 - size, 200));
    expect(_ids(pages), _span(201 - size, 200 + size));
    // Three more: the channel's window moves, nothing is lost.
    pages.live(_server(204, 203 + size));
    expect(_ids(pages), _span(201 - size, 203 + size));
    // One inside the window is taken back: the channel fills up from behind.
    pages.live([
      for (final r in _server(203, 203 + size))
        if (r['id'] != '220') r
    ]);
    expect(_ids(pages), isNot(contains('220')));
    expect(_ids(pages), containsAll(['201', '202', '203', '219', '221']));
    pages.older(_server(135, 200 - size));
    expect(pages.complete, isTrue);
    expect(_ids(pages).first, '135');
  });

  test('what was seen before is kept only when nothing is missing between', () {
    final seen = _server(150, 200).reversed.toList();
    final near = ChatPages(seen)..live(_server(190, 189 + size));
    expect(_ids(near), _span(150, 189 + size));
    final far = ChatPages(seen)..live(_server(900, 899 + size));
    expect(_ids(far), _span(900, 899 + size));
    expect(far.complete, isFalse, reason: 'the hole is read again');
    // The whole chat is shorter than what was kept: it was emptied since.
    final emptied = ChatPages(seen)..live(_server(199, 201));
    expect(_ids(emptied), _span(199, 201));
  });

  testWidgets('a row far up is brought to the middle of the screen',
      (tester) async {
    final scroll = ScrollController();
    final keys = {for (var n = 0; n < 400; n++) n: GlobalKey()};
    await tester.pumpWidget(MaterialApp(
        home: ListView.builder(
            controller: scroll,
            reverse: true,
            itemCount: 400,
            itemBuilder: (_, ago) => SizedBox(
                key: keys[ago],
                height: 40 + ago % 7 * 20,
                child: Text('$ago')))));
    for (final ago in [390, 3, 200]) {
      bool? shown;
      showChatRow(scroll,
              ago: ago,
              count: 400,
              contextOf: () => keys[ago]!.currentContext,
              isOlder: () => [for (var n = ago; n < 400; n++) n]
                  .every((n) => keys[n]!.currentContext == null))
          .then((v) => shown = v);
      await tester.pumpAndSettle();
      expect(shown, isTrue);
      expect(tester.getRect(find.text('$ago')).center.dy,
          inInclusiveRange(20, 580));
    }
  });

  testWidgets('words are looked for as they are, and the row comes back',
      (tester) async {
    expect(likeWords(r' 50%_a\ '), r'%50\%\_a\\%');
    final asked = <String>[];
    ChatRow? chosen;
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => TextButton(
                onPressed: () async => chosen = await showChatSearch(context,
                    nameOf: (row) => row['sender_id'] == 'me' ? 'Та' : 'bold',
                    search: (words) async {
                      asked.add(words);
                      return words == 'none' ? [] : [_row(7), _row(8)];
                    }),
                child: const Text('open')))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'mes');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(find.byType(TextField), 'Message');
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    expect(asked, ['Message'], reason: 'half a word is not asked for');
    expect(find.text('bold'), findsOneWidget);
    expect(find.text('Та'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('found-8')));
    await tester.pumpAndSettle();
    expect(chosen?['id'], '8');
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'none');
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    expect(find.text('Илэрц олдсонгүй'), findsOneWidget);
  });

  testWidgets('the way back to the newest counts what came meanwhile',
      (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    Future<void> show(int count, int newest) =>
        tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: Stack(children: [
          ListView.builder(
              controller: scroll,
              reverse: true,
              itemCount: count,
              itemBuilder: (_, i) => const SizedBox(height: 60)),
          ToLatestButton(scroll: scroll, newest: newest, count: count),
        ]))));
    await show(60, 60);
    scroll.jumpTo(1200);
    await tester.pumpAndSettle();
    await show(120, 60); // older ones were loaded
    expect(find.text('60'), findsNothing);
    await show(122, 62); // two new ones
    await tester.pumpAndSettle();
    expect(find.text('2'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('to-latest')));
    await tester.pumpAndSettle();
    expect(scroll.offset, 0);
    await show(123, 63);
    expect(find.text('1'), findsNothing);
  });
}
