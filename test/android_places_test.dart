import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart' show Geolocator;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:night_owl_ub/features/discovery/services/discovery_service.dart';
import 'package:night_owl_ub/features/events/providers/event_provider.dart';
import 'package:night_owl_ub/features/events/providers/featured_events_provider.dart';
import 'package:night_owl_ub/features/map/services/location_service.dart';
import 'package:night_owl_ub/features/map/services/place_reviews.dart';
import 'package:night_owl_ub/features/map/widgets/location_picker.dart';
import 'package:night_owl_ub/features/map/widgets/map_tiles.dart';
import 'package:night_owl_ub/features/map/widgets/venue_map_view.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// What the places do on an Android phone that the other tests of the map do
/// not look at.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SupabaseClient server(http.Client transport) {
    final client = SupabaseClient('https://example.test', 'fixture-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: transport);
    // Not waited for: made under the clock of a widget test it never ends.
    addTearDown(() => unawaited(client.dispose()));
    return client;
  }

  testWidgets('a server that never answers is given up', (tester) async {
    final client =
        server(MockClient((_) => Completer<http.Response>().future));
    final discovery = DiscoveryService(client: client);
    final events = EventService(client: client);
    final asked = <Future<Object?>>[
      discovery.creators(),
      discovery.collections('somebody'),
      discovery.venue('osm:node:1'),
      discovery.venuePosts(['osm:node:1']),
      discovery.catalog(),
      PlaceReviewService(client).load((id: 'osm:node:1')),
      events.loadUpcoming(),
      events.venueOf('event'),
      EventFeatureService(client: client).loadFeatured(),
    ];
    final errors = <Object>[];
    for (final answer in asked) {
      unawaited(answer.then<void>((_) {}, onError: errors.add));
    }
    await tester.pump(const Duration(seconds: 16));
    expect(errors, hasLength(asked.length));
    expect(errors, everyElement(isA<TimeoutException>()));
  });

  test('the address of a request does not say where the person is', () async {
    final sent = <Uri>[];
    final client = server(MockClient((request) async {
      sent.add(request.url);
      return http.Response(
          jsonEncode([
            {'ref': 'a', 'name': 'A', 'lat': 47.909, 'lng': 106.907}
          ]),
          200,
          headers: {'content-type': 'application/json'},
          request: request);
    }));
    final near =
        await DiscoveryService(client: client).near(47.90874, 106.90743);
    for (final (side, middle) in [('lat', 47.909), ('lng', 106.907)]) {
      final edges = [
        for (final edge in sent.single.queryParametersAll[side]!)
          double.parse(edge.substring('gte.'.length))
      ];
      expect((edges.first + edges.last) / 2, closeTo(middle, 1e-6));
    }
    // The phone measures from the exact place all the same.
    expect(near.single['metres'], closeTo(43, 3));
  });

  testWidgets('a picture of the map whose connection broke is asked for again',
      (tester) async {
    final tile = Uri.parse('https://example.test/1.png');
    var asked = 0;
    final client = tileClient(MockClient.streaming((_, __) async {
      asked++;
      return http.StreamedResponse(
          asked == 1
              ? Stream.error(http.ClientException(
                  'Connection closed while receiving data'))
              : Stream.value([1, 2]),
          200);
    }));
    http.Response? arrived;
    unawaited(client.get(tile).then((answer) => arrived = answer));
    await tester.pump(const Duration(seconds: 1));
    expect(asked, 2);
    expect(arrived?.bodyBytes, [1, 2]);

    // Lost for good it is an error, in words flutter_map does not take for a
    // tile that nobody wants any more.
    Object? error;
    unawaited(tileClient(MockClient((_) async => throw http.ClientException(
            'Connection closed before full header was received')))
        .get(tile)
        .then<void>((_) {}, onError: (Object e) => error = e));
    await tester.pump(const Duration(seconds: 5));
    expect(error, isA<http.ClientException>());
    expect('$error', isNot(contains('closed')));
  });

  for (final (name, page) in const <(String, Widget)>[
    (
      'the big map',
      Scaffold(body: GoogleMapView(lat: 47.9188, lng: 106.9176))
    ),
    ('the map that chooses a place', LocationPickerScreen()),
  ]) {
    testWidgets('$name does not leap after a flick with the animations off',
        (tester) async {
      await tester.pumpWidget(ProviderScope(
          child: MaterialApp(
              builder: (context, child) => MediaQuery(
                  data:
                      MediaQuery.of(context).copyWith(disableAnimations: true),
                  child: child!),
              home: page)));
      await tester.pumpAndSettle();
      final map = find.byType(FlutterMap);
      MapCamera camera() =>
          tester.widget<FlutterMap>(map).mapController!.camera;
      final before = camera().center;
      await tester.fling(map, const Offset(-200, 0), 2000);
      await tester.pumpAndSettle();
      final moved = camera().projectAtZoom(camera().center).dx -
          camera().projectAtZoom(before).dx;
      // As far as the finger went, and not a whole screen on top.
      expect(moved, inInclusiveRange(100, 260));
    });
  }

  group('where the phone is', () {
    const phone = MethodChannel('flutter.baseflow.com/geolocator');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> asked;
    late Map<String, Object? Function(MethodCall call)> answers;
    Iterable<String> names() => asked.map((call) => call.method);

    Map<String, Object> at(double lat,
            {Duration ago = Duration.zero, double accuracy = 12}) =>
        {
          'latitude': lat,
          'longitude': 106.9,
          'accuracy': accuracy,
          'timestamp':
              DateTime.now().subtract(ago).millisecondsSinceEpoch,
        };
    Never off() => throw PlatformException(code: 'LOCATION_SERVICES_DISABLED');

    setUp(() {
      asked = [];
      answers = {'checkPermission': (_) => 2}; // while the app is used
      messenger.setMockMethodCallHandler(phone, (call) async {
        asked.add(call);
        return answers[call.method]?.call(call);
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(phone, null));

    test('who has not allowed it is asked for nothing else', () async {
      answers['checkPermission'] = (_) => 0;
      expect(await LocationService.ifAllowed(), isNull);
      expect(names(), ['checkPermission']);
    });

    test('by itself it is read without the question of Google', () async {
      answers
        ..['getLastKnownPosition'] =
            ((_) => at(47.1, ago: const Duration(hours: 1)))
        ..['getCurrentPosition'] = (_) => at(47.2);
      expect(await LocationService.ifAllowed(),
          (latitude: 47.2, longitude: 106.9, rough: false));
      expect((asked.last.arguments as Map)['forceLocationManager'], isTrue);

      // A place of a moment ago is enough.
      asked.clear();
      answers['getLastKnownPosition'] = (_) => at(47.3);
      expect((await LocationService.ifAllowed())!.latitude, 47.3);
      expect(names(), ['checkPermission', 'getLastKnownPosition']);
    });

    test('an approximate place and an old one do not pass for exact', () async {
      answers['getCurrentPosition'] = (_) => at(47.2, accuracy: 1800);
      expect((await LocationService.current()).rough, isTrue);
      answers
        ..['getCurrentPosition'] =
            ((_) => throw PlatformException(code: 'LOCATION_UPDATE_FAILURE'))
        ..['getLastKnownPosition'] =
            (_) => at(47.1, ago: const Duration(hours: 1));
      expect(await LocationService.current(),
          (latitude: 47.1, longitude: 106.9, rough: true));
    });

    test('switched off, the failure knows the page that switches it on',
        () async {
      answers['getCurrentPosition'] = (_) => off();
      await expectLater(
          LocationService.current(),
          throwsA(isA<LocationFailure>().having((failure) => failure.settings,
              'settings', Geolocator.openLocationSettings)));
    });

    // The last one: what was answered holds until the app starts again.
    test('after a "no" the phone finds it by itself and does not ask again',
        () async {
      answers['getCurrentPosition'] = (call) =>
          (call.arguments as Map)['forceLocationManager'] == true
              ? at(47.2)
              : off();
      for (final times in [2, 1]) {
        asked.clear();
        expect((await LocationService.current()).latitude, 47.2);
        expect(names().where((name) => name == 'getCurrentPosition'),
            hasLength(times));
      }
    });
  });
}
