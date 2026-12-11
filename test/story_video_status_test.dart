import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/feed/widgets/story_video_status.dart';

void main() {
  const poster = ColoredBox(key: ValueKey('poster'), color: Colors.teal);

  Future<void> show(WidgetTester tester, Widget status) =>
      tester.pumpWidget(MaterialApp(
          home:
              Center(child: SizedBox(width: 300, height: 500, child: status))));

  testWidgets('a loading video shows its still picture, not a black screen',
      (tester) async {
    await show(tester, const StoryVideoStatus(background: poster));
    expect(find.byKey(const ValueKey('poster')), findsOneWidget);
    // The picture fills the video's place and loading is still announced.
    expect(tester.getSize(find.byKey(const ValueKey('poster'))),
        const Size(300, 500));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.bySemanticsLabel('Видео ачаалж байна'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed video shows the notice, never the picture',
      (tester) async {
    var retried = 0;
    await show(
        tester,
        StoryVideoStatus(
            failed: true, background: poster, onRetry: () => retried++));
    expect(find.byKey(const ValueKey('poster')), findsNothing);
    expect(find.text('Видео ачаалж чадсангүй'), findsOneWidget);
    await tester.tap(find.text('Дахин оролдох'));
    expect(retried, 1);
  });

  testWidgets('without a picture the loading screen is as before',
      (tester) async {
    await show(tester, const StoryVideoStatus());
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(Stack), findsNothing);
  });
}
