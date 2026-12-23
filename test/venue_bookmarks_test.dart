import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:night_owl_ub/core/theme/app_colors.dart';
import 'package:night_owl_ub/core/theme/app_theme.dart';
import 'package:night_owl_ub/core/widgets/app_header.dart';
import 'package:night_owl_ub/core/widgets/sculpted_icon.dart';
import 'package:night_owl_ub/features/auth/providers/auth_provider.dart';
import 'package:night_owl_ub/features/discovery/services/discovery_service.dart';
import 'package:night_owl_ub/features/map/providers/venue_provider.dart';
import 'package:night_owl_ub/features/map/providers/venue_bookmarks_provider.dart';
import 'package:night_owl_ub/features/map/screens/explore_screen.dart';
import 'package:night_owl_ub/features/map/screens/map_screen.dart';
import 'package:night_owl_ub/features/map/widgets/venue_map_view.dart';
import 'package:night_owl_ub/models/venue.dart';

import 'support/venue_finders.dart';

class _PendingBookmarksBackend extends DiscoveryService {
  final Future<Set<String>> Function() read;
  _PendingBookmarksBackend(this.read)
      : super(
            client: SupabaseClient(
                'https://bookmarks-fixture.example.test', 'fixture-key',
                authOptions: const AuthClientOptions(autoRefreshToken: false)));
  @override
  String get me => 'test-account';
  @override
  Future<Set<String>> savedVenues() => read();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('saved venues persist and restore for the same account', () async {
    final first = VenueBookmarksNotifier('one');
    await first.ready;
    await first.toggle('venue-b');
    await first.toggle('venue-a');
    expect(first.state.valueOrNull, {'venue-a', 'venue-b'});
    first.dispose();
    final restored = VenueBookmarksNotifier('one');
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.state.valueOrNull, {'venue-a', 'venue-b'});
    await restored.toggle('venue-a');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(restored.storageKey), ['venue-b']);
  });

  test(
      'changing accounts or using a guest never shows another account bookmarks',
      () async {
    SharedPreferences.setMockInitialValues({
      'venue_bookmarks.one': ['private-place']
    });
    final one = VenueBookmarksNotifier('one');
    final two = VenueBookmarksNotifier('two');
    final guest = VenueBookmarksNotifier(null);
    addTearDown(() {
      one.dispose();
      two.dispose();
      guest.dispose();
    });
    await Future.wait([one.ready, two.ready, guest.ready]);
    expect(one.state.valueOrNull, {'private-place'});
    expect(two.state.valueOrNull, isEmpty);
    expect(guest.state.valueOrNull, isEmpty);
    await two.toggle('another-place');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(one.storageKey), ['private-place']);
    expect(prefs.getStringList(two.storageKey), ['another-place']);
  });

  test('rapid concurrent saves cannot silently undo a bookmark', () async {
    final bookmarks = VenueBookmarksNotifier('one');
    addTearDown(bookmarks.dispose);
    await bookmarks.ready;
    final pending = bookmarks.toggle('venue');
    await expectLater(bookmarks.toggle('venue'), throwsStateError);
    await pending;
    expect(bookmarks.state.valueOrNull, {'venue'});
  });

  test('a late load or save is safe after bookmarks are disposed', () async {
    final bookmarks = VenueBookmarksNotifier('one');
    bookmarks.dispose();
    await bookmarks.ready;
    await bookmarks.toggle('late-venue');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('venue_bookmarks.one'), isFalse);
  });

  test('unreadable stored bookmarks are not replaced by an empty save',
      () async {
    SharedPreferences.setMockInitialValues(
        {'venue_bookmarks.one': 'damaged-storage'});
    final bookmarks = VenueBookmarksNotifier('one');
    addTearDown(bookmarks.dispose);
    await bookmarks.ready;
    expect(bookmarks.state.hasError, isTrue);
    await expectLater(bookmarks.toggle('new-place'), throwsStateError);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(bookmarks.storageKey), 'damaged-storage');
  });

  test('a place comes off the list under every id it was saved with', () async {
    final bookmarks = VenueBookmarksNotifier('one');
    addTearDown(bookmarks.dispose);
    await bookmarks.ready;
    await bookmarks.toggle('osm:node:1');
    await bookmarks.toggle('registered');
    await bookmarks.toggle('other');
    await bookmarks.toggle('registered', aliases: ['osm:node:1']);
    expect(bookmarks.state.valueOrNull, {'other'});
    await bookmarks.toggle('registered', aliases: ['osm:node:1']);
    expect(bookmarks.state.valueOrNull, {'other', 'registered'});
  });

  for (final listView in [false, true]) {
    testWidgets(
        'Saved ${listView ? 'list' : 'map'} distinguishes loading and failure from empty, and retries',
        (tester) async {
      var pending = Completer<Set<String>>();
      var reads = 0;
      final backend =
          (await tester.runAsync(() async => _PendingBookmarksBackend(() {
                reads++;
                return pending.future;
              })))!;
      addTearDown(() => tester.runAsync(backend.client.dispose));
      tester.view.physicalSize = const Size(320, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final saved = Venue(
          id: 'saved-place',
          name: 'Saved fixture venue',
          type: 'pub',
          lat: 47.9152,
          lng: 106.9174,
          createdAt: DateTime(2026));
      final other = Venue(
          id: 'other-place',
          name: 'Other fixture venue',
          type: 'pub',
          lat: 47.919,
          lng: 106.919,
          createdAt: DateTime(2026));
      await tester.pumpWidget(ProviderScope(
          overrides: [
            sessionUserIdProvider.overrideWithValue('test-account'),
            venuesProvider.overrideWith((ref) async => [saved, other]),
            venueBookmarksProvider.overrideWith((ref) =>
                VenueBookmarksNotifier('test-account', backend: backend)),
          ],
          child: MaterialApp(
              theme: AppTheme.dark,
              builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                      disableAnimations: true,
                      textScaler: const TextScaler.linear(1.5)),
                  child: child!),
              home: const MapScreen(embedded: true))));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final retainedMap = tester.state(find.byType(GoogleMapView));
      if (listView) {
        await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
        await tester.pump(const Duration(milliseconds: 500));
      }
      final filterScroll = find.descendant(
          of: find.byWidgetPredicate((widget) =>
              widget is ListView && widget.scrollDirection == Axis.horizontal),
          matching: find.byType(Scrollable));
      await tester.scrollUntilVisible(find.text('Хадгалсан'), 300,
          scrollable: filterScroll);
      await tester.tap(find.text('Хадгалсан'));
      await tester.pump();
      expect(reads, 1);
      expect(find.text('Хадгалсан газруудыг уншиж байна…'), findsOneWidget);
      expect(find.text('Хайлтад тохирох газар алга.'), findsNothing);
      expect(find.text('0 газар'), findsNothing);

      pending.completeError(StateError('Fixture network unavailable'));
      await tester.pumpAndSettle();
      expect(
          find.text('Хадгалсан газруудыг ачаалж чадсангүй.'), findsOneWidget);
      expect(find.text('Хайлтад тохирох газар алга.'), findsNothing);
      expect(find.text('0 газар'), findsNothing);
      pending = Completer<Set<String>>();
      await tester.tap(find.text('Дахин оролдох'));
      await tester.pump();
      expect(reads, 2);
      expect(find.text('Хадгалсан газруудыг уншиж байна…'), findsOneWidget);
      pending.complete({'saved-place'});
      await tester.pumpAndSettle();
      expect(venueTextOutsidePins('Saved fixture venue'), findsOneWidget);
      expect(find.text('Other fixture venue'), findsNothing);
      expect(find.text('Хадгалсан газруудыг ачаалж чадсангүй.'), findsNothing);
      expect(find.text('Хайлтад тохирох газар алга.'), findsNothing);
      expect(tester.state(find.byType(GoogleMapView, skipOffstage: false)),
          same(retainedMap));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
      'Saved filter may show empty only after bookmarks load successfully',
      (tester) async {
    final pending = Completer<Set<String>>();
    final backend = (await tester
        .runAsync(() async => _PendingBookmarksBackend(() => pending.future)))!;
    addTearDown(() => tester.runAsync(backend.client.dispose));
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue('test-account'),
          venuesProvider.overrideWith((ref) async => [
                Venue(
                    id: 'place',
                    name: 'Fixture venue',
                    type: 'pub',
                    lat: 47.9152,
                    lng: 106.9174,
                    createdAt: DateTime(2026))
              ]),
          venueBookmarksProvider.overrideWith((ref) =>
              VenueBookmarksNotifier('test-account', backend: backend)),
        ],
        child: MaterialApp(
            theme: AppTheme.dark, home: const MapScreen(embedded: true))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final filterScroll = find.descendant(
        of: find.byWidgetPredicate((widget) =>
            widget is ListView && widget.scrollDirection == Axis.horizontal),
        matching: find.byType(Scrollable));
    await tester.scrollUntilVisible(find.text('Хадгалсан'), 300,
        scrollable: filterScroll);
    await tester.tap(find.text('Хадгалсан'));
    await tester.pump();
    expect(find.text('Хайлтад тохирох газар алга.'), findsNothing);
    pending.complete({});
    await tester.pumpAndSettle();
    expect(find.text('Хайлтад тохирох газар алга.'), findsOneWidget);
    expect(find.text('Хадгалсан газруудыг уншиж байна…'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  Future<void> pumpExplore(WidgetTester tester, List<Venue> venues,
      {bool dark = true,
      bool disableAnimations = false,
      bool accessibleNavigation = false}) async {
    AppColors.isDarkMode = dark;
    tester.view.physicalSize = const Size(320, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      AppColors.isDarkMode = true;
    });
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue('test-account'),
          venuesProvider.overrideWith((ref) async => venues),
        ],
        child: MaterialApp(
            theme: dark ? AppTheme.dark : AppTheme.light,
            builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                    textScaler: const TextScaler.linear(1.5),
                    disableAnimations: disableAnimations,
                    accessibleNavigation: accessibleNavigation),
                child: child!),
            home: const ExploreScreen())));
    await tester.pumpAndSettle();
  }

  testWidgets('a place saved from the map stays saved once it is registered',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'venue_bookmarks.test-account': ['osm:node:9']
    });
    await pumpExplore(
        tester,
        [
          Venue(
              id: 'registered',
              name: 'Registered venue',
              type: 'pub',
              catalogAliases: const ['osm:node:9'],
              createdAt: DateTime(2026))
        ],
        disableAnimations: true);
    await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Хадгалсан газраас хасах'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Газар хадгалах'), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('venue_bookmarks.test-account'), isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final dark in [true, false]) {
    testWidgets(
        'Explore map/list stay readable and functional at 320px in ${dark ? 'night' : 'day'} mode',
        (tester) async {
      final venue = Venue(
          id: 'unlocated',
          name: 'Unlocated test venue',
          type: 'pub',
          createdAt: DateTime(2026));
      await pumpExplore(tester, [venue], dark: dark);
      expect(find.byType(GoogleMapView), findsOneWidget);
      expect(
          tester
              .widget<Scaffold>(find
                  .descendant(
                      of: find.byType(MapScreen),
                      matching: find.byType(Scaffold))
                  .first)
              .backgroundColor,
          dark ? AppColors.bgBaseDark : AppColors.bgBaseLight);
      expect(tester.widget<Text>(find.text('Шинэ газар нээе')).style?.color,
          dark ? AppColors.textPrimaryDark : AppColors.textPrimaryLight);
      final filter = tester
          .widget<ColorFiltered>(find
              .descendant(
                  of: find.byType(GoogleMapView),
                  matching: find.byType(ColorFiltered))
              .first)
          .colorFilter;
      const natural = ColorFilter.mode(Colors.transparent, BlendMode.dst);
      expect(filter, dark ? isNot(equals(natural)) : equals(natural));
      expect(find.byType(SculptedIcon), findsWidgets);
      // DS-06: Explore's actions sit in the shared brand header (Feed's).
      for (final action in [
        'Хүмүүс, шалгасан газрууд',
        'Бүх газрыг жагсаалтаар харах'
      ]) {
        expect(
            find.ancestor(
                of: find.byTooltip(action), matching: find.byType(AppHeader)),
            findsOneWidget);
      }
      expect(find.text('Эдгээр газрын байршил хараахан бүртгэгдээгүй.'),
          findsOneWidget);
      expect(
          tester
              .widget<Text>(
                  find.text('Эдгээр газрын байршил хараахан бүртгэгдээгүй.'))
              .style
              ?.color,
          dark ? AppColors.textPrimaryDark : AppColors.textPrimaryLight);
      await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
      await tester.pumpAndSettle();
      expect(find.text('Unlocated test venue'), findsOneWidget);
      expect(find.text('Байршил нэмэгдээгүй'), findsOneWidget);
      await tester.tap(find.byTooltip('Газар хадгалах'));
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(
          prefs.getStringList('venue_bookmarks.test-account'), ['unlocated']);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'compact venue details expand, reset, save and close at 320px in ${dark ? 'night' : 'day'} mode',
        (tester) async {
      var descriptionRequests = 0;
      await Supabase.initialize(
          url: 'https://example.test',
          anonKey: 'test-only-anon-key',
          debug: false,
          httpClient: MockClient((request) async {
            if (request.url.path.endsWith('/venues')) descriptionRequests++;
            return http.Response(
                '{"description":"An actual test description loaded from the fixture."}',
                200,
                headers: {'content-type': 'application/json'},
                request: request);
          }),
          authOptions: const FlutterAuthClientOptions(
              autoRefreshToken: false,
              detectSessionInUri: false,
              localStorage: EmptyLocalStorage()));
      addTearDown(() async => Supabase.instance.dispose());
      final venue = Venue(
          id: 'located',
          name: 'Long test venue name',
          type: 'pub',
          lat: 47.9152,
          lng: 106.9174,
          address: 'Test address',
          createdAt: DateTime(2026));
      final other = Venue(
          id: 'another',
          name: 'Another test venue',
          type: 'cafe',
          lat: 47.919,
          lng: 106.919,
          sourceLabel: 'OpenStreetMap',
          sourceUrl: 'https://www.openstreetmap.org/node/123',
          websiteUrl: 'https://example.test/venue',
          createdAt: DateTime(2026));
      await pumpExplore(tester, [venue, other], dark: dark);
      // Two places: the map opens clear, with no card of its own choosing.
      expect(find.byKey(const ValueKey('selected-venue-card')), findsNothing);
      await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
      await tester.pumpAndSettle();
      await tester.tap(venueTextOutsidePins('Long test venue name'));
      await tester.pumpAndSettle();
      final mapState = tester.state(find.byType(GoogleMapView));
      final controller =
          tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;
      final cameraCenter = controller.camera.center;
      final cameraZoom = controller.camera.zoom;
      const cardKey = ValueKey('selected-venue-card');
      final collapsedHeight = tester.getSize(find.byKey(cardKey)).height;
      expect(find.text('Үнэлгээ хараахан алга'), findsOneWidget);
      expect(find.byIcon(Icons.verified_rounded), findsNothing);
      expect(find.text('Дэлгэрэнгүй'), findsOneWidget);
      expect(find.text('Мэдээлэл, Google Maps, холбоос'), findsNothing);
      expect(descriptionRequests, 0,
          reason: 'A collapsed summary should not request hidden description.');
      const warning = 'Байршил баталгаажаагүй · очихын өмнө шалгаарай';
      expect(find.text(warning), findsOneWidget);
      expect(
          tester
              .getRect(find.byKey(cardKey))
              .contains(tester.getCenter(find.text(warning))),
          isTrue,
          reason:
              'card=${tester.getRect(find.byKey(cardKey))}; warning=${tester.getRect(find.text(warning))}');
      expect(
          tester
              .widget<Text>(venueTextOutsidePins('Long test venue name'))
              .style
              ?.color,
          dark ? AppColors.textPrimaryDark : AppColors.textPrimaryLight);
      await tester.ensureVisible(find.byTooltip('Газар хадгалах'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Газар хадгалах'));
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('venue_bookmarks.test-account'), ['located']);
      // The real save confirmation covers the bottom of the card while shown.
      // Advance its normal duration before testing the next visible action.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);

      await tester.ensureVisible(find.text('Дэлгэрэнгүй'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Дэлгэрэнгүй'));
      await tester.pumpAndSettle();
      expect(find.text('Хураах'), findsOneWidget);
      expect(find.text('An actual test description loaded from the fixture.'),
          findsOneWidget);
      expect(find.text('Мэдээлэл, Google Maps, холбоос'), findsOneWidget);
      expect(descriptionRequests, 1);
      expect(tester.getSize(find.byKey(cardKey)).height,
          greaterThan(collapsedHeight));
      expect(tester.state(find.byType(GoogleMapView)), same(mapState));
      expect(controller.camera.center, cameraCenter);
      expect(controller.camera.zoom, cameraZoom);

      await tester.ensureVisible(find.text('Хураах'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Хураах'));
      await tester.pumpAndSettle();
      expect(find.text('An actual test description loaded from the fixture.'),
          findsNothing);
      expect(find.text(warning), findsOneWidget);
      expect(tester.getSize(find.byKey(cardKey)).height, collapsedHeight);

      await tester.ensureVisible(find.text('Дэлгэрэнгүй'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Дэлгэрэнгүй'));
      await tester.pumpAndSettle();
      await tester
          .ensureVisible(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Бүх газрыг жагсаалтаар харах'));
      await tester.pumpAndSettle();
      await tester.tap(venueTextOutsidePins('Another test venue'));
      await tester.pumpAndSettle();
      expect(find.text('Дэлгэрэнгүй'), findsOneWidget);
      expect(find.text('Хураах'), findsNothing);
      expect(find.text('Мэдээлэл, Google Maps, холбоос'), findsNothing);
      expect(find.text('Вэбсайт нээх'), findsNothing);
      expect(find.text('Байршлын эх сурвалж'), findsNothing);
      expect(find.text('Байршлын эх сурвалжтай · очихын өмнө шалгаарай'),
          findsOneWidget);
      expect(
          tester.widget<GoogleMapView>(find.byType(GoogleMapView)).selectedId,
          'another');
      await tester.ensureVisible(find.text('Дэлгэрэнгүй'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Дэлгэрэнгүй'));
      await tester.pumpAndSettle();
      expect(find.text('Вэбсайт нээх'), findsOneWidget);
      expect(find.text('Байршлын эх сурвалж'), findsOneWidget);
      await tester.ensureVisible(find.byTooltip('Сонголт хаах'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Сонголт хаах'));
      await tester.pumpAndSettle();
      expect(find.text('Чиглэл авах'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final accessible in [false, true]) {
    testWidgets(
        'venue expands without a size ticker when ${accessible ? 'accessible navigation' : 'animations disabled'}',
        (tester) async {
      final venue = Venue(
          id: 'public-place',
          name: 'Accessible test venue',
          type: 'cafe',
          lat: 47.9152,
          lng: 106.9174,
          address: 'Accessible venue address',
          communityEnabled: false,
          createdAt: DateTime(2026));
      await pumpExplore(tester, [venue],
          disableAnimations: !accessible, accessibleNavigation: accessible);
      const cardKey = ValueKey('selected-venue-card');
      Finder sizeAnimation() => find.ancestor(
          of: find.byKey(cardKey), matching: find.byType(AnimatedSize));
      expect(sizeAnimation(), findsNothing);
      await tester.ensureVisible(find.text('Дэлгэрэнгүй'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Дэлгэрэнгүй'));
      await tester.pumpAndSettle();
      expect(find.text('Accessible venue address'), findsOneWidget);
      expect(sizeAnimation(), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Хураах'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Хураах'));
      await tester.pumpAndSettle();
      expect(find.text('Accessible venue address'), findsNothing);
      expect(sizeAnimation(), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
      'switching theme preserves the interactive map camera and changes tile styling',
      (tester) async {
    final mode = ValueNotifier(true);
    addTearDown(() {
      mode.dispose();
      AppColors.isDarkMode = true;
    });
    await tester.pumpWidget(ProviderScope(
        overrides: [
          sessionUserIdProvider.overrideWithValue('test-account'),
          venuesProvider.overrideWith((ref) async => <Venue>[]),
        ],
        child: ValueListenableBuilder<bool>(
            valueListenable: mode,
            builder: (_, dark, __) {
              AppColors.isDarkMode = dark;
              return MaterialApp(
                  theme: dark ? AppTheme.dark : AppTheme.light,
                  home: const ExploreScreen());
            })));
    await tester.pumpAndSettle();
    final renderer = tester.state(find.byType(GoogleMapView));
    final controller =
        tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;
    controller.move(const LatLng(47.92, 106.92), 15);
    await tester.pumpAndSettle();
    mode.value = false;
    await tester.pumpAndSettle();
    expect(tester.state(find.byType(GoogleMapView)), same(renderer));
    expect(tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController,
        same(controller));
    expect(controller.camera.center, const LatLng(47.92, 106.92));
    expect(controller.camera.zoom, 15);
    expect(
        tester
            .widget<ColorFiltered>(find
                .descendant(
                    of: find.byType(GoogleMapView),
                    matching: find.byType(ColorFiltered))
                .first)
            .colorFilter,
        const ColorFilter.mode(Colors.transparent, BlendMode.dst));
    expect(tester.takeException(), isNull);
  });
}
