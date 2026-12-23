import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:night_owl_ub/features/map/widgets/venue_map_view.dart';

VenueMapMarker marker(String id, double pixels) => VenueMapMarker(
    id,
    'Газар $id',
    'pub',
    LatLng(47.9188126, 106.9168967 + pixels / (256 * math.pow(2, 14)) * 360));

List<List<String>> membership(List<VenueMarkerGroup> groups) => [
      for (final group in groups) group.members.map((v) => v.id).toList(),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final line = [marker('a', 0), marker('b', 60), marker('c', 120)];

  test(
      'grouping is stable, bounded and preserves every member without chaining',
      () {
    final groups = VenueMarkerGrouping.group(line, zoom: 14);
    expect(membership(groups), [
      ['a', 'b'],
      ['c']
    ]);
    expect(
        membership(VenueMarkerGrouping.group(line.reversed.toList(), zoom: 14)),
        membership(groups),
        reason: 'Backend row order cannot move anchors or change counts.');
    expect(groups.first.point, line.first.point);
    expect(groups.first.isCoincident, isFalse);
    expect(() => groups.first.members.clear(), throwsUnsupportedError);
  });

  test(
      'closer zoom separates neighbors and selected members stay visible and last',
      () {
    expect(membership(VenueMarkerGrouping.group(line, zoom: 19)), [
      ['a'],
      ['b'],
      ['c']
    ]);
    final selected = VenueMarkerGrouping.group(line, zoom: 14, selectedId: 'b');
    expect(membership(selected), [
      ['a'],
      ['c'],
      ['b']
    ]);
    expect(selected.last.isCluster, isFalse);
    expect(selected.expand((g) => g.members).map((v) => v.id).toSet(),
        {'a', 'b', 'c'});
    expect(VenueMarkerGrouping.zoomBucket(14.49), 14);
    expect(VenueMarkerGrouping.zoomBucket(14.5), 14.5);
  });

  test('close up, only venues whose pins would cover each other share a bubble',
      () {
    final pixel = 1 / math.pow(2, 19 - 14); // marker() counts in zoom 14
    final venues = [
      marker('a', 0),
      marker('b', 0),
      marker('c', 20 * pixel),
      marker('d', 60 * pixel),
      marker('e', 400 * pixel),
    ];
    for (final zoom in [18.5, 19.0]) {
      final groups = VenueMarkerGrouping.group(venues, zoom: zoom);
      expect(groups.expand((g) => g.members).map((v) => v.id).toSet(),
          {'a', 'b', 'c', 'd', 'e'});
      expect(membership(groups).last, ['e']);
      // A bubble stands on a venue's real place, never in between.
      for (final group in groups) {
        expect(venues.map((v) => v.point), contains(group.point));
      }
    }
    expect(membership(VenueMarkerGrouping.group(venues, zoom: 19)), [
      ['a', 'b', 'c'],
      ['d'],
      ['e']
    ]);
  });

  test('every public place of the map is in the list the server gets', () async {
    // Without its row a place cannot be saved, opened, searched or tagged.
    final catalog = jsonDecode(await rootBundle
        .loadString('assets/data/ulaanbaatar_osm_venues.json')) as Map;
    final seeds = [
      for (final file in Directory('supabase/migrations').listSync())
        if (file.path.contains('osm_catalog')) (file as File).readAsStringSync()
    ].join();
    final missing = [
      for (final row in (catalog['venues'] as List).cast<Map>())
        if (!seeds.contains("('${row['id']}',")) row['name']
    ];
    expect(missing, isEmpty,
        reason: 'run tools/deployment/generate_social_catalog.py and add its '
            'output as a new migration');
  });

  test('real catalog overview groups density without hiding any of the 924 venues',
      () async {
    final catalog = jsonDecode(await rootBundle
        .loadString('assets/data/ulaanbaatar_osm_venues.json')) as Map;
    final rows = (catalog['venues'] as List).cast<Map>();
    final markers = [
      for (final row in rows)
        VenueMapMarker(
            row['id'] as String,
            row['name'] as String,
            row['venue_type'] as String,
            LatLng(
                (row['lat'] as num).toDouble(), (row['lng'] as num).toDouble()))
    ];
    final groups = VenueMarkerGrouping.group(markers, zoom: 14);
    expect(markers, hasLength(924));
    expect(groups.length, lessThan(markers.length ~/ 4));
    final ids = groups.expand((g) => g.members).map((v) => v.id).toList();
    expect(ids, hasLength(markers.length));
    expect(ids.toSet(), markers.map((v) => v.id).toSet());
    expect(ids.toSet().length, ids.length,
        reason: 'No duplicate or lost member.');
  });

  Future<MapController> render(WidgetTester tester, List<VenueMapMarker> venues,
      {String? selected,
      bool reduced = false,
      bool accessible = false,
      double textScale = 1,
      double inset = 0,
      void Function(String)? onTap}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final encoded = jsonEncode([
      for (final venue in venues)
        {
          'id': venue.id,
          'name': venue.name,
          'type': venue.type,
          'lat': venue.point.latitude,
          'lng': venue.point.longitude,
        }
    ]);
    await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
      data: MediaQueryData(
          size: const Size(390, 844),
          disableAnimations: reduced,
          accessibleNavigation: accessible,
          textScaler: TextScaler.linear(textScale)),
      child: Scaffold(
          body: GoogleMapView(
              lat: 47.9188126,
              lng: 106.9168967,
              markersJson: encoded,
              selectedId: selected,
              bottomInset: inset,
              onVenueTap: onTap)),
    )));
    await tester.pumpAndSettle();
    final controller =
        tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;
    controller.move(const LatLng(47.9188126, 106.9168967), 14);
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets(
      'group tap fits members, panning and zooming preserve map and tile state',
      (tester) async {
    final controller = await render(
        tester, [marker('a', 0), marker('b', 30), marker('c', 140)]);
    final mapState = tester.state(find.byType(GoogleMapView));
    final tileState = tester.state(find.byType(TileLayer));
    final initialKeys = tester
        .widget<MarkerLayer>(find.byType(MarkerLayer))
        .markers
        .map((m) => m.key)
        .toList();
    controller.move(const LatLng(47.919, 106.917), 14.2);
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<MarkerLayer>(find.byType(MarkerLayer))
            .markers
            .map((m) => m.key),
        initialKeys);
    await tester.tap(find.byTooltip('2 газар · Газруудыг харах'));
    await tester.pumpAndSettle();
    expect(controller.camera.zoom, greaterThan(14.2));
    expect(
        controller.camera.visibleBounds.contains(marker('a', 0).point), isTrue);
    expect(controller.camera.visibleBounds.contains(marker('b', 30).point),
        isTrue);
    expect(tester.state(find.byType(GoogleMapView)), same(mapState));
    expect(tester.state(find.byType(TileLayer)), same(tileState));
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'selected group member has its own venue action above the count bubble',
      (tester) async {
    final taps = <String>[];
    await render(tester, [marker('a', 0), marker('b', 10), marker('c', 20)],
        selected: 'b', onTap: taps.add);
    final markers =
        tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers;
    expect(markers, hasLength(2));
    expect(markers.last.key, const ValueKey('b'));
    await tester.tap(find.byTooltip('Газар b'));
    await tester.pumpAndSettle();
    expect(taps, ['b']);
    expect(find.byTooltip('2 газар · Газруудыг харах'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final accessible in [false, true]) {
    testWidgets(
        'coincident chooser reaches last member with large text and reduced ${accessible ? 'navigation' : 'motion'}',
        (tester) async {
      final same = [
        for (var i = 0; i < 30; i++)
          marker('id-${i.toString().padLeft(2, '0')}', 0)
      ];
      final taps = <String>[];
      await render(tester, same,
          reduced: !accessible,
          accessible: accessible,
          textScale: 1.5,
          onTap: taps.add);
      await tester.tap(find.byTooltip('30 газар · Газруудыг харах'));
      await tester.pumpAndSettle();
      expect(
          tester
              .widget<BottomSheet>(find.byType(BottomSheet))
              .animationController!
              .duration,
          Duration.zero);
      final last = find.byKey(const ValueKey('venue-group-member-id-29'));
      await tester.scrollUntilVisible(last, 200,
          scrollable: find.byType(Scrollable).last);
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(taps, ['id-29']);
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final zoom in [18.0, 19.0]) {
    testWidgets('at zoom $zoom pins and names stand on their real place',
        (tester) async {
      // Two in one building, one 12 m away, one further down the street.
      final pixel = 1 / math.pow(2, zoom - 14);
      final venues = [
        marker('a', 0),
        marker('b', 0),
        marker('c', 60 * pixel),
        marker('d', 170 * pixel),
      ];
      final taps = <String>[];
      final controller = await render(tester, venues, onTap: taps.add);
      controller.move(const LatLng(47.9188126, 106.9168967), zoom);
      await tester.pumpAndSettle();
      Map<Key?, LatLng> positions() => {
            for (final pin
                in tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers)
              pin.key: pin.point
          };
      expect(positions(), {
        const ValueKey('venue-group-a'): venues[0].point,
        const ValueKey('c'): venues[2].point,
        const ValueKey('d'): venues[3].point,
      });
      expect(find.byType(PolylineLayer), findsNothing,
          reason: 'nothing is moved away, so nothing needs a line back');
      // The tip of a pin is on the venue, its name right below it.
      final origin = tester.getCenter(find.byType(FlutterMap));
      for (final (id, shift) in [('c', 60.0), ('d', 170.0)]) {
        final pin = tester.getRect(find.byTooltip('Газар $id'));
        expect(pin.bottomCenter.dx, closeTo(origin.dx + shift, 2));
        expect(pin.bottomCenter.dy, closeTo(origin.dy, 2));
      }
      final name = tester.getRect(find.byKey(const ValueKey('venue-name-d')));
      expect(name.center.dx, closeTo(origin.dx + 170, 2));
      expect(name.top, closeTo(origin.dy + 4, 2));
      expect(find.text('Газар a +1'), findsOneWidget);

      await tester.tap(find.byTooltip('Газар c'));
      await tester.pumpAndSettle();
      expect(taps, ['c']);
      // Both in the building are reached through their bubble.
      await tester.tap(find.byTooltip('2 газар · Газруудыг харах'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('venue-group-member-b')));
      await tester.pumpAndSettle();
      expect(taps, ['c', 'b']);

      final before = positions();
      controller.move(const LatLng(47.91882, 106.9169), zoom);
      await tester.pumpAndSettle();
      expect(positions(), before);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('selecting a close pin raises it without moving its peers',
      (tester) async {
    final pixel = 1 / math.pow(2, 4);
    final venues = [
      marker('a', 0),
      marker('b', 60 * pixel),
      marker('c', 130 * pixel)
    ];
    Map<Key?, LatLng> positions() => {
          for (final pin
              in tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers)
            pin.key: pin.point
        };
    final controller = await render(tester, venues);
    controller.move(const LatLng(47.9188126, 106.9168967), 18);
    await tester.pumpAndSettle();
    final before = positions();
    expect(before, hasLength(3));
    final taps = <String>[];
    final updated = await render(tester, venues.reversed.toList(),
        selected: 'b', onTap: taps.add);
    updated.move(const LatLng(47.9188126, 106.9168967), 18);
    await tester.pumpAndSettle();
    expect(positions(), before);
    expect(
        tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers.last.key,
        const ValueKey('b'));
    await tester.tap(find.byTooltip('Газар b'));
    await tester.pumpAndSettle();
    expect(taps, ['b']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
