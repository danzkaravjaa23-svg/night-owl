import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/features/feed/widgets/quick_emoji.dart';
import 'package:night_owl_ub/features/map/widgets/venue_information_sheet.dart';
import 'package:night_owl_ub/features/notifications/screens/notifications_screen.dart';

// What the audit against five social apps (2026-12-23) changed.
void main() {
  Map<String, dynamic> row(String type, String actor,
          {String? post, bool read = true}) =>
      {'type': type, 'actor_id': actor, 'post_id': post, 'is_read': read};

  test('likes of one post and calls of one person become one notice', () {
    final rows = [
      row('like', 'a', post: '1'),
      row('call', 'b'),
      row('like', 'c', post: '1', read: false),
      row('like', 'c', post: '1'), // took it back and liked again
      row('comment', 'a', post: '1'),
      row('call', 'b'),
      row('call', 'b'),
      row('call', 'd'),
      row('like', 'a', post: '2'),
    ];
    final shown = together([for (final (i, r) in rows.indexed) (i, r)]);
    expect([for (final (i, n) in shown) (i, n['others'])],
        [(0, 1), (1, 2), (4, null), (7, null), (8, null)]);
    // One of them is new: so is the row.
    expect(shown.first.$2['is_read'], isFalse);
    expect(shown[1].$2['is_read'], isTrue);
  });

  test('opening hours of the map are said in words', () {
    expect(openHoursInWords('Mo-Su 11:00-00:00'), 'Өдөр бүр 11:00–00:00');
    expect(openHoursInWords('24/7'), 'Өдөр бүр, 24 цаг');
    expect(openHoursInWords('Mo-Fr 10:00-22:00; Sa,Su 12:00-02:00; PH off'),
        'Да–Ба 10:00–22:00\nБя,Ня 12:00–02:00\nБаярын өдөр амарна');
    expect(openHoursInWords('sunset-sunrise'), 'sunset–sunrise');
  });

  testWidgets('an emoji goes behind the words of a comment', (tester) async {
    final words = TextEditingController(text: 'Гоё ');
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: QuickEmoji(controller: words))));
    await tester.tap(find.text('🔥'));
    await tester.tap(find.text('🍻'));
    expect(words.text, 'Гоё 🔥🍻');
    expect(words.selection.baseOffset, words.text.length);
  });

  for (final theme in [AppTheme.light, AppTheme.dark]) {
    testWidgets('the label of a filled field stands inside it', (tester) async {
      await tester.pumpWidget(MaterialApp(
          theme: theme,
          home: Scaffold(
              body: Center(
                  child: TextField(
                      controller: TextEditingController(text: 'Sugar'),
                      decoration:
                          const InputDecoration(labelText: 'Газрын нэр'))))));
      await tester.tap(find.byType(TextField));
      await tester.pumpAndSettle();
      final field = tester.getRect(find.byType(InputDecorator));
      final label = tester.getRect(find.text('Газрын нэр'));
      expect(label.top, greaterThanOrEqualTo(field.top + 4));
      expect(label.bottom,
          lessThan(tester.getRect(find.byType(EditableText)).top + 4));
      expect(tester.takeException(), isNull);
    });
  }
}
