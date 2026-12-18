import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/widgets/pinch_zoom.dart';

/// A stand-in for a playing video: its state must survive the lift.
class _Counter extends StatefulWidget {
  const _Counter();
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  static int built = 0;
  final int id = ++built;
  @override
  Widget build(BuildContext context) => ColoredBox(
      color: Colors.teal,
      child: Center(child: Text('picture $id', key: const Key('picture'))));
}

void main() {
  late int taps, doubleTaps;
  final scroll = ScrollController();

  Future<void> open(WidgetTester tester, {bool carousel = false}) async {
    taps = doubleTaps = 0;
    _CounterState.built = 0;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Widget media = const SizedBox(
        height: 300, width: 400, child: PinchZoom(child: _Counter()));
    if (carousel) {
      media = SizedBox(
          height: 300,
          child: PageView(children: [
            const PinchZoom(child: _Counter()),
            Container(color: Colors.red, child: const Text('second page')),
          ]));
    }
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ListView(controller: scroll, children: [
      const SizedBox(height: 100, child: Text('header')),
      GestureDetector(
          onTap: () => taps++, onDoubleTap: () => doubleTaps++, child: media),
      const SizedBox(height: 1200, child: Text('rest of the feed')),
    ]))));
    await tester.pump();
  }

  Rect picture(WidgetTester tester) => tester.getRect(find.byType(_Counter));

  testWidgets('two fingers pull the picture larger and it goes back',
      (tester) async {
    await open(tester);
    final home = picture(tester);
    expect(home, const Rect.fromLTWH(0, 100, 400, 300));

    final first = await tester.startGesture(const Offset(150, 250), pointer: 1);
    final second =
        await tester.startGesture(const Offset(250, 250), pointer: 2);
    await tester.pump();
    await first.moveBy(const Offset(-50, 0));
    await second.moveBy(const Offset(50, 0));
    await tester.pump();

    // Twice the span between the fingers: twice the size, around the point
    // they held, and the page under it has not moved.
    final lifted = picture(tester);
    expect(lifted.width, closeTo(800, .5));
    expect(lifted.height, closeTo(600, .5));
    expect(lifted.center.dx, closeTo(200, .5));
    expect(scroll.offset, 0);
    // The same element, not a second one.
    expect(find.text('picture 1'), findsOneWidget);
    expect(_CounterState.built, 1);
    // Its room in the page is kept.
    expect(tester.getTopLeft(find.text('rest of the feed')).dy, 400);

    // The picture follows the fingers.
    await first.moveBy(const Offset(0, 40));
    await second.moveBy(const Offset(0, 40));
    await tester.pump();
    expect(picture(tester).top, closeTo(lifted.top + 40, .5));

    await first.up();
    await second.up();
    await tester.pumpAndSettle();
    expect(picture(tester), home);
    expect(find.text('picture 1'), findsOneWidget);
    expect(_CounterState.built, 1);
    expect(taps, 0);
    expect(doubleTaps, 0);
  });

  testWidgets('the picture is never pulled past four times its size',
      (tester) async {
    await open(tester);
    final first = await tester.startGesture(const Offset(190, 250), pointer: 1);
    final second =
        await tester.startGesture(const Offset(210, 250), pointer: 2);
    await first.moveBy(const Offset(-150, 0));
    await second.moveBy(const Offset(150, 0));
    await tester.pump();
    expect(picture(tester).width, closeTo(1600, .5));
    // Fingers that come together do not make it smaller than it is.
    await first.moveBy(const Offset(155, 0));
    await second.moveBy(const Offset(-155, 0));
    await tester.pump();
    expect(picture(tester).width, closeTo(400, .5));
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
  });

  testWidgets('one finger still scrolls, taps and double taps', (tester) async {
    await open(tester);
    await tester.drag(find.byType(_Counter), const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(40));
    scroll.jumpTo(0);
    await tester.pump();

    await tester.tap(find.byType(_Counter));
    await tester.pump(const Duration(milliseconds: 400));
    expect(taps, 1);

    await tester.tap(find.byType(_Counter));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.byType(_Counter));
    await tester.pump(const Duration(milliseconds: 400));
    expect(doubleTaps, 1);
    expect(_CounterState.built, 1);
  });

  testWidgets('a second finger during a scroll does not start a pinch',
      (tester) async {
    await open(tester);
    final first = await tester.startGesture(const Offset(150, 250), pointer: 1);
    await first.moveBy(const Offset(0, -30));
    await first.moveBy(const Offset(0, -30));
    await tester.pump();
    final scrolled = scroll.offset;
    expect(scrolled, greaterThan(0));
    final second =
        await tester.startGesture(const Offset(250, 250), pointer: 2);
    await second.moveBy(const Offset(60, 0));
    await tester.pump();
    expect(picture(tester).width, 400);
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
  });

  testWidgets('a carousel still swipes with one finger and zooms with two',
      (tester) async {
    await open(tester, carousel: true);
    final first = await tester.startGesture(const Offset(150, 250), pointer: 1);
    final second =
        await tester.startGesture(const Offset(250, 250), pointer: 2);
    await first.moveBy(const Offset(-50, 0));
    await second.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(picture(tester).width, closeTo(800, .5));
    expect(find.text('second page'), findsNothing);
    await first.up();
    await second.up();
    await tester.pumpAndSettle();
    expect(picture(tester).width, 400);

    await tester.drag(find.byType(_Counter), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(find.text('second page'), findsOneWidget);
  });

  testWidgets('a picture that leaves the page while lifted takes its copy',
      (tester) async {
    await open(tester);
    final first = await tester.startGesture(const Offset(150, 250), pointer: 1);
    final second =
        await tester.startGesture(const Offset(250, 250), pointer: 2);
    await first.moveBy(const Offset(-50, 0));
    await second.moveBy(const Offset(50, 0));
    // (Past the short wait of the double tap under the picture.)
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(_Counter), findsOneWidget);
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pump();
    expect(find.byType(_Counter), findsNothing);
    expect(tester.takeException(), isNull);
    await first.up();
    await second.up();
    await tester.pump();
  });
}
