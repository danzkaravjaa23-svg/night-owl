import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/features/shell/app_tour.dart';

void main() {
  Future<ProviderContainer> show(WidgetTester tester,
      {double textScale = 1, bool dock = true}) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var under = 0;
    await tester.pumpWidget(ProviderScope(
        overrides: [tourProvider.overrideWith((_) => true)],
        child: MaterialApp(
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!),
            home: Scaffold(
                body: Consumer(
                    builder: (_, ref, __) => Stack(children: [
                          Column(children: [
                            SizedBox(key: TourSpot.stories, height: 90),
                            Align(
                                alignment: Alignment.centerRight,
                                child: SizedBox(
                                    key: TourSpot.reels,
                                    width: 48,
                                    height: 48)),
                            const Spacer(),
                            if (dock)
                              Row(children: [
                                for (final key in [
                                  TourSpot.places,
                                  TourSpot.create,
                                  TourSpot.messages,
                                  TourSpot.profile
                                ])
                                  Expanded(
                                      child: TextButton(
                                          key: key,
                                          onPressed: () => under++,
                                          child: const Text('·'))),
                              ]),
                          ]),
                          if (ref.watch(tourProvider)) const AppTour(),
                        ]))))));
    await tester.pumpAndSettle();
    addTearDown(() => expect(under, 0));
    return ProviderScope.containerOf(tester.element(find.byType(AppTour)));
  }

  final next = find.byKey(const ValueKey('tour-next'));

  for (final scale in [1.0, 1.5]) {
    testWidgets('the owl goes through the parts and leaves, text ${scale}x',
        (tester) async {
      final container = await show(tester, textScale: scale);
      expect(find.text('Сайн уу! Тавтай морил'), findsOneWidget);
      for (final (title, spot) in [
        ('Story, live', TourSpot.stories),
        ('Богино видео', TourSpot.reels),
        ('Газрууд', TourSpot.places),
        ('Шинээр үүсгэх', TourSpot.create),
        ('Мессеж', TourSpot.messages),
        ('Профайл', TourSpot.profile),
      ]) {
        await tester.tap(next);
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        // What it speaks of stays in sight.
        final card = tester.getRect(find
            .ancestor(of: find.text(title), matching: find.byType(Material))
            .first);
        expect(card.overlaps(tester.getRect(find.byKey(spot))), isFalse);
        expect(card.top, greaterThanOrEqualTo(0));
        expect(card.bottom, lessThanOrEqualTo(568));
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('Ойлголоо'));
      await tester.pumpAndSettle();
      expect(container.read(tourProvider), isFalse);
      expect(find.byType(AppTour), findsNothing);
    });
  }

  testWidgets('it can be left at once; a tap on the dark goes on',
      (tester) async {
    final container = await show(tester);
    await tester.tapAt(const Offset(160, 20));
    await tester.pumpAndSettle();
    expect(find.text('Story, live'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tour-skip')));
    await tester.pumpAndSettle();
    expect(container.read(tourProvider), isFalse);
  });

  testWidgets('what is not on the screen is not talked about', (tester) async {
    final container = await show(tester, dock: false);
    for (var i = 0; i < 2; i++) {
      await tester.tap(next);
      await tester.pumpAndSettle();
    }
    expect(find.text('Богино видео'), findsOneWidget);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(container.read(tourProvider), isFalse);
  });
}
