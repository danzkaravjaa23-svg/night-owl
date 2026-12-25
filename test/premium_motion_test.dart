import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/widgets/app_motion.dart';
import 'package:night_owl_ub/core/widgets/navigation_spotlight.dart';
import 'package:night_owl_ub/core/widgets/theme_reveal.dart';

Widget fixture(Widget child, {bool reduced = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduced),
        child: Scaffold(body: Center(child: child)),
      ),
    );

void main() {
  testWidgets('an unused theme reveal can be removed safely', (tester) async {
    await tester.pumpWidget(
        fixture(const ThemeReveal(child: SizedBox(width: 100, height: 100))));
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion immediately stops a moving navigation light',
      (tester) async {
    Widget light(int index) => SizedBox(
        width: 366,
        height: 72,
        child: NavigationSpotlight(selectedIndex: index));
    await tester.pumpWidget(fixture(light(0)));
    await tester.pumpAndSettle();
    await tester.pumpWidget(fixture(light(4)));
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pumpWidget(fixture(light(4), reduced: true));
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reduced motion reveals content immediately and keeps it usable',
      (tester) async {
    var taps = 0;
    await tester.pumpWidget(fixture(
        AppEntrance(
            index: 3,
            child: ElevatedButton(
                onPressed: () => taps++, child: const Text('Нээх'))),
        reduced: true));
    await tester.tap(find.text('Нээх'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
  });
}
