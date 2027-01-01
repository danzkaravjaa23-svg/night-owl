import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/map/providers/venue_provider.dart';
import 'package:night_owl_ub/features/map/providers/venue_story_activity_provider.dart';
import 'package:night_owl_ub/features/map/screens/map_screen.dart';
import 'package:night_owl_ub/features/map/services/location_service.dart';
import 'package:night_owl_ub/features/map/widgets/venue_map_view.dart';
import 'package:night_owl_ub/features/map/widgets/venue_rhythm_filter.dart';
import 'package:night_owl_ub/models/venue.dart';
import 'package:night_owl_ub/models/venue_story_activity.dart';
import 'package:shared_preferences/shared_preferences.dart';

Venue _venue(String id, {bool located = true, String? name}) => Venue(
    id: id,
    name: name ?? 'Place $id',
    type: 'pub',
    lat: located ? 47.91 + id.codeUnitAt(1) % 7 * .004 : null,
    lng: located ? 106.90 + id.codeUnitAt(1) % 5 * .006 : null,
    createdAt: DateTime(2026));

/// Six places on the map and one that has no position yet.
List<Venue> _places() => [
      for (final id in ['p0', 'p1', 'p2', 'p3', 'p4', 'p5']) _venue(id),
      _venue('p6', located: false),
    ];

Map<String, dynamic> _row(String id, int stories, [int posts = 0]) => {
      'venue_ref': id,
      'story_count': stories,
      'post_count': posts,
      'activity_day': '2026-12-18',
      'next_expiry': '2099-01-01T00:00:00Z',
    };

/// p0 is on fire (16), p1 lively (6), p2 and the place without a position
/// are waking; the other three sleep.
List<Map<String, dynamic>> _rows() =>
    [_row('p0', 12, 4), _row('p1', 6), _row('p2', 2), _row('p6', 1)];

