import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:night_owl_ub/features/dm/services/chat_attachments.dart';
import 'package:night_owl_ub/features/dm/widgets/chat_attachment_tiles.dart';
import 'package:night_owl_ub/features/map/providers/venue_provider.dart';
import 'package:night_owl_ub/features/map/services/location_service.dart';
import 'package:night_owl_ub/features/map/services/nearby_places.dart';
import 'package:night_owl_ub/features/map/widgets/location_picker.dart';
import 'package:night_owl_ub/models/venue.dart';

const _here = LatLng(47.90890, 106.90704);

LocationFix _fix({bool rough = false}) =>
    (latitude: _here.latitude, longitude: _here.longitude, rough: rough);

/// [north] metres north of [_here].
Venue _venue(String id, String name, double north, {bool own = false}) => Venue(
    id: id,
    name: name,
    type: 'lounge',
    district: 'Сүхбаатар дүүрэг',
    lat: _here.latitude + north / 111195,
    lng: _here.longitude,
    communityEnabled: own,
    createdAt: DateTime(2026));

final _sugar = _venue('sugar', 'Sugar Lounge', 40, own: true);
final _cafe = _venue('osm:node:1', 'Кафе', 15);
final _far = _venue('osm:node:2', 'Хол газар', 400);
final _all = [_far, _cafe, _sugar];

