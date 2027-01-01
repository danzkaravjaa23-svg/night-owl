import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/events/providers/featured_events_provider.dart';
import 'package:night_owl_ub/features/feed/providers/reels_provider.dart';
import 'package:night_owl_ub/features/map/providers/featured_venues_provider.dart';
import 'package:night_owl_ub/features/map/providers/venue_provider.dart';
import 'package:night_owl_ub/features/map/screens/explore_screen.dart';
import 'package:night_owl_ub/features/map/widgets/featured_places_rail.dart';
import 'package:night_owl_ub/models/venue.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _screen = Size(384, 832);
const _dock = 108.0;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final arrow = find.byKey(const ValueKey('explore-pull-up'));
  final map = find.byType(FlutterMap);

  Future<void> open(WidgetTester tester,
      {bool still = false, int places = 3}) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = _screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(null),
          currentProfileProvider.overrideWith((_) async => null),
          featuredVenuesProvider.overrideWith((_) async => []),
          featuredEventsProvider.overrideWith((_) async => []),
          reelsProvider.overrideWith((_) async => []),
          venuesProvider.overrideWith((_) async => [
                for (var i = 0; i < places; i++)
                  Venue(
                      id: 'v$i',
                      name: 'Venue $i',
                      type: 'pub',
                      lat: 47.91 + i * .01,
                      lng: 106.91 + i * .01,
                      createdAt: DateTime(2026)),
              ]),
        ],
        child: MaterialApp(
            theme: AppTheme.dark,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                    disableAnimations: still,
                    padding: const EdgeInsets.only(top: 28, bottom: _dock)),
                child: child!),
            home: const ExploreScreen())));
    await tester.pumpAndSettle();
    addTearDown(() => tester.pumpWidget(const SizedBox()));
  }

  MapCamera camera(WidgetTester tester) =>
      tester.widget<FlutterMap>(map).mapController!.camera;

  testWidgets('the map takes the screen; the arrow brings the places up to '
      'the dock', (tester) async {
    await open(tester);
    expect(tester.getRect(map).bottom, _screen.height);
    expect(tester.getRect(map).height, greaterThan(600));
    for (final seen in [arrow, find.textContaining('OpenStreetMap')]) {
      expect(tester.getRect(seen).bottom, lessThan(_screen.height - _dock));
    }
    final rail = find.byType(FeaturedPlacesRail);
    expect(tester.getRect(rail).top, _screen.height);

    await tester.tap(arrow);
    await tester.pumpAndSettle();
    expect(tester.getRect(rail).bottom, closeTo(_screen.height - _dock, 1));
    expect(arrow.hitTestable(), findsNothing);

    await tester.drag(rail, const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(arrow.hitTestable(), findsOneWidget);
  });

  testWidgets('pulled by the arrow the page comes up and the map stays',
      (tester) async {
    await open(tester);
    final before = camera(tester);
    await tester.drag(arrow, const Offset(0, -260));
    await tester.pumpAndSettle();
    expect(tester.getRect(map).top, lessThan(0));
    expect(camera(tester).center, before.center);
    expect(camera(tester).zoom, before.zoom);
  });

  testWidgets('the arrow moves, also where the phone has its animations off',
      (tester) async {
    await open(tester, still: true);
    final seen = <double>{};
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 200));
      seen.add(tester.getTopLeft(arrow).dy);
    }
    expect(seen.length, greaterThan(5));
  });

  testWidgets('while the places are awaited the arrow does not lie on the '
      'words, on a small phone with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final places = Completer<List<Venue>>();
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(null),
          featuredVenuesProvider.overrideWith((_) async => []),
          featuredEventsProvider.overrideWith((_) async => []),
          reelsProvider.overrideWith((_) async => []),
          venuesProvider.overrideWith((_) => places.future),
          osmVenueCatalogProvider.overrideWith((_) async => []),
        ],
        child: MaterialApp(
            theme: AppTheme.dark,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                    textScaler: const TextScaler.linear(1.5),
                    padding: const EdgeInsets.only(top: 28, bottom: _dock)),
                child: child!),
            home: const ExploreScreen())));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('хайж байна'), findsOneWidget);
    expect(arrow, findsNothing);
    expect(tester.takeException(), isNull);
    places.complete([]);
    await tester.pumpAndSettle();
    expect(arrow, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('an open place stands where the arrow was', (tester) async {
    await open(tester, places: 1);
    final card = find.byKey(const ValueKey('selected-venue-card'));
    expect(card, findsOneWidget);
    expect(tester.getRect(card).bottom, lessThan(_screen.height - _dock));
    expect(arrow, findsNothing);
  });

  testWidgets('the zoom buttons keep the middle of what is seen',
      (tester) async {
    await open(tester);
    final box = tester.getRect(map);
    final middle = Offset(box.width / 2, (box.height - _dock) / 2);
    final before = camera(tester).screenOffsetToLatLng(middle);
    await tester.tap(find.byTooltip('Томруулах'));
    await tester.pumpAndSettle();
    final after = camera(tester).screenOffsetToLatLng(middle);
    expect(after.latitude, closeTo(before.latitude, 1e-5));
    expect(after.longitude, closeTo(before.longitude, 1e-5));
  });
}