/// The pins of places with a rhythm move for ever, so nothing "settles":
/// give the requests, the sheet-less transitions and the map's delayed
/// fit (450 ms) their time instead.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    LocationService.currentOverride = null;
    LocationService.ifAllowedOverride = null;
  });

  Future<void> open(WidgetTester tester, Future<dynamic> Function() load,
      {Size size = const Size(390, 844),
      List<Venue>? places,
      Widget Function(Widget map)? around}) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
        overrides: [
          authUserProvider.overrideWith((ref) => const Stream.empty()),
          sessionUserIdProvider.overrideWithValue(null),
          venuesProvider.overrideWith((_) async => places ?? _places()),
          venueStoryActivityLoaderProvider.overrideWithValue(load),
        ],
        child: MaterialApp(
            theme: AppTheme.dark,
            home: (around ?? (map) => map)(const MapScreen(embedded: true)))));
    await settle(tester);
  }

  List<String> pins(WidgetTester tester) => [
        for (final pin in jsonDecode(tester
            .widget<GoogleMapView>(find.byType(GoogleMapView))
            .markersJson) as List)
          pin['id'] as String
      ];

  Finder chip(VenueStoryLevel level) =>
      find.byKey(ValueKey('rhythm-${level.name}'));

  /// The row scrolls sideways: bring the chip in, then tap it.
  Future<void> tapChip(WidgetTester tester, VenueStoryLevel level) async {
    await tester.ensureVisible(chip(level));
    await tester.pump();
    await tester.tap(chip(level));
    await settle(tester);
  }

  String countOn(WidgetTester tester, VenueStoryLevel level) => tester
      .widgetList<Text>(
          find.descendant(of: chip(level), matching: find.byType(Text)))
      .last
      .data!;

  testWidgets(
      'the map says how many places are at each level, and a tap '
      'keeps only those', (tester) async {
    await open(tester, () async => _rows());
    expect(pins(tester), hasLength(6));
    // The liveliest first; only places the map can show are counted.
    expect(countOn(tester, VenueStoryLevel.onFire), '1');
    expect(countOn(tester, VenueStoryLevel.lively), '1');
    expect(countOn(tester, VenueStoryLevel.waking), '1');
    expect(tester.getTopLeft(chip(VenueStoryLevel.onFire)).dx,
        lessThan(tester.getTopLeft(chip(VenueStoryLevel.lively)).dx));

    await tapChip(tester, VenueStoryLevel.onFire);
    expect(pins(tester), ['p0']);
    expect(
        tester
            .widget<VenueRhythmFilter>(find.byType(VenueRhythmFilter))
            .selected,
        VenueStoryLevel.onFire);
    // It is the one place on fire, so its card opens. The row would lie on
    // that place's pin: only the chosen level stays, to be seen and let go.
    expect(find.byKey(const ValueKey('selected-venue-card')), findsOneWidget);
    expect(chip(VenueStoryLevel.onFire), findsOneWidget);
    expect(chip(VenueStoryLevel.lively), findsNothing);
    expect(find.byTooltip('Газрын хэмнэлийн 4 түвшин'), findsNothing);

    // Tapped again, the chosen level lets go: every place and level is back.
    await tapChip(tester, VenueStoryLevel.onFire);
    expect(pins(tester), hasLength(6));
    expect(find.byKey(const ValueKey('selected-venue-card')), findsNothing);
    expect(countOn(tester, VenueStoryLevel.lively), '1');
    await tapChip(tester, VenueStoryLevel.lively);
    expect(pins(tester), ['p1']);
  });

  testWidgets(
      'with several places at a level the row stays whole until a card opens',
      (tester) async {
    await open(tester, () async => [_row('p0', 16), _row('p1', 20)]);
    await tapChip(tester, VenueStoryLevel.onFire);
    expect(pins(tester), ['p0', 'p1']);
    expect(find.byKey(const ValueKey('selected-venue-card')), findsNothing);
    // The counts of the other levels stay: they are what a tap would show.
    expect(countOn(tester, VenueStoryLevel.sleeping), '4');

    // Another level replaces the chosen one in one tap.
    await tapChip(tester, VenueStoryLevel.sleeping);
    expect(pins(tester), ['p2', 'p3', 'p4', 'p5']);
    await tapChip(tester, VenueStoryLevel.sleeping);
    expect(pins(tester), hasLength(6));
  });

  testWidgets(
      'in a page that keeps its scroll, the card of the one place found '
      'opens at its top after the chips were scrolled', (tester) async {
    // As in the Places tab: the map sits in a page whose scroll has a key.
    await open(tester, () async => _rows(),
        around: (map) => SingleChildScrollView(
            key: const PageStorageKey('page'),
            child: SizedBox(height: 470, child: map)));
    await tester.drag(find.byType(VenueRhythmFilter), const Offset(-160, 0));
    await settle(tester);
    final row = tester.state<ScrollableState>(find
        .descendant(
            of: find.byType(VenueRhythmFilter),
            matching: find.byType(Scrollable))
        .first);
    expect(row.position.pixels, greaterThan(0));

    // One place is waking, so its card opens by itself.
    await tapChip(tester, VenueStoryLevel.waking);
    expect(pins(tester), ['p2']);
    final card = tester.state<ScrollableState>(find
        .descendant(
            of: find.byKey(const ValueKey('selected-venue-card')),
            matching: find.byType(Scrollable))
        .first);
    // The card is taller than its room here, so it could be scrolled; it
    // must not start where the row of chips had been left.
    expect(card.position.maxScrollExtent, greaterThan(0));
    expect(card.position.pixels, 0);
    expect(find.text('Place p2'), findsWidgets);
  });

  testWidgets('behind another tab the map asks for no rhythm', (tester) async {
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    var asked = 0;
    await open(tester, () async {
      asked++;
      return _rows();
    },
        around: (map) => ValueListenableBuilder<bool>(
            valueListenable: shown,
            builder: (_, on, child) => TickerMode(enabled: on, child: child!),
            child: map));
    expect(asked, 1);
    shown.value = false;
    await tester.pump();
    await tester.pump(const Duration(minutes: 5));
    expect(asked, 1);
    // Seen again it has what is new, and nothing is gone meanwhile.
    shown.value = true;
    await tester.pump();
    expect(countOn(tester, VenueStoryLevel.onFire), '1');
    await settle(tester);
    expect(asked, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a level that no place has says so and keeps every place',
      (tester) async {
    await open(tester, () async => [_row('p1', 6)]);
    expect(countOn(tester, VenueStoryLevel.onFire), '0');
    await tester.tap(chip(VenueStoryLevel.onFire));
    await tester.pump();
    expect(
        find.text('Одоогоор «Галтай» хэмнэлтэй газар алга.'), findsOneWidget);
    expect(pins(tester), hasLength(6));
    expect(
        tester
            .widget<VenueRhythmFilter>(find.byType(VenueRhythmFilter))
            .selected,
        isNull);
  });

  testWidgets('the list keeps the chosen level and shows each rhythm',
      (tester) async {
    await open(tester, () async => _rows());
    await tapChip(tester, VenueStoryLevel.waking);
    await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
    await settle(tester);
    // In the list the place without a position counts too.
    expect(find.text('2 газар'), findsOneWidget);
    expect(countOn(tester, VenueStoryLevel.waking), '2');
    expect(find.text('Place p2'), findsOneWidget);
    expect(find.text('Place p6'), findsOneWidget);
    expect(find.text('Place p0'), findsNothing);
    expect(find.text('Сэрж байна · 2 story · 0 post'), findsOneWidget);

    // The level is changed from the list as well.
    await tapChip(tester, VenueStoryLevel.onFire);
    expect(find.text('1 газар'), findsOneWidget);
    expect(find.text('Галтай · 12 story · 4 post'), findsOneWidget);

    await tapChip(tester, VenueStoryLevel.onFire);
    expect(find.text('7 газар'), findsOneWidget);
    // A sleeping place stays a plain row.
    expect(find.textContaining('Нойрмог ·'), findsNothing);
  });

  testWidgets('a level and a kind of place narrow together', (tester) async {
    await open(tester, () async => _rows());
    await tapChip(tester, VenueStoryLevel.onFire);
    // No club is on fire: the map says so, and the chip is still there to
    // let the level go.
    await tester.tap(find.text('Клуб'));
    await settle(tester);
    expect(pins(tester), isEmpty);
    expect(
        find.text('Одоогоор «Галтай» хэмнэлтэй газар алга.'), findsOneWidget);
    await tapChip(tester, VenueStoryLevel.onFire);
    await tester.tap(find.text('Бүгд'));
    await settle(tester);
    expect(pins(tester), hasLength(6));
  });

  testWidgets('karaoke and live music are found by the name of a place too',
      (tester) async {
    // All of them pubs, as OpenStreetMap lists most karaoke places.
    await open(tester, () async => _rows(),
        size: const Size(900, 844),
        places: [
          _venue('p0', name: 'Queen Караоке'),
          _venue('p1', name: 'Fat Cat Jazz Club'),
          _venue('p2', name: 'Green live'),
          _venue('p3', name: 'Grand Pub'),
        ]);
    await tester.tap(find.text('Караоке'));
    await settle(tester);
    expect(pins(tester), ['p0']);
    await tester.tap(find.text('Амьд хөгжим'));
    await settle(tester);
    expect(pins(tester), ['p1']);
    await tester.tap(find.text('Бар'));
    await settle(tester);
    expect(pins(tester), ['p0', 'p1', 'p2', 'p3']);
  });

  testWidgets('while the rhythm is unknown no level is kept', (tester) async {
    var fail = false;
    final second = Completer<dynamic>();
    var calls = 0;
    await open(tester, () {
      calls++;
      if (fail) return Future<dynamic>.error(StateError('offline'));
      return calls == 1 ? Future<dynamic>.value(_rows()) : second.future;
    });
    await tapChip(tester, VenueStoryLevel.onFire);
    expect(pins(tester), ['p0']);

    // The provider's own refresh keeps what it showed: nothing blinks.
    final container =
        ProviderScope.containerOf(tester.element(find.byType(MapScreen)));
    container.invalidate(venueStoryActivityProvider);
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
    expect(pins(tester), ['p0']);
    expect(find.byType(VenueRhythmFilter), findsOneWidget);

    // A request that fails hides the levels and shows every place, with
    // the old "try again" chip.
    fail = true;
    second.completeError(StateError('offline'));
    await settle(tester);
    expect(find.byType(VenueRhythmFilter), findsNothing);
    expect(find.text('Идэвх шинэчлэх'), findsOneWidget);
    expect(pins(tester), hasLength(6));

    // Once it is known again the chosen level is back.
    fail = false;
    calls = 0;
    await tester.tap(find.text('Идэвх шинэчлэх'));
    await settle(tester);
    expect(pins(tester), ['p0']);
  });

  testWidgets('the chips end before the zoom buttons, and the row goes on',
      (tester) async {
    await open(tester, () async => _rows(), size: const Size(320, 640));
    final row = tester.getRect(find.byType(VenueRhythmFilter));
    final zoom = tester.getRect(find.byTooltip('Томруулах'));
    expect(row.right, lessThanOrEqualTo(zoom.left));
    expect(tester.takeException(), isNull);
    // The liveliest level is whole; the last one is past the edge, and the
    // explanation of the levels is at the row's end.
    expect(tester.getRect(chip(VenueStoryLevel.onFire)).right,
        lessThan(row.right));
    expect(tester.getRect(chip(VenueStoryLevel.sleeping)).left,
        greaterThan(row.right));
    await tester.ensureVisible(find.byTooltip('Газрын хэмнэлийн 4 түвшин'));
    await tester.pump();
    await tester.tap(find.byTooltip('Газрын хэмнэлийн 4 түвшин'));
    await settle(tester);
    expect(find.text('Газрын хэмнэл'), findsOneWidget);
    expect(find.text('15+ идэвх'), findsOneWidget);
    // Every chip is a full touch target.
    expect(tester.getSize(chip(VenueStoryLevel.onFire)).height,
        greaterThanOrEqualTo(44));
  });
}