void main() {
  test('the registered place somebody is in comes first, then the nearest', () {
    final near = placesNear(_all, _here);
    expect(near.map((p) => p.venue.name), ['Sugar Lounge', 'Кафе']);
    expect(near.map((p) => p.metres), [40, 15]);
    expect(placeAt(near), _sugar);
    expect(placeAt(const []), isNull);
    // Around, but nobody would say they are there.
    final away = placesNear([_venue('a', 'A', 120, own: true)], _here);
    expect(away, hasLength(1));
    expect(placeAt(away), isNull);
  });

  test('a place in a message is found by its name and where it is', () {
    expect(placeNamed(_all, 'sugar lounge ', _here), _sugar);
    expect(placeNamed(_all, 'Хол газар', _here), isNull);
    expect(placeNamed(_all, 'Өөр', _here), isNull);
  });

  test('the name of the place travels in the message', () {
    final body = locationBody(_here, name: ' Sugar\n Lounge ');
    expect(body.split('\n').first, '📍 Sugar Lounge');
    expect(locationIn(body), _here);
    expect(placeNameIn(body), 'Sugar Lounge');
    // Without one it is the message older builds send.
    expect(locationBody(_here), startsWith('📍 Байршил\n'));
    expect(placeNameIn(locationBody(_here)), isNull);
    // Whatever a place is called, the message is still read as a place.
    for (final name in ['Ө' * 300, '🦉' * 60, '👨‍👩‍👧‍👦' * 20, '  ', '']) {
      expect(locationIn(locationBody(_here, name: name)), _here, reason: name);
    }
  });

  group('the picker', () {
    PickedPlace? picked;

    Future<void> open(WidgetTester tester,
        {LatLng? here = _here, bool locate = false}) async {
      picked = null;
      await tester.pumpWidget(ProviderScope(
          overrides: [venuesProvider.overrideWith((ref) async => _all)],
          child: MaterialApp(
              home: Builder(
                  builder: (context) => TextButton(
                      onPressed: () async => picked = await pickPlace(context,
                          here: here,
                          locate: locate,
                          title: 'Байршил илгээх',
                          hint: 'hint',
                          confirm: 'Илгээх'),
                      child: const Text('open'))))));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> send(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('location-picker-confirm')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    tearDown(() => LocationService.currentOverride = null);

    testWidgets('says which place I am in and sends its name', (tester) async {
      await open(tester);
      expect(find.text('Sugar Lounge'), findsOneWidget);
      expect(find.text('Лаунж · 40 м'), findsOneWidget);
      expect(find.text('Хол газар'), findsNothing);
      await send(tester);
      expect(picked, (at: _here, name: 'Sugar Lounge'));
    });

    testWidgets('another place moves the pin there', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(const ValueKey('location-place-osm:node:1')));
      await tester.pump(const Duration(milliseconds: 400));
      await send(tester);
      expect(picked!.name, 'Кафе');
      expect(picked!.at, LatLng(_cafe.lat!, _cafe.lng!));
    });

    testWidgets('only the point can be sent', (tester) async {
      await open(tester);
      await tester
          .ensureVisible(find.byKey(const ValueKey('location-place-none')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('location-place-none')));
      await tester.pump();
      await send(tester);
      expect(picked, (at: _here, name: null));
    });

    testWidgets('a place the map has left is not sent', (tester) async {
      await open(tester);
      await tester.drag(find.byType(FlutterMap), const Offset(0, 260));
      // At once, before the row of places could follow.
      await send(tester);
      expect(picked!.name, isNull);
      expect(picked!.at, isNot(_here));
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('the round button comes back to where I am', (tester) async {
      LocationService.currentOverride = () async => _fix();
      await open(tester, here: null);
      expect(find.text('Sugar Lounge'), findsNothing);
      final button = find.byKey(const ValueKey('location-picker-recenter'));
      final screen = tester.getSize(find.byType(Scaffold).last);
      expect(tester.getCenter(button).dx, greaterThan(screen.width * .8));
      expect(tester.getCenter(button).dy, greaterThan(screen.height * .6));
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Sugar Lounge'), findsOneWidget);
      await send(tester);
      expect(picked, (at: _here, name: 'Sugar Lounge'));
    });

    testWidgets('it is open at once and goes to me when I am found',
        (tester) async {
      final found = Completer<LocationFix>();
      LocationService.currentOverride = () => found.future;
      await open(tester, here: null, locate: true);
      expect(find.text('hint'), findsOneWidget);
      // The pin stands on the middle of the city: nothing to send yet.
      await send(tester);
      expect(picked, isNull);
      found.complete(_fix());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('таны байгаа газар дээр'), findsOneWidget);
      await send(tester);
      expect(picked, (at: _here, name: 'Sugar Lounge'));
    });

    testWidgets('moved by hand meanwhile, it stays where it was put',
        (tester) async {
      final found = Completer<LocationFix>();
      LocationService.currentOverride = () => found.future;
      await open(tester, here: null, locate: true);
      await tester.drag(find.byType(FlutterMap), const Offset(0, 200));
      await tester.pump(const Duration(seconds: 2));
      final camera =
          tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;
      final put = camera.camera.center;
      found.complete(_fix());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(camera.camera.center, put);
      await send(tester);
      expect(picked!.at, put);
    });

    testWidgets('only roughly found, no place goes along by itself',
        (tester) async {
      LocationService.currentOverride = () async => _fix(rough: true);
      await open(tester, here: null, locate: true);
      expect(find.textContaining(LocationFailure.rough().message),
          findsOneWidget);
      expect(find.text('Тохиргоо нээх'), findsOneWidget);
      expect(find.text('Sugar Lounge'), findsOneWidget);
      await send(tester);
      expect(picked, (at: _here, name: null));

      // Named by the person it does.
      await open(tester, here: null, locate: true);
      await tester.tap(find.byKey(const ValueKey('location-place-sugar')));
      await tester.pump(const Duration(milliseconds: 400));
      await send(tester);
      expect(picked!.name, 'Sugar Lounge');
    });

    testWidgets('it says why the place is not known', (tester) async {
      LocationService.currentOverride =
          () async => throw const LocationFailure('Зөвшөөрөл алга');
      await open(tester, here: null);
      await tester.tap(find.byKey(const ValueKey('location-picker-recenter')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Зөвшөөрөл алга'), findsOneWidget);
      expect(find.text('Тохиргоо'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    for (final (why, failure, page) in const [
      (
        'refused for good',
        LocationFailure('Зөвшөөрөл алга', refused: true),
        'openAppSettings'
      ),
      (
        'switched off',
        LocationFailure('Зөвшөөрөл алга', off: true),
        'openLocationSettings'
      ),
    ]) {
      testWidgets('$why, one tap opens the settings of the phone',
        (tester) async {
      final asked = <String>[];
      const phone = MethodChannel('flutter.baseflow.com/geolocator');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(phone, (call) async {
        asked.add(call.method);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(phone, null));
      LocationService.currentOverride = () async => throw failure;
      await open(tester, here: null);
      await tester.tap(find.byKey(const ValueKey('location-picker-recenter')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));
      await tester.tap(find.text('Тохиргоо'));
      await tester.pump();
      expect(asked, [page]);
      // It goes by itself: a bar with a button would stay otherwise.
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(find.text('Зөвшөөрөл алга'), findsNothing);
      expect(tester.takeException(), isNull);
      });
    }
  });

  group('the message', () {
    Future<void> show(WidgetTester tester, String? name) async {
      await tester.pumpWidget(ProviderScope(
          overrides: [venuesProvider.overrideWith((ref) async => _all)],
          child: MaterialApp(
              home: Scaffold(
                  body: Center(
                      child: LocationMessageTile(
                          at: _here, name: name, maxWidth: 260))))));
      await tester.pump();
    }

    final page = find.byKey(const ValueKey('location-message-place'));

    testWidgets('tells what the place is', (tester) async {
      await show(tester, 'Sugar Lounge');
      expect(find.text('Sugar Lounge'), findsOneWidget);
      expect(find.text('Лаунж · Сүхбаатар дүүрэг'), findsOneWidget);
      expect(page, findsOneWidget);
      // A place that is only on the public map has no page here.
      await show(tester, 'Кафе');
      expect(find.text('Кафе'), findsOneWidget);
      expect(page, findsNothing);
    });

    testWidgets('a point without a name stays as it was', (tester) async {
      await show(tester, null);
      expect(find.text('Байршил'), findsOneWidget);
      expect(page, findsNothing);
      // A name nobody has registered is shown as it was sent.
      await show(tester, 'Манай гэр');
      expect(find.text('Манай гэр'), findsOneWidget);
      expect(page, findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
