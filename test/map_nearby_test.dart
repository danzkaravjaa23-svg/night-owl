import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/map/providers/venue_provider.dart';
import 'package:night_owl_ub/features/map/screens/map_screen.dart';
import 'package:night_owl_ub/features/map/services/location_service.dart';
import 'package:night_owl_ub/features/map/widgets/venue_map_view.dart';
import 'package:night_owl_ub/models/venue.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _center = LatLng(47.9188126, 106.9168967);

LocationFix _at(LatLng at, {bool rough = false}) =>
    (latitude: at.latitude, longitude: at.longitude, rough: rough);

Venue _venue(String id, double lat, double lng, {String? name}) => Venue(
    id: id,
    name: name ?? 'Place $id',
    type: 'pub',
    lat: lat,
    lng: lng,
    createdAt: DateTime(2026));

/// Twenty places around the centre and one far outside the city.
List<Venue> _city() => [
      for (var i = 0; i < 20; i++)
        _venue('c$i', 47.905 + (i % 5) * .006, 106.895 + (i ~/ 5) * .012),
      _venue('far', 47.7772, 107.2533, name: 'Far town place'),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    LocationService.currentOverride = null;
    LocationService.ifAllowedOverride = null;
  });

  Future<MapCamera Function()> open(WidgetTester tester, List<Venue> venues,
      {Size size = const Size(390, 844)}) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(null),
          venuesProvider.overrideWith((_) async => venues),
        ],
        child: MaterialApp(
            theme: AppTheme.dark, home: const MapScreen(embedded: true))));
    await tester.pumpAndSettle();
    return () => tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .mapController!
        .camera;
  }

  test('one far place does not stretch the view of all places', () {
    final markers = [
      for (final venue in _city())
        VenueMapMarker(
            venue.id, venue.name, venue.type, LatLng(venue.lat!, venue.lng!))
    ];
    final core = venueCoreBounds(markers);
    expect(core.north, lessThan(47.95));
    expect(core.south, greaterThan(47.89));
    expect(core.east, lessThan(107.0));
    // A handful of places keeps every one of them.
    final few = venueCoreBounds(markers.sublist(18));
    expect(few.east, greaterThan(107.2));
  });

  test('the near-me box is ten kilometres across', () {
    final box = circleBounds(_center, 5000);
    const distance = Distance();
    expect(
        distance.distance(
            LatLng(box.south, 106.9168967), LatLng(box.north, 106.9168967)),
        closeTo(10000, 150));
    expect(
        distance.distance(
            LatLng(47.9188126, box.west), LatLng(47.9188126, box.east)),
        closeTo(10000, 150));
  });

  testWidgets('without a location the map opens on the city centre, clear',
      (tester) async {
    LocationService.ifAllowedOverride = () async => null;
    final camera = await open(tester, _city());
    // Not zoomed out to the far place, where everything is one bubble.
    expect(camera().zoom, greaterThan(11));
    expect(camera().center.latitude, closeTo(_center.latitude, .01));
    expect(camera().center.longitude, closeTo(_center.longitude, .01));
    // No card of an arbitrary first place over the map.
    expect(find.byKey(const ValueKey('selected-venue-card')), findsNothing);
    // The way to my own neighbourhood is labelled, with nothing counted yet.
    expect(find.text('Танд ойр 💜'), findsOneWidget);
    expect(find.textContaining('км дотор'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an allowed location opens the map on the 5 km around me',
      (tester) async {
    const me = LatLng(47.912, 106.94);
    LocationService.ifAllowedOverride = () async => _at(me);
    final camera = await open(tester, _city());
    expect(camera().center.latitude, closeTo(me.latitude, .02));
    expect(camera().center.longitude, closeTo(me.longitude, .02));
    // The whole circle fits: ten kilometres across the map.
    final visible = camera().visibleBounds;
    expect(visible.contains(const LatLng(47.912 + .0445, 106.94)), isTrue);
    expect(visible.contains(const LatLng(47.912 - .0445, 106.94)), isTrue);
    expect(camera().zoom, inInclusiveRange(10.5, 13.5));
    expect(find.bySemanticsLabel('Миний байршил'), findsOneWidget);
    // Every city place is within 5 km of this spot; the far one is not.
    expect(find.text('5 км дотор 20 газар'), findsOneWidget);

    // The list starts with what is nearest and says how far each place is.
    await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('venue-list-nearby')), findsOneWidget);
    expect(find.text('Таны 5 км дотор 20 газар · ойрхноос нь эхлэн'),
        findsOneWidget);
    final names = tester
        .widgetList<Text>(find.textContaining('Place c'))
        .map((t) => t.data)
        .toList();
    // c16 is at 47.911, 106.931: the nearest to me.
    expect(names.first, 'Place c16');
    expect(find.textContaining(' м'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('"Танд ойр" shows the 5 km around me, then 1 km, then 100 m',
      (tester) async {
    LocationService.ifAllowedOverride = () async => null;
    const me = LatLng(47.93, 106.91);
    LocationService.currentOverride = () async => _at(me);
    final camera = await open(tester, _city());
    final control = find.byKey(const ValueKey('nearby-places'));

    // First tap: my location, with the 5 km around it.
    await tester.tap(find.byTooltip('Миний байршил'));
    await tester.pumpAndSettle();
    expect(camera().center.latitude, closeTo(me.latitude, .02));
    expect(camera().center.longitude, closeTo(me.longitude, .02));
    final wide = camera().zoom;
    expect(wide, inInclusiveRange(10.5, 13.5));
    expect(find.text('Танд ойр 💜'), findsOneWidget);
    expect(find.text('5 км дотор 20 газар'), findsOneWidget);
    expect(
        tester.widget<GoogleMapView>(find.byType(GoogleMapView)).nearbyRadius,
        5000);

    // Second tap: the 1 km around me, much closer.
    await tester.tap(control);
    await tester.pumpAndSettle();
    expect(camera().zoom, greaterThan(wide + 1.5));
    expect(camera().center.latitude, closeTo(me.latitude, .005));
    expect(
        tester.widget<GoogleMapView>(find.byType(GoogleMapView)).nearbyRadius,
        1000);
    expect(find.textContaining('1 км дотор'), findsOneWidget);
    expect(find.textContaining('5 км дотор'), findsNothing);
    final close = camera().zoom;

    // Third tap: the 100 m right around me, closer still.
    await tester.tap(control);
    await tester.pumpAndSettle();
    expect(camera().zoom, greaterThan(close + 2.5));
    expect(camera().zoom, lessThanOrEqualTo(18));
    expect(camera().center.latitude, closeTo(me.latitude, .001));
    expect(
        tester.widget<GoogleMapView>(find.byType(GoogleMapView)).nearbyRadius,
        100);
    expect(find.textContaining('100 м дотор'), findsOneWidget);

    // Fourth tap: back to the 5 km.
    await tester.tap(control);
    await tester.pumpAndSettle();
    expect(camera().zoom, closeTo(wide, .05));
    expect(find.text('5 км дотор 20 газар'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('after looking elsewhere a tap comes back to the same circle',
      (tester) async {
    LocationService.ifAllowedOverride = () async => null;
    const me = LatLng(47.93, 106.91);
    LocationService.currentOverride = () async => _at(me);
    final camera = await open(tester, _city());
    await tester.tap(find.byTooltip('Миний байршил'));
    await tester.pumpAndSettle();
    final wide = camera().zoom;

    // Drag the map away by hand.
    await tester.drag(find.byType(FlutterMap), const Offset(-180, 60));
    await tester.pumpAndSettle();
    expect(camera().center.longitude, greaterThan(me.longitude + .01));

    await tester.tap(find.byKey(const ValueKey('nearby-places')));
    await tester.pumpAndSettle();
    // Still the 5 km circle: the tap brought it back, it did not switch.
    expect(camera().center.latitude, closeTo(me.latitude, .02));
    expect(camera().center.longitude, closeTo(me.longitude, .02));
    expect(camera().zoom, closeTo(wide, .05));
    expect(find.text('5 км дотор 20 газар'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nothing is counted while the places are still loading',
      (tester) async {
    LocationService.ifAllowedOverride =
        () async => _at(const LatLng(47.912, 106.94));
    final places = Completer<List<Venue>>();
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(null),
          venuesProvider.overrideWith((_) => places.future),
          osmVenueCatalogProvider.overrideWith((_) async => []),
        ],
        child: MaterialApp(
            theme: AppTheme.dark, home: const MapScreen(embedded: true))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    // My location is known, the places are not: no "none nearby" yet.
    expect(find.text('Танд ойр 💜'), findsOneWidget);
    expect(find.textContaining('дотор'), findsNothing);

    places.complete(_city());
    await tester.pumpAndSettle();
    expect(find.text('5 км дотор 20 газар'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('after opening a place a tap comes back to the same circle',
      (tester) async {
    const me = LatLng(47.912, 106.94);
    LocationService.ifAllowedOverride = () async => _at(me);
    final camera = await open(tester, _city());
    final wide = camera().zoom;

    await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Place c16'));
    await tester.pumpAndSettle();
    // The map went to the place.
    expect(camera().zoom, greaterThan(wide + 1));
    await tester.tap(find.byTooltip('Сонголт хаах'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('nearby-places')));
    await tester.pumpAndSettle();
    // Back on the 5 km around me, not switched to the 1 km.
    expect(camera().zoom, closeTo(wide, .05));
    expect(camera().center.latitude, closeTo(me.latitude, .02));
    expect(find.text('5 км дотор 20 газар'), findsOneWidget);

    // And only now does the next tap go closer.
    await tester.tap(find.byKey(const ValueKey('nearby-places')));
    await tester.pumpAndSettle();
    expect(camera().zoom, greaterThan(wide + 1.5));
    expect(find.textContaining('1 км дотор'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an open place card leaves only the bare location button',
      (tester) async {
    const me = LatLng(47.912, 106.94);
    LocationService.ifAllowedOverride = () async => _at(me);
    await open(tester, _city());
    expect(find.text('Танд ойр 💜'), findsOneWidget);

    // Choose the nearest place from the list.
    await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Place c16'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('selected-venue-card')), findsOneWidget);
    // The label would cover the chosen place on what is left of the map.
    expect(find.byKey(const ValueKey('nearby-places')), findsOneWidget);
    expect(find.text('Танд ойр 💜'), findsNothing);
    expect(tester.getSize(find.byKey(const ValueKey('nearby-places'))),
        const Size(48, 48));
    // The card says what kind of place it is and how far, in Mongolian.
    expect(
        find.descendant(
            of: find.byKey(const ValueKey('selected-venue-card')),
            matching: find.textContaining('Паб · ')),
        findsOneWidget);

    await tester.tap(find.byTooltip('Сонголт хаах'));
    await tester.pumpAndSettle();
    expect(find.text('Танд ойр 💜'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  GoogleMapView map(WidgetTester tester) =>
      tester.widget(find.byType(GoogleMapView));

  testWidgets('back from the street, the dot and the circle are where I am now',
      (tester) async {
    var me = const LatLng(47.912, 106.94);
    LocationService.ifAllowedOverride = () async => _at(me);
    final camera = await open(tester, _city());
    final pins = map(tester).markersJson;
    me = const LatLng(47.925, 106.90);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(map(tester).userLocation, me);
    expect(camera().center.longitude, closeTo(me.longitude, .001));
    expect(identical(map(tester).markersJson, pins), isTrue,
        reason: 'the same places are not written down again');

    // A rough reading is no better than what is known.
    LocationService.ifAllowedOverride =
        () async => _at(const LatLng(47.90, 106.95), rough: true);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(map(tester).userLocation, me);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a tap finds the exact place, also when a near one was known',
      (tester) async {
    LocationService.ifAllowedOverride =
        () async => _at(const LatLng(47.912, 106.94));
    final camera = await open(tester, _city());
    const exact = LatLng(47.9124, 106.9405); // some fifty metres off
    LocationService.currentOverride = () async => _at(exact);
    await tester.tap(find.byKey(const ValueKey('nearby-places')));
    await tester.pumpAndSettle();
    expect(map(tester).userLocation, exact);
    expect(map(tester).nearbyRadius, 1000);
    expect(camera().center.longitude, closeTo(exact.longitude, .0001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a place that is only roughly known is said, with the settings',
      (tester) async {
    LocationService.ifAllowedOverride = () async => null;
    LocationService.currentOverride =
        () async => _at(const LatLng(47.912, 106.94), rough: true);
    await open(tester, _city());
    await tester.tap(find.byTooltip('Миний байршил'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 750));
    expect(find.text(LocationFailure.rough().message), findsOneWidget);
    expect(find.text('Тохиргоо'), findsOneWidget);
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('the places of the app are there while the server is awaited',
      (tester) async {
    LocationService.ifAllowedOverride = () async => null;
    Venue place(String id, String name, double lng, {String? also}) => Venue(
        id: id,
        name: name,
        type: 'pub',
        lat: 47.918,
        lng: lng,
        communityEnabled: also != null,
        catalogAliases: [if (also != null) also],
        createdAt: DateTime(2026));
    final server = Completer<List<Venue>>();
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(null),
          venuesProvider.overrideWith((_) => server.future),
          osmVenueCatalogProvider.overrideWith((_) async => [
                place('osm:node:2', 'Second', 106.925),
                place('osm:node:1', 'First', 106.915),
              ]),
        ],
        child: MaterialApp(
            theme: AppTheme.dark, home: const MapScreen(embedded: true))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect([
      for (final pin in jsonDecode(map(tester).markersJson) as List) pin['id']
    ], ['osm:node:1', 'osm:node:2']);
    expect(find.textContaining('хайж байна'), findsNothing);

    await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('First'));
    await tester.pumpAndSettle();
    expect(map(tester).selectedId, 'osm:node:1');
    // The server has it as a place of its own: its card stays open.
    server.complete([
      place('registered', 'First', 106.915, also: 'osm:node:1'),
      place('osm:node:2', 'Second', 106.925),
    ]);
    await tester.pumpAndSettle();
    expect(map(tester).selectedId, 'registered');
    expect(find.byKey(const ValueKey('selected-venue-card')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('far away, the places are shown when they arrive after me',
      (tester) async {
    // Allowed location, 200 km from every listed place.
    const me = LatLng(49.49, 105.92);
    LocationService.ifAllowedOverride = () async => _at(me);
    final places = Completer<List<Venue>>();
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(null),
          venuesProvider.overrideWith((_) => places.future),
          osmVenueCatalogProvider.overrideWith((_) async => _city()),
        ],
        child: MaterialApp(
            theme: AppTheme.dark, home: const MapScreen(embedded: true))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    MapCamera camera() => tester
        .widget<FlutterMap>(find.byType(FlutterMap))
        .mapController!
        .camera;
    // Nothing is known about the places yet: my own neighbourhood.
    expect(camera().center.latitude, closeTo(me.latitude, .02));

    places.complete(_city());
    await tester.pumpAndSettle();
    // Not an empty map around me: the listed places.
    expect(camera().center.latitude, closeTo(_center.latitude, .05));
    expect(camera().center.longitude, closeTo(_center.longitude, .08));
    expect(find.text('5 км дотор газар алга'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('far from every place the person is told, not shown nothing',
      (tester) async {
    LocationService.ifAllowedOverride = () async => null;
    LocationService.currentOverride =
        () async => _at(const LatLng(49.4867, 105.9228));
    await open(tester, _city());
    await tester.tap(find.byTooltip('Миний байршил'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('5 км-т бүртгэлтэй газар алга'), findsOneWidget);
    expect(find.text('5 км дотор газар алга'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('someone far away keeps the city view when the map opens',
      (tester) async {
    LocationService.ifAllowedOverride =
        () async => _at(const LatLng(49.4867, 105.9228));
    final camera = await open(tester, _city());
    // Their dot is known, but the map stays where the places are.
    expect(camera().center.latitude, closeTo(_center.latitude, .01));
    expect(camera().center.longitude, closeTo(_center.longitude, .01));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a search moves the map to what it found', (tester) async {
    LocationService.ifAllowedOverride = () async => null;
    final camera = await open(tester, _city());
    expect(find.byType(TextField), findsNothing);
    final map = tester.getRect(find.byType(FlutterMap));
    await tester.tap(find.byTooltip('Газар хайх'));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(FlutterMap)), map,
        reason: 'the field takes nothing from the map');
    expect(find.text('Хүмүүс, шалгасан газрууд'), findsOneWidget);
    expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
        reason: 'the keyboard comes with the field');
    await tester.enterText(find.byType(TextField), 'Far town');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    // The only match is far outside the first view: the map went there
    // and opened its card.
    expect(camera().center.latitude, closeTo(47.7772, .02));
    expect(camera().center.longitude, closeTo(107.2533, .02));
    expect(find.byKey(const ValueKey('selected-venue-card')), findsOneWidget);

    // What was found can be read as a list too.
    await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
    await tester.pumpAndSettle();
    expect(find.text('1 газар'), findsOneWidget);
    await tester.tap(find.byTooltip('Газрын зураг харах'));
    await tester.pumpAndSettle();

    // The cross takes the words first, then the field.
    await tester.tap(find.byTooltip('Хайлтыг цэвэрлэх'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(camera().center.latitude, closeTo(_center.latitude, .01));
    expect(find.byKey(const ValueKey('selected-venue-card')), findsNothing);
    await tester.tap(find.byTooltip('Хайлт хаах'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
