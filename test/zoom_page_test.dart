import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:night_owl_ub/core/router/zoom_page.dart';

/// A post grows out of the tile it was tapped on and shrinks back into it.
void main() {
  late GoRouter router;
  setUp(() => router = GoRouter(routes: [
        GoRoute(
            path: '/',
            builder: (_, __) => Align(
                alignment: Alignment.bottomRight,
                child: SizedBox(
                    width: 120,
                    height: 160,
                    child: Builder(
                        builder: (tile) => GestureDetector(
                            onTap: () =>
                                openPostFrom(tile, '1', photo: 'photo'),
                            onLongPress: () => openPostFrom(tile, '1'),
                            child: const ColoredBox(color: Colors.red)))))),
        GoRoute(
            path: '/post/:id',
            pageBuilder: (_, state) => switch (state.extra) {
                  final ZoomFrom from => ZoomPage(
                      key: state.pageKey,
                      from: from,
                      photoTop: 100,
                      child: const Scaffold(body: Text('post'))),
                  _ => const MaterialPage<void>(child: Scaffold(body: Text('plain'))),
                }),
      ]));

  final page = find.byType(Scaffold);

  testWidgets('from the tile to the whole screen and back', (tester) async {
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.tap(find.byType(GestureDetector));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1));
    // The page's photo, 100 below its top, lies on the tile (680, 440).
    final small = tester.getRect(page);
    expect(small.left, closeTo(680, 8));
    expect(small.width, closeTo(120, 8));
    expect(small.top + 100 * small.width / 800, closeTo(440, 8));
    await tester.pumpAndSettle();
    expect(tester.getRect(page), const Rect.fromLTWH(0, 0, 800, 600));

    router.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 255));
    expect(tester.getRect(page).width, lessThan(200));
    await tester.pumpAndSettle();
    expect(page, findsNothing);
  });

  testWidgets('a swipe from the left edge drags it aside and closes it',
      (tester) async {
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.tap(find.byType(GestureDetector));
    await tester.pumpAndSettle();
    final finger = await tester.startGesture(const Offset(5, 300));
    await finger.moveBy(const Offset(300, 0));
    await finger.moveBy(const Offset(200, 0));
    await tester.pump();
    expect(tester.getRect(page).width, 800, reason: 'no zoom under a finger');
    expect(tester.getRect(page).left, greaterThan(200));
    await finger.up();
    await tester.pumpAndSettle();
    expect(page, findsNothing);
  });

  testWidgets('without a photo it opens as other pages do', (tester) async {
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.longPress(find.byType(GestureDetector));
    await tester.pumpAndSettle();
    expect(find.text('plain'), findsOneWidget);
  });
}
