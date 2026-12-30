import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/features/dm/services/gif_search.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_emoji_panel.dart';
import 'package:night_owl_ub/features/dm/widgets/gif_picker.dart';
import 'package:night_owl_ub/features/dm/widgets/message_text.dart';

Map<String, dynamic> _found(String id) => {
      'id': id,
      'images': {
        'fixed_width': {'width': '200', 'height': '113'}
      }
    };

void main() {
  test('a GIF is written as a link, read back, and named in lists', () {
    const gif = (id: 'abcDEF123', width: 200, height: 113);
    final body = gifBody(gif);
    expect(body, 'GIF: https://giphy.com/gifs/abcDEF123#200x113');
    expect(gifIn(body), gif);
    expect(shownBody(body), 'GIF');
    expect(messageWords({'body': body}), '');
    for (final other in [
      'GIF',
      'look $body',
      'GIF: https://evil.mn/gifs/abcDEF123#200x113',
      'GIF: https://giphy.com/gifs/abc/../../x#200x113',
      'GIF: https://giphy.com/gifs/abcDEF123#0x113',
    ]) {
      expect(gifIn(other), isNull, reason: other);
    }
  });

  Future<void> pump(WidgetTester tester, List<String> sent, {String? key}) =>
      tester.pumpWidget(ProviderScope(
          overrides: [gifKeyProvider.overrideWith((_) async => key)],
          child: MaterialApp(
              theme: AppTheme.dark,
              home: Scaffold(
                  body:
                      ChatEmojiPanel(onEmoji: (_) {}, onSticker: sent.add)))));

  testWidgets('without a key there is no GIF search', (tester) async {
    await pump(tester, []);
    await tester.pumpAndSettle();
    expect(find.text('Sticker'), findsOneWidget);
    expect(find.text('GIF'), findsNothing);
  });

  testWidgets('what is popular first, then what was typed; a tap sends it',
      (tester) async {
    final asked = <Uri>[], sent = <String>[];
    var broken = false;
    final client = MockClient((request) async {
      asked.add(request.url);
      if (broken) return http.Response('', 429);
      final words = request.url.queryParameters['q'];
      return http.Response(
          jsonEncode({
            'data': [
              if (request.url.queryParameters['offset'] == '0')
                _found(words == null ? 'popular1' : 'typed1'),
              {'id': 'nosize'},
            ]
          }),
          200);
    });
    await http.runWithClient(() async {
      await pump(tester, sent, key: 'k' * 32);
      await tester.pump();
      await tester.tap(find.text('GIF'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(asked.first.path, '/v1/gifs/trending');
      expect(asked.first.queryParameters['rating'], 'pg-13');
      expect(find.text('Powered by GIPHY'), findsOneWidget);
      expect(find.bySemanticsLabel('GIF илгээх'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'da');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(find.byType(TextField), 'dance');
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump();
      final searches = asked.where((u) => u.path == '/v1/gifs/search');
      expect(searches.map((u) => u.queryParameters['q']).toSet(), {'dance'});

      await tester.tap(find.bySemanticsLabel('GIF илгээх'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(sent, ['GIF: https://giphy.com/gifs/typed1#200x113']);

      // GIPHY says no: it is said, and can be tried again.
      broken = true;
      await tester.tap(find.text('GIF'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Ачаалж чадсангүй'), findsOneWidget);
      broken = false;
      await tester.tap(find.text('Дахин оролдох'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.bySemanticsLabel('GIF илгээх'), findsOneWidget);
    }, () => client);
  });

  testWidgets('a false size cannot make a message endless', (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: Center(
            child: GifMessage((id: 'abcDEF123', width: 1, height: 9999)))));
    expect(tester.getSize(find.byType(GifMessage)), const Size(200, 320));
  });
}
