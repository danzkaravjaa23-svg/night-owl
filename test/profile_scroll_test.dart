import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/profile/widgets/profile_header.dart';

/// The name of a person stays on top once their cover has gone by.
void main() {
  testWidgets('the name comes with the scroll and goes with it',
      (tester) async {
    var back = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ProfileScroll(
                name: 'owl',
                onBack: () => back++,
                child: ListView(children: const [SizedBox(height: 3000)])))));
    expect(find.text('owl'), findsNothing);

    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('owl'), findsOneWidget);
    await tester.tap(find.byTooltip('Буцах'));
    expect(back, 1);

    await tester.drag(find.byType(ListView), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(find.text('owl'), findsNothing);
  });

  testWidgets('the name goes when a tab with less in it takes the page back up',
      (tester) async {
    final height = ValueNotifier(3000.0);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ProfileScroll(
                name: 'owl',
                child: ValueListenableBuilder(
                    valueListenable: height,
                    builder: (_, height, __) =>
                        ListView(children: [SizedBox(height: height)]))))));
    await tester.drag(find.byType(ListView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('owl'), findsOneWidget);
    height.value = 300;
    await tester.pumpAndSettle();
    expect(find.text('owl'), findsNothing);
  });

  testWidgets('the clock is light on the dark cover while the person loads',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
        home: AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle.dark,
            child: Scaffold(body: ProfileSkeleton()))));
    expect(SystemChrome.latestStyle?.statusBarIconBrightness, Brightness.light);
    await tester.pumpWidget(const SizedBox());
  });
}
