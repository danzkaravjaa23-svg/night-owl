import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/map/providers/venue_provider.dart';
import 'package:night_owl_ub/features/map/screens/explore_screen.dart';
import 'package:night_owl_ub/features/map/screens/map_screen.dart';
import 'package:night_owl_ub/features/map/screens/venue_reviews_screen.dart';
import 'package:night_owl_ub/features/map/widgets/venue_information_sheet.dart';
import 'package:night_owl_ub/models/venue.dart';

import 'support/venue_finders.dart';
/// Drag-handle shaped boxes inside the open sheet: 4 px tall, 30-48 px wide,
/// rounded. The theme's handle (36×4) counts, and so would a hand-drawn one
/// (DS-02: a sheet must show exactly one).
int sheetHandleCount(WidgetTester tester) => find
        .descendant(
            of: find.byType(BottomSheet),
            matching: find.byWidgetPredicate((widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).borderRadius != null))
        .evaluate()
        .where((element) {
      final box = element.renderObject;
      return box is RenderBox &&
          box.hasSize &&
          box.size.height == 4 &&
          box.size.width >= 30 &&
          box.size.width <= 48;
    }).length;

Venue catalogVenue(
        {String name = 'Бодит кафе',
        String? website = 'https://cafe.example.test/menu'}) =>
    Venue(
      id: 'osm:node:123',
      name: name,
      type: 'cafe',
      lat: 47.918,
      lng: 106.919,
      createdAt: DateTime.utc(2026, 10, 5),
      communityEnabled: false,
      address: 'Улаанбаатар, Энхтайваны өргөн чөлөө',
      phone: '+976 1234 5678',
      sourceLabel: 'OpenStreetMap',
      sourceUrl: 'https://www.openstreetmap.org/node/123',
      sourceRetrievedAt: DateTime.utc(2026, 10, 5),
      sourceOpeningHours: 'Mo-Su 09:00-23:00',
      websiteUrl: website,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  test('public Google Maps search uses place name/address, no user position',
      () {
    final url = venueGoogleMapsUrl(catalogVenue());
    expect(url.scheme, 'https');
    expect(url.host, 'www.google.com');
    expect(url.queryParameters['api'], '1');
    expect(url.queryParameters['query'], contains('Бодит кафе'));
    expect(url.queryParameters['query'], contains('Энхтайваны'));
    expect(url.queryParameters.containsKey('origin'), isFalse);
    expect(
        venueGoogleMapsUrl(catalogVenue(name: '🌃' * 1500)).toString().length,
        lessThan(2048));
  });

  test(
      'website/phone reject unsupported schemes, credentials and injected numbers',
      () {
    for (final value in [
      'javascript:alert(1)',
      'data:text/html,hello',
      'https://user:pass@example.test',
      'file:///tmp/test',
      ''
    ]) {
      expect(venueWebsiteUrl(value), isNull);
    }
    expect(venueWebsiteUrl('https://cafe.example.test/menu')!.host,
        'cafe.example.test');
    expect(venuePhoneUrl('+976 (1234) 5678; +976 8765 4321').toString(),
        'tel:+97612345678');
    for (final value in [
      '12',
      '+97612345?x=1',
      'javascript:12345',
      '1234567890123456'
    ]) {
      expect(venuePhoneUrl(value), isNull);
    }
  });

  testWidgets('owned schedule wins over older public source schedule',
      (tester) async {
    final venue = Venue(
      id: '00000000-0000-4000-8000-000000000001',
      name: 'Owned Pub',
      type: 'pub',
      createdAt: DateTime.utc(2026),
      openTime: '21:00',
      closeTime: '05:00',
      openingHours: const {'fri': '20:00-04:00', 'mon': '18:00-01:00'},
      sourceOpeningHours: 'Mo-Su 09:00-23:00',
      sourceLabel: 'OpenStreetMap',
    );
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(body: VenueInformationSheet(venue: venue))));
    await tester.pumpAndSettle();
    expect(find.text('Газрын бүртгэлийн цаг'), findsOneWidget);
    expect(
        find.text('Даваа: 18:00-01:00\nБаасан: 20:00-04:00'), findsOneWidget);
    expect(find.text('Mo-Su 09:00-23:00'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
        'catalog sheet supports 320px large text and failed link retry in $brightness',
        (tester) async {
      final theme =
          brightness == Brightness.dark ? AppTheme.dark : AppTheme.light;
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final calls = <Uri>[];
      await tester.pumpWidget(MaterialApp(
          theme: theme,
          home: MediaQuery(
            data: const MediaQueryData(
                size: Size(320, 720),
                textScaler: TextScaler.linear(1.4),
                disableAnimations: true),
            child: Scaffold(
                body: VenueInformationSheet(
                    venue: catalogVenue(),
                    openUri: (uri) async {
                      calls.add(uri);
                      return calls.length > 1;
                    })),
          )));
      await tester.pumpAndSettle();
      expect(find.text('Бодит кафе'), findsOneWidget);
      expect(find.text('Үнэлгээ хараахан алга'), findsNothing);
      await tester.ensureVisible(find.text('Google Maps-д харах'));
      await tester.tap(find.text('Google Maps-д харах'));
      await tester.pumpAndSettle();
      expect(calls.single, venueGoogleMapsUrl(catalogVenue()));
      expect(
          find.text('Холбоос нээгдсэнгүй. Дахин оролдоорой.'), findsOneWidget);
      await tester.tap(find.text('Google Maps-д харах'));
      await tester.pumpAndSettle();
      expect(calls.length, 2);
      expect(find.text('Холбоос нээгдсэнгүй. Дахин оролдоорой.'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets(
        '320px large-text catalog opens public information without community queries in $brightness',
        (tester) async {
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // No Supabase singleton is initialized: any community query would fail.
      await tester.pumpWidget(ProviderScope(
          overrides: [
            sessionUserIdProvider.overrideWithValue(null),
            venuesProvider.overrideWith((_) async => [catalogVenue()]),
          ],
          child: MaterialApp(
            theme:
                brightness == Brightness.dark ? AppTheme.dark : AppTheme.light,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.5),
                  disableAnimations: true),
              child: child!,
            ),
            home: const ExploreScreen(),
          )));
      await tester.pumpAndSettle();
      await tester.tap(venueTextOutsidePins('Бодит кафе'));
      await tester.pumpAndSettle();
      expect(find.byType(VenueInformationSheet), findsOneWidget);
      expect(find.text('Google Maps-д харах'), findsOneWidget);
      // showAppSheet: the theme's handle only, no hand-drawn second one.
      expect(sheetHandleCount(tester), 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('fallback retry stays reachable on a short phone with large text',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var retried = 0;
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue(null),
          venuesProvider.overrideWith((_) async => [catalogVenue()]),
          venueCatalogStatusProvider.overrideWith((_) =>
              const VenueCatalogStatus(
                  communityUnavailable: true, supplementalCount: 1)),
          refreshVenueCatalogProvider.overrideWith((_) => () {
                retried++;
              }),
        ],
        child: MaterialApp(
          theme: AppTheme.dark,
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.5),
                  disableAnimations: true),
              child: child!),
          home: const ExploreScreen(),
        )));
    await tester.pumpAndSettle();
    expect(
        find.textContaining('Сервертэй холбогдож чадсангүй'), findsOneWidget);
    expect(find.text('Чиглэл авах'), findsNothing);
    await tester.tap(find.descendant(
        of: find.byType(MapScreen), matching: find.text('Дахин оролдох')));
    await tester.pumpAndSettle();
    expect(retried, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  group('venue page', () {
    const account = '10000000-0000-4000-8000-000000000003';
    const venueId = '20000000-0000-4000-8000-000000000003';
    late http.Client transport;
    final requests = <http.Request>[];
    var reviewsFail = false, venuesFail = false;

    http.Response json(http.Request request, Object? body,
            [int status = 200]) =>
        http.Response(jsonEncode(body), status,
            request: request, headers: {'content-type': 'application/json'});

    setUp(() async {
      requests.clear();
      reviewsFail = venuesFail = false;
      transport = MockClient((request) async {
        requests.add(request);
        if (request.url.path.endsWith('/venues')) {
          if (venuesFail) {
            return json(
                request, {'code': 'XX000', 'message': 'Read failed'}, 400);
          }
          return json(request, [
            {
              'id': venueId,
              'name': 'Fixture lounge',
              'venue_type': 'lounge',
              'district': 'Сүхбаатар',
              'rating': 0,
              'review_count': 0,
            }
          ]);
        }
        if (request.url.path.endsWith('/venue_reviews')) {
          return reviewsFail
              ? json(request, {'code': 'XX000', 'message': 'Read failed'}, 400)
              : json(request, [
                  {
                    'id': '30000000-0000-4000-8000-000000000003',
                    'user_id': account,
                    'rating': 4,
                    'comment': 'Өмнөх үг минь',
                    'created_at': '2026-12-01T00:00:00Z',
                    'profiles': {'username': 'me'},
                  }
                ]);
        }
        return json(request, []);
      });
      await Supabase.initialize(
          url: 'https://venue-page.example.test',
          anonKey: 'fixture-public-key',
          debug: false,
          authOptions: const FlutterAuthClientOptions(
              autoRefreshToken: false,
              detectSessionInUri: false,
              localStorage: EmptyLocalStorage()),
          httpClient: transport);
    });

    tearDown(() async {
      await Supabase.instance.dispose();
      transport.close();
    });

    Future<void> openPage(WidgetTester tester, {double scale = 1}) async {
      await tester.pumpWidget(ProviderScope(
          overrides: [
            sessionUserIdProvider.overrideWithValue(account),
            venuesProvider.overrideWith((_) async => <Venue>[]),
          ],
          child: MaterialApp(
              theme: AppTheme.dark,
              builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                      disableAnimations: true,
                      textScaler: TextScaler.linear(scale)),
                  child: child!),
              home: const VenueDetailScreen(venueId: venueId))));
      await tester.pumpAndSettle();
    }

    testWidgets('asks for the events in UTC, the next one first',
        (tester) async {
      await openPage(tester);
      final asked = requests
          .singleWhere((request) => request.url.path.endsWith('/events'))
          .url
          .queryParameters;
      // Without the zone the server takes the phone's evening for UTC, and
      // tonight's event is gone five hours before it starts.
      expect(asked['starts_at'], allOf(startsWith('gte.'), endsWith('Z')));
      expect(asked['order'], startsWith('starts_at.asc'));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a page that is there stays when it cannot be loaded again',
        (tester) async {
      await openPage(tester);
      expect(find.text('Fixture lounge'), findsOneWidget);
      venuesFail = true;
      await tester
          .widget<RefreshIndicator>(find.byType(RefreshIndicator))
          .onRefresh();
      await tester.pumpAndSettle();
      expect(find.text('Fixture lounge'), findsOneWidget);
      expect(find.text('Шинэчилж чадсангүй'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('very large text leaves the way to all reviews on the page',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await openPage(tester, scale: 2);
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.text('Бүгд →')).right, lessThan(360));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a failed load of the reviews never says that there are none',
        (tester) async {
      reviewsFail = true;
      await openPage(tester);
      expect(find.text('Сэтгэгдлүүдийг харах'), findsOneWidget);
      expect(find.textContaining('Сэтгэгдэл байхгүй'), findsNothing);
      await tester.ensureVisible(find.text('Үнэлгээ'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Үнэлгээ'));
      await tester.pumpAndSettle();
      expect(sheetHandleCount(tester), 1);
      // What could not be read cannot be written over.
      expect(
          tester
              .widget<FilledButton>(
                  find.byKey(const ValueKey('place-review-write')))
              .onPressed,
          isNull);

      reviewsFail = false;
      await tester.tap(find.text('Ачаалж чадсангүй. Дахин оролдох'));
      await tester.pumpAndSettle();
      expect(find.text('Миний сэтгэгдлийг засах'), findsOneWidget);
      // In the window, and on the page under it.
      expect(find.text('Өмнөх үг минь'), findsNWidgets(2));
      expect(requests.where((request) => request.method != 'GET'), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
