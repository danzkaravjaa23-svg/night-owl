import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:night_owl_ub/features/feed/screens/feed_viewer_screen.dart';
import 'package:night_owl_ub/models/post.dart';

void main() {
  setUp(() => GoogleFonts.config.allowRuntimeFetching = false);

  // Posts without media keep the test free of network pictures and video.
  final posts = [
    for (var i = 0; i < 3; i++)
      Post(
          id: 'p$i',
          userId: 'u$i',
          caption: 'post $i',
          createdAt: DateTime.utc(2026, 12, 12)),
  ];

  Future<void> open(WidgetTester tester,
      {List<Post>? showing,
      Future<bool> Function(Post, bool)? onLike,
      void Function(Post)? onOpenPost}) async {
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: Center(
                    child: TextButton(
                        onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                                builder: (_) => FeedViewerScreen(
                                    posts: showing ?? posts,
                                    initialIndex: 0,
                                    onOpenPost: onOpenPost ?? (_) {},
                                    onOpenAuthor: (_) {},
                                    onLike: onLike))),
                        child: const Text('feed')))))));
    await tester.tap(find.text('feed'));
    await tester.pumpAndSettle();
    expect(find.text((showing ?? posts).first.caption!), findsOneWidget);
  }

  testWidgets('a swipe to the right in the middle of a post goes back',
      (tester) async {
    await open(tester);
    await tester.fling(find.byKey(const ValueKey('viewer-swipe-back')),
        const Offset(300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('feed'), findsOneWidget);
    expect(find.text('post 0'), findsNothing);
  });

  testWidgets('a short sideways nudge stays; swiping up moves to the next',
      (tester) async {
    await open(tester);
    final viewer = find.byKey(const ValueKey('viewer-swipe-back'));
    await tester.drag(viewer, const Offset(40, 0));
    await tester.pumpAndSettle();
    expect(find.text('post 0'), findsOneWidget, reason: 'not far enough');

    await tester.fling(viewer, const Offset(0, -400), 1500);
    await tester.pumpAndSettle();
    expect(find.text('post 1'), findsOneWidget);
    expect(find.text('feed'), findsNothing);
  });

  testWidgets('one finger moves a zoomed photo, not the pages around it',
      (tester) async {
    await open(tester, showing: [
      for (var i = 0; i < 2; i++)
        Post(
            id: 'photo$i',
            userId: 'u',
            caption: 'photo $i',
            mediaUrl: 'https://fixture.test/$i.jpg',
            createdAt: DateTime.utc(2026, 12, 12))
    ]);
    const middle = Offset(400, 250);
    Future<void> pinch(double from, double to) async {
      final left = await tester.startGesture(middle - Offset(from, 0));
      final right = await tester.startGesture(middle + Offset(from, 0));
      for (var i = 0; i < 10; i++) {
        await left.moveBy(Offset((from - to) / 10, 0));
        await right.moveBy(Offset((to - from) / 10, 0));
      }
      await left.up();
      await right.up();
      await tester.pumpAndSettle();
    }

    double top() => tester
        .getTopLeft(find
            .descendant(
                of: find.byType(InteractiveViewer),
                matching: find.byType(Center))
            .first)
        .dy;
    await pinch(20, 80);
    final before = top();
    expect(before, lessThan(-100), reason: 'zoomed, and it stays so');
    await tester.timedDragFrom(
        middle, const Offset(0, -200), const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(top(), lessThan(before - 100));
    await tester.flingFrom(middle, const Offset(300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('photo 0'), findsOneWidget);

    await pinch(150, 20);
    await tester.flingFrom(middle, const Offset(0, -400), 1500);
    await tester.pumpAndSettle();
    expect(find.text('photo 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('close and sound are 44 px targets with names', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);
    for (final name in ['Хаах', 'Дуу хаах']) {
      expect(tester.getSize(find.bySemanticsLabel(name)), const Size(44, 44));
    }
    // The edge of the target, outside the 40 px circle, still closes.
    final close = tester.getRect(find.bySemanticsLabel('Хаах'));
    await tester.tapAt(close.topLeft + const Offset(1, 22));
    await tester.pumpAndSettle();
    expect(find.text('feed'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a second tap on the heart waits for the first answer',
      (tester) async {
    final asked = <bool>[];
    final answer = Completer<bool>();
    await open(tester, onLike: (_, wasLiked) {
      asked.add(wasLiked);
      return answer.future;
    });
    await tester.tap(find.text('Лайк'));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
    await tester.tap(find.text('1'));
    await tester.pump();
    expect(asked, [false], reason: 'not a like and its undo at once');
    expect(find.text('1'), findsOneWidget);

    answer.complete(true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('1'));
    await tester.pump();
    expect(asked, [false, true]);
    // The big heart of the first like takes itself away after 650 ms.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  });

  testWidgets('a like is still there after the next post and back',
      (tester) async {
    final asked = <bool>[];
    await open(tester, onLike: (_, wasLiked) async {
      asked.add(wasLiked);
      return true;
    });
    final viewer = find.byKey(const ValueKey('viewer-swipe-back'));
    await tester.tap(find.text('Лайк'));
    await tester.pumpAndSettle();
    await tester.fling(viewer, const Offset(0, -400), 1500);
    await tester.pumpAndSettle();
    expect(find.text('post 1'), findsOneWidget);
    await tester.fling(viewer, const Offset(0, 400), 1500);
    await tester.pumpAndSettle();
    expect(find.text('post 0'), findsOneWidget);

    await tester.tap(find.text('1'));
    await tester.pumpAndSettle();
    expect(asked, [false, true], reason: 'the like is taken back');
    expect(find.text('Лайк'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1)); // the big heart
  });

  testWidgets('"Бусад" gives way to the page of the post', (tester) async {
    final opened = <String>[];
    await open(tester, onOpenPost: (post) => opened.add(post.id));
    await tester.tap(find.text('Бусад'));
    await tester.pumpAndSettle();
    expect(opened, ['p0']);
    expect(find.text('feed'), findsOneWidget);
  });

  testWidgets(
      'a carousel swipes between photos; past the first photo it goes back',
      (tester) async {
    final carousel = Post(
        id: 'c',
        userId: 'u',
        caption: 'two photos',
        // Unreachable pictures: the viewer shows its broken-picture tiles.
        mediaUrls: const [
          'https://fixture.test/a.jpg',
          'https://fixture.test/b.jpg'
        ],
        createdAt: DateTime.utc(2026, 12, 12));
    await open(tester, showing: [carousel]);
    final photos = find.byType(PageView).last;
    expect(tester.widget<PageView>(photos).scrollDirection, Axis.horizontal);

    // Left: the next photo, still in the viewer.
    await tester.fling(photos, const Offset(-300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('two photos'), findsOneWidget);
    // Right twice: back to the first photo, then past it, out of the viewer.
    await tester.fling(photos, const Offset(300, 0), 1200);
    await tester.pumpAndSettle();
    expect(find.text('two photos'), findsOneWidget);
    await tester.drag(photos, const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(find.text('feed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
