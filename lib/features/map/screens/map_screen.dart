import 'dart:convert';
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/night_owl_brand.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/widgets/app_header.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/premium_surface.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/owl_loading.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../../core/widgets/tab_stack.dart';
import '../../../models/venue.dart';
import '../../../models/venue_story_activity.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';
import '../providers/venue_provider.dart';
import '../providers/venue_bookmarks_provider.dart';
import '../providers/venue_story_activity_provider.dart';
import '../providers/venue_story_activity_resolver.dart';
import '../services/location_service.dart';
import '../services/nearby_places.dart';
import '../widgets/google_map_view.dart';
import '../widgets/map_controller.dart';
import '../widgets/venue_information_sheet.dart';
import '../widgets/venue_rhythm_filter.dart';
import '../widgets/venue_story_badge.dart';
import '../services/place_reviews.dart';
import '../widgets/place_reviews_sheet.dart';
import '../../../core/l10n/tr.dart';

final _venueDescriptionProvider =
    FutureProvider.autoDispose.family<String?, String>((ref, id) async {
  final row = await SupabaseService.client
      .from('venues')
      .select('description')
      .eq('id', id)
      .maybeSingle()
      .timeout(const Duration(seconds: 15));
  final description = row?['description']?.toString().trim();
  return description == null || description.isEmpty ? null : description;
});

class MapScreen extends ConsumerStatefulWidget {
  final bool embedded;

  /// How much of the foot of this page lies under the dock.
  final double foot;

  /// Floats over the foot of the map while no place is open, and over that of
  /// the list: the way to what comes under this page. Small where there is
  /// little room for it.
  final Widget Function(bool small)? pull;

  /// Puts back what the page around this one has open when Android's back is
  /// pressed; false when there is nothing.
  final bool Function()? onBack;
  const MapScreen(
      {super.key,
      this.embedded = false,
      this.foot = 0,
      this.pull,
      this.onBack});
  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen>
    with WidgetsBindingObserver, TabShown {
  static const _light = Color(0xFFF5F5FC), _violet = Color(0xFF7654D6);
  bool get _dark => Theme.of(context).brightness == Brightness.dark;
  Color get _background => _dark ? AppColors.bgBaseDark : AppColors.bgBaseLight;
  Color get _foreground =>
      _dark ? AppColors.textPrimaryDark : AppColors.textPrimaryLight;
  Color get _muted =>
      _dark ? AppColors.textTertiaryDark : AppColors.textTertiaryLight;
  Color get _surface =>
      _dark ? AppColors.bgElevatedDark : AppColors.bgElevatedLight;
  Color get _control => _dark ? const Color(0xFF161B2B) : Colors.white;
  Color get _accent => _dark ? AppColors.neonCyanDark : AppColors.neonCyanLight;
  /// Quiet fill of the frameless search capsule and filter pills.
  Color get _quiet => _dark ? AppColors.bgSurfaceDark : AppColors.bgSurfaceLight;
  final _map = LeafletMapController();
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  /// The field stands in place of the name of the app.
  bool _searching = false;
  String _query = '';
  String? _type;

  /// Only the places whose rhythm is at this level (Галтай, Идэвхтэй, …).
  VenueStoryLevel? _level;

  // The page around the map keeps its scroll under a key, and every scroller
  // below a keyed one shares that memory: a place card opened scrolled by as
  // much as a row of chips had been. Nothing in here is kept instead.
  final _scrollMemory = PageStorageBucket();
  String? _selectedId;
  String? _expandedVenueId;
  bool _dismissedSelection = false, _showList = false, _onlySaved = false;

  /// A card lies over the map. A search or a single place opens one too.
  bool _cardShown = false;
  LatLng? _myLocation;
  bool _locating = false, _saving = false;

  /// The map opens on what is near: the circle of [_radius] around the
  /// person once their location is known, around the city centre before.
  /// Everything further away is reached by zooming out or searching.
  /// "Танд ойр" steps through these circles: 5 km, 1 km, then the 100 m
  /// right around me (the centre has hundreds of places within 1 km), and
  /// back to 5 km.
  static const _radii = [5000.0, 1000.0, 100.0];
  static const _wideRadius = 5000.0;
  double _radius = _wideRadius;

  static double _nextRadius(double radius) {
    final i = _radii.indexOf(radius);
    return _radii[(i + 1) % _radii.length];
  }

  static const _cityCenter = LatLng(AppConstants.ubLat, AppConstants.ubLng);
  // Haversine: a list of a thousand places is measured and sorted at once,
  // and the exact ellipsoid adds nothing to "350 м".
  static const _distance = Distance(calculator: Haversine());
  Timer? _searchFit;

  String get _radiusLabel => _radius >= 1000
      ? tr('{0} км', [(_radius / 1000).round()])
      : tr('{0} м', [_radius.round()]);

  // Each place is measured once per position of mine, not on every
  // comparison of a sort and every rebuild of a row.
  LatLng? _metersOrigin;
  var _metersOf = Expando<double>();

  double? _metersFromMe(Venue venue) {
    final me = _myLocation;
    if (me == null || !venue.hasLocation) return null;
    if (!identical(_metersOrigin, me)) {
      _metersOrigin = me;
      _metersOf = Expando<double>();
    }
    return _metersOf[venue] ??=
        _distance.distance(me, LatLng(venue.lat!, venue.lng!));
  }

  int _nearbyCount(Iterable<Venue> venues, [double? radius]) => venues
      .where((venue) =>
          (_metersFromMe(venue) ?? double.infinity) <= (radius ?? _radius))
      .length;

  /// The "near me" view: the circle around me, or around the city centre.
  void _showNearby() {
    final center = _myLocation ?? _cityCenter;
    _map.fitAround(center.latitude, center.longitude, radiusMeters: _radius);
  }

  /// The map still shows the circle around me, as "Танд ойр" left it.
  bool get _onMyCircle {
    final me = _myLocation, shown = _map.aroundShown;
    return me != null &&
        shown != null &&
        shown.radius == _radius &&
        _distance.distance(me, LatLng(shown.lat, shown.lng)) < 50;
  }

  // Writing them all down again for every frame in which the keyboard rises
  // was most of the work of this page.
  List<Venue> _pinned = const [];
  String _pins = '[]';

  /// [venues] as the map takes them.
  String _pinsOf(List<Venue> venues) {
    if (!listEquals(_pinned, venues)) {
      _pinned = venues;
      _pins = jsonEncode([
        for (final venue in venues)
          {
            'id': venue.id,
            'name': venue.name,
            'lat': venue.lat,
            'lng': venue.lng,
            'type': venue.type
          }
      ]);
    }
    return _pins;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _locateIfAllowed());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shown = TickerMode.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(placesShownProvider.notifier).state = shown;
    });
  }

  @override
  void onTabShown() => unawaited(_refreshLocation());

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && ref.read(placesShownProvider)) {
      unawaited(_refreshLocation());
    }
  }

  /// Someone who allowed location earlier sees their own neighbourhood at
  /// once, without tapping the button again. Never asks for permission.
  Future<void> _locateIfAllowed() async {
    final position = await LocationService.ifAllowed();
    if (!mounted || position == null || _myLocation != null) return;
    final me = LatLng(position.latitude, position.longitude);
    setState(() => _myLocation = me);
    // Not while a place is open or a search is under way, and not for
    // someone far from every listed place (they would see an empty map).
    final venues = ref.read(venuesProvider).valueOrNull ?? const <Venue>[];
    if (_selectedId == null &&
        _query.trim().isEmpty &&
        !_onlySaved &&
        _level == null &&
        (venues.isEmpty || _nearbyCount(venues) > 0)) {
      _showNearby();
    }
  }

  static Map<String?, String> get _categories => {
    null: tr('Бүгд'),
    'bars': tr('Бар##Bars'),
    'nightclub': tr('Клуб##Clubs'),
    'jazz': tr('Амьд хөгжим'),
    'restaurant': tr('Хоол'),
    'cafe': tr('Кафе##Cafes'),
    'karaoke': tr('Караоке')
  };

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchFit?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  /// A search moves the map to what it found; clearing it goes back.
  void _fitSearchSoon() {
    _searchFit?.cancel();
    _searchFit = Timer(const Duration(milliseconds: 450), () {
      if (!mounted) return;
      if (_query.trim().isEmpty && !_onlySaved && _level == null) {
        _showNearby();
      } else {
        _map.fitVenues();
      }
    });
  }

  /// The rhythm is known. The provider's own refresh (its timer, the app
  /// coming back) keeps what it showed, so nothing blinks once a minute; a
  /// reload for another account or a failed request hides it.
  static bool _rhythmKnown(AsyncValue<Object?> state) =>
      state.hasValue &&
      !state.hasError &&
      (!state.isLoading || state.isRefreshing);

  /// Keeps the places at [level], which can be anywhere in the city: the
  /// map moves to them, and back to what is near when the level is let go.
  void _setLevel(VenueStoryLevel? level) {
    setState(() {
      _level = level;
      _selectedId = null;
      _expandedVenueId = null;
      _dismissedSelection = false;
    });
    _fitSearchSoon();
  }

  String _noneAt(VenueStoryLevel level) =>
      tr('Одоогоор «{0}» хэмнэлтэй газар алга.', [level.label]);

  Widget _rhythmFilter(Map<VenueStoryLevel, int> counts,
          VenueStoryLevel? level,
          {required bool floating, bool onlyChosen = false}) =>
      VenueRhythmFilter(
          counts: counts,
          selected: level,
          onChanged: _setLevel,
          onNone: (level) => _message(_noneAt(level)),
          onInfo: _showStoryLevels,
          floating: floating,
          onlyChosen: onlyChosen,
          // Over the map the row runs from the screen edge to the zoom
          // buttons and keeps room for the chips' shadow.
          padding: floating
              ? const EdgeInsets.fromLTRB(12, 4, 8, 6)
              : EdgeInsets.zero,
          fill: floating ? _control : _quiet,
          foreground: _foreground,
          muted: _muted,
          accent: _accent,
          chosenFill: _violet,
          onChosen: _light);

  /// OpenStreetMap lists most karaoke places as bars and pubs, and has no
  /// kind for live music: the name says it. Not "live" alone, which would
  /// bring in the restaurant "Green live".
  static final _typeNames = {
    'karaoke': RegExp('karaoke|караок'),
    'jazz': RegExp('jazz|жазз|жааз|live music|хөгжим'),
  };

  bool _matchesType(Venue venue) =>
      _type == null ||
      (_type == 'bars'
          ? const {'bar', 'pub', 'lounge', 'rooftop'}.contains(venue.type)
          : venue.type == _type) ||
      (_typeNames[_type]?.hasMatch(venue.name.toLowerCase()) ?? false);

  /// Under its own id, or under that of the map record it took over.
  static bool _isSaved(Venue venue, Set<String> bookmarks) =>
      bookmarks.contains(venue.id) ||
      venue.catalogAliases.any(bookmarks.contains);

  void _message(String message) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(message)));

  /// Why my place is not known, with the way out where the phone has one.
  void _say(LocationFailure failure) {
    final settings = failure.settings;
    if (settings == null) return _message(failure.message);
    // Said again after every tap, and not one after the other.
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(permissionHint(failure.message, open: settings));
  }

  /// "Танд ойр": the first tap shows the 5 km around me, the next ones the
  /// 1 km and the 100 m, then 5 km again. After looking elsewhere on the
  /// map, a tap first comes back to the circle that was showing.
  Future<void> _locate() async {
    if (_locating) return;
    if (_myLocation != null) {
      // Switch circle only while the map still shows this one around me;
      // after a look elsewhere (a place, a search, a drag) come back first.
      if (_onMyCircle) setState(() => _radius = _nextRadius(_radius));
      _showNearby();
      unawaited(_refreshLocation(tapped: true));
      return;
    }
    setState(() => _locating = true);
    try {
      final position = await LocationService.current();
      if (!mounted) return;
      setState(() {
        _myLocation = LatLng(position.latitude, position.longitude);
        _radius = _wideRadius;
      });
      // The places around me first, large; the rest by zooming out.
      _showNearby();
      final venues = ref.read(venuesProvider).valueOrNull ?? const <Venue>[];
      if (venues.isNotEmpty && _nearbyCount(venues) == 0) {
        _message(tr('Таны эргэн тойрны 5 км-т бүртгэлтэй газар алга. '
            'Газрын зургийг жижигрүүлж бусад газрыг үзээрэй.'));
      } else if (position.rough) {
        _say(LocationFailure.rough());
      }
    } on LocationFailure catch (error) {
      if (mounted) _say(error);
    } catch (_) {
      if (mounted) _message(tr('Байршил авч чадсангүй. Дахин оролдоно уу.'));
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  /// Reads again where I am: exactly after a tap, and by itself only to see
  /// whether I have gone somewhere else, as that reading is a street off. The
  /// map comes along while it still shows the circle around me.
  Future<void> _refreshLocation({bool tapped = false}) async {
    if (_myLocation == null) return;
    try {
      final position = tapped
          ? await LocationService.current()
          : await LocationService.ifAllowed();
      final before = _myLocation;
      if (!mounted || position == null || before == null) return;
      if (position.rough && !tapped) return;
      final now = LatLng(position.latitude, position.longitude);
      if (_distance.distance(before, now) > (tapped ? 5 : 100)) {
        final comesAlong = _onMyCircle && (tapped || _selectedId == null);
        setState(() => _myLocation = now);
        if (comesAlong) _showNearby();
      }
      if (position.rough) _say(LocationFailure.rough());
    } on LocationFailure catch (error) {
      // Not found again: the last place stays, and nobody is told.
      if (mounted && error.settings != null) _say(error);
    }
  }

  Future<bool> _openExternal(Uri uri) async {
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        _message(tr('Холбоос нээж чадсангүй. Дахин оролдоно уу.'));
      }
      return opened;
    } catch (_) {
      if (mounted) _message(tr('Холбоос нээж чадсангүй.'));
      return false;
    }
  }

  Future<void> _directions(Venue venue) async {
    if (!venue.hasLocation) return;
    final opened = await _openExternal(Uri.https('www.google.com', '/maps/dir/',
        {'api': '1', 'destination': '${venue.lat},${venue.lng}'}));
    if (opened) {
      unawaited(DiscoveryService().activity('directions', target: venue.id));
    }
  }

  Future<void> _save(Venue venue) async {
    if (_saving) return;
    final notifier = ref.read(venueBookmarksProvider.notifier);
    final owner = notifier.userId;
    // Felt under the finger, like saving a post in the feed.
    HapticFeedback.lightImpact();
    setState(() => _saving = true);
    try {
      await notifier.toggle(venue.id, aliases: venue.catalogAliases);
      if (!mounted || ref.read(sessionUserIdProvider) != owner) return;
      final saved = _isSaved(
          venue, ref.read(venueBookmarksProvider).valueOrNull ?? const {});
      _message(saved ? tr('Газар хадгаллаа') : tr('Хадгалсан газраас хаслаа'));
    } catch (_) {
      if (mounted) _message(tr('Газар хадгалж чадсангүй. Дахин оролдоно уу.'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _select(Venue venue, {bool fromMap = false}) {
    if (ref.read(venuesProvider).hasError ||
        ref.read(venueCatalogStatusProvider).notice != null) {
      _showInformation(venue);
      return;
    }
    if (!venue.hasLocation) {
      _openVenue(venue);
      return;
    }
    setState(() {
      _showList = false;
      if (_selectedId != venue.id) _expandedVenueId = null;
      _selectedId = venue.id;
      _dismissedSelection = false;
    });
    // A pin tap should keep the street and zoom the person is exploring.
    // Only a selection from the list needs to move the map to that venue.
    if (!fromMap) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _map.center(venue.lat!, venue.lng!);
      });
    }
  }

  void _openVenue(Venue venue) {
    if (!venue.communityEnabled) {
      _showInformation(venue);
      return;
    }
    context.push('/place/${Uri.encodeComponent(venue.id)}');
  }

  // Root sheet (DS-02): covers the dock; the theme draws the one drag handle.
  void _showInformation(Venue venue) {
    showAppSheet<void>(
      context: context,
      builder: (_) => ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .85),
        child: VenueInformationSheet(venue: venue),
      ),
    );
  }

  /// The places arrived after my location did, and none is near me (a
  /// tester abroad, a trip out of town): show the places, not an empty
  /// neighbourhood.
  void _onVenues(
      AsyncValue<List<Venue>>? previous, AsyncValue<List<Venue>> next) {
    final venues = next.valueOrNull;
    if (venues == null ||
        venues.isEmpty ||
        previous?.valueOrNull?.isNotEmpty == true) {
      return;
    }
    if (_myLocation != null &&
        _selectedId == null &&
        _query.trim().isEmpty &&
        !_onlySaved &&
        _level == null &&
        _nearbyCount(venues) == 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _map.aroundShown != null) _map.fitVenues();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(venuesProvider, _onVenues);
    final state = ref.watch(venuesProvider);
    final storyState = ref.watch(venueStoryActivityProvider);
    final catalogStatus = ref.watch(venueCatalogStatusProvider);
    final bookmarkState = ref.watch(venueBookmarksProvider);
    final bookmarks = bookmarkState.valueOrNull ?? <String>{};
    final savedUnavailable =
        _onlySaved && (bookmarkState.isLoading || bookmarkState.hasError);
    // The places that came with the app do not wait for the server.
    final List<Venue> all = state.valueOrNull ??
        (state.isLoading ? ref.watch(bundledVenuesProvider) : const <Venue>[]);
    final query = _query.trim().toLowerCase();
    // Everything the type, "saved" and the search leave, whatever its rhythm.
    final matching = all
        .where((venue) =>
            _matchesType(venue) &&
            (!_onlySaved || _isSaved(venue, bookmarks)) &&
            (query.isEmpty ||
                '${venue.name} ${venue.district ?? ''} ${venue.address ?? ''}'
                    .toLowerCase()
                    .contains(query)))
        .toList();
    // A reload after switching accounts must not expose previous counts, nor
    // a network error turn into a misleading sleeping/zero badge.
    final storiesReady = _rhythmKnown(storyState);
    final activities = storiesReady
        ? {
            for (final venue in matching)
              venue.id:
                  resolveVenueStoryActivity(venue, storyState.requireValue)
          }
        : null;
    // While the rhythm is not known no level can be kept: every place shows.
    final level = activities == null ? null : _level;
    final filtered = level == null
        ? matching
        : matching
            .where((venue) => activities![venue.id]!.level == level)
            .toList();
    final located = filtered.where((venue) => venue.hasLocation).toList();
    final activityCounts = activities == null
        ? null
        : {for (final venue in located) venue.id: activities[venue.id]!.count};
    final activityPostCounts = activities == null
        ? null
        : {
            for (final venue in located)
              venue.id: activities[venue.id]!.postCount
          };
    // The chips over the map count what the map can show.
    final mapRhythm = activities == null
        ? null
        : countVenueRhythm(
            matching.where((venue) => venue.hasLocation), activities);
    final rhythmShown = (located.isNotEmpty || level != null) &&
        !state.hasError &&
        catalogStatus.notice == null;
    final selected = savedUnavailable ||
            state.hasError ||
            catalogStatus.notice != null
        ? null
        : located
                .where((venue) =>
                    venue.id == _selectedId ||
                    // Registered: known by another id once the server answers.
                    venue.catalogAliases.contains(_selectedId))
                .firstOrNull ??
            // Only a search, or a view narrowed to a single place,
            // opens a card by itself. Otherwise the map stays clear
            // until a place is tapped: no arbitrary first place.
            (!_dismissedSelection && (query.isNotEmpty || located.length == 1)
                ? located.firstOrNull
                : null);
    _cardShown = selected != null && !_showList;
    final page = PageStorage(
        bucket: _scrollMemory,
        child: Scaffold(
        backgroundColor: _background,
        body: SafeArea(
            bottom: !widget.embedded,
            child: Column(children: [
              _header(),
              _filters(),
              Expanded(
                  child: Stack(fit: StackFit.expand, children: [
                // Retain tiles and camera while browsing the list. Offstage
                // stops painting and TickerMode pauses hidden animations.
                Offstage(
                  offstage: _showList,
                  child: TickerMode(
                    enabled: !_showList,
                    child: RepaintBoundary(
                      child: LayoutBuilder(builder: (context, constraints) {
                        final expanded =
                            selected != null && _expandedVenueId == selected.id;
                        final textGrowth = math.max(0.0,
                            MediaQuery.textScalerOf(context).scale(13) - 13);
                        final room =
                            math.max(0.0, constraints.maxHeight - widget.foot);
                        // Leave streets visible; large text can scroll within
                        // either card without moving or rebuilding the map.
                        final cardHeight = math.min(
                            expanded ? 450.0 : 268.0 + textGrowth * 7,
                            room * (expanded ? .82 : .62));
                        final attributionGap = 12 +
                            MediaQuery.textScalerOf(context).scale(10) * 1.4;
                        final waiting =
                            state.isLoading && !state.hasValue && all.isEmpty;
                        final pull =
                            selected == null && !waiting ? widget.pull : null;
                        // The zoom buttons, "Танд ойр" and the way down stand
                        // over each other; on a short map they are icons.
                        final tight = pull != null && room < 320 + textGrowth * 4;
                        return Stack(children: [
                          Positioned.fill(
                              child: GoogleMapView(
                                  lat: AppConstants.ubLat,
                                  lng: AppConstants.ubLng,
                                  zoom: 13,
                                  focusCenter: _myLocation ?? _cityCenter,
                                  nearbyRadius: _radius,
                                  controller: _map,
                                  activityCounts: activityCounts,
                                  activityPostCounts: activityPostCounts,
                                  topOverlayInset: rhythmShown ? 56 : 0,
                                  foot: widget.foot,
                                  selectedId: selected?.id,
                                  userLocation: _myLocation,
                                  bottomInset: selected == null
                                      ? 0
                                      : cardHeight + attributionGap,
                                  markersJson: _pinsOf(located),
                                  onVenueTap: (id) {
                                    final venue = located
                                        .where((venue) => venue.id == id)
                                        .firstOrNull;
                                    if (venue != null) {
                                      _select(venue, fromMap: true);
                                    }
                                  })),
                          if (rhythmShown && mapRhythm == null)
                            Positioned(
                                left: 12,
                                top: 10,
                                child: _storyActivityControl(
                                    loading: storyState.isLoading,
                                    error: storyState.hasError)),
                          // The rhythm, read straight off the map: how many
                          // places are at each level, and a tap to find them.
                          // It ends before the zoom buttons on the right.
                          // While a place's card is open the row would lie on
                          // that place's pin: only a chosen level stays, so
                          // that it is seen and can be let go.
                          if (rhythmShown &&
                              mapRhythm != null &&
                              (selected == null || level != null))
                            Positioned(
                                left: 0,
                                right: 70,
                                top: 6,
                                child: _rhythmFilter(mapRhythm, level,
                                    floating: true,
                                    onlyChosen: selected != null)),
                          if (waiting)
                            // On its own surface: bare text over the streets
                            // could not be read, least of all by day.
                            Container(
                                alignment: Alignment.center,
                                padding: EdgeInsets.only(bottom: widget.foot),
                                child: Material(
                                    color: _control,
                                    elevation: 4,
                                    borderRadius: BorderRadius.circular(AppRadii.lg),
                                    child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            18, 12, 18, 14),
                                        child: OwlLoading(
                                            message:
                                                tr('Танд тохирох газруудыг хайж байна…'),
                                            onDark: _dark)))),
                          if (catalogStatus.notice != null &&
                              !state.hasError &&
                              state.hasValue &&
                              located.isNotEmpty)
                            Positioned(
                              left: 16,
                              right: 74,
                              top: 12,
                              child: _notice(catalogStatus.notice!,
                                  retry: true,
                                  maxHeight: math.max(0, room - 24)),
                            ),
                          if (state.hasError)
                            Positioned(
                                left: 16,
                                right: 74,
                                top: 16,
                                child: _notice(
                                    state.hasValue
                                        ? tr('Шинэчилж чадсангүй. Өмнө ачаалсан газруудыг харуулж байна.')
                                        : tr('Газрууд ачаалж чадсангүй.'),
                                    retry: true,
                                    maxHeight: math.max(0, room - 32))),
                          if (state.hasValue &&
                              located.isEmpty &&
                              !savedUnavailable)
                            Positioned(
                                left: 16,
                                right: 74,
                                // Under the rhythm chips when they are there.
                                top: rhythmShown ? 68 : 16,
                                child: _notice(
                                    filtered.isEmpty
                                        ? level != null
                                            ? _noneAt(level)
                                            : tr('Хайлтад тохирох газар алга.')
                                        : tr('Эдгээр газрын байршил хараахан бүртгэгдээгүй.'),
                                    showList: filtered.isNotEmpty,
                                    maxHeight: math.max(
                                        0, room - (rhythmShown ? 84 : 32)))),
                          // Short maps (iPhone SE in the shell) would put
                          // this over the zoom/fit stack, which ends 168pt
                          // below the map top: keep its 48pt box below that.
                          Positioned(
                              right: 16,
                              bottom: widget.foot +
                                  (selected == null
                                      ? math.min(
                                          pull == null
                                              ? 48.0
                                              : 90 + textGrowth * 2,
                                          math.max(8.0, room - 176 - 48))
                                      : cardHeight + attributionGap + 8),
                              // Nothing is counted before the places
                              // have arrived: "none nearby" would be false.
                              child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                      maxWidth: math.max(
                                          120, constraints.maxWidth - 32)),
                                  child: _nearbyControl(
                                      _myLocation == null || !state.hasValue
                                          ? null
                                          : _nearbyCount(located),
                                      compact: selected != null || tight))),
                          if (pull != null)
                            Positioned(
                                left: 16,
                                right: 16,
                                bottom: widget.foot + attributionGap + 4,
                                child: Center(
                                    heightFactor: 1, child: pull(tight))),
                          if (selected != null)
                            Positioned(
                                left: 12,
                                right: 12,
                                bottom: attributionGap + widget.foot,
                                child: AppEntrance(
                                    key: ValueKey(selected.id),
                                    child: _detail(selected, cardHeight,
                                        _isSaved(selected, bookmarks)))),
                        ]);
                      }),
                    ),
                  ),
                ),
                if (_showList && !savedUnavailable)
                  _venueList(filtered, state, bookmarks,
                      activities: activities,
                      rhythm: activities == null
                          ? null
                          : countVenueRhythm(matching, activities),
                      level: level),
                if (savedUnavailable)
                  ColoredBox(
                      color: _background,
                      child: Center(
                          child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: bookmarkState.isLoading
                            ? OwlLoading(
                                message: tr('Хадгалсан газруудыг уншиж байна…'),
                                onDark: _dark)
                            : _notice(tr('Хадгалсан газруудыг ачаалж чадсангүй.'),
                                retry: true,
                                onRetry: () =>
                                    ref.invalidate(venueBookmarksProvider)),
                      ))),
                if (_showList && widget.pull != null)
                  Positioned(
                      left: 16,
                      right: 16,
                      bottom: widget.foot + 8,
                      child: Center(heightFactor: 1, child: widget.pull!(true))),
              ])),
            ]))));
    return Router.maybeOf(context) == null
        ? page
        : BackButtonListener(onBackButtonPressed: _back, child: page);
  }

  // DS-06: the same AppHeader.brand as Feed (one gutter, one logo position,
  // glass discs). The intro below is page content, so it shares the glow but
  // is not part of the header.
  Widget _header() {
    final other = GlassIconButton(
        icon: _showList
            ? Icons.map_outlined
            : Icons.format_list_bulleted_rounded,
        tooltip: _showList
            ? tr('Газрын зураг харах')
            : tr('Бүх газрыг жагсаалтаар харах'),
        onTap: () => setState(() => _showList = !_showList));
    return NightOwlAtmosphere(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (_searching)
          Container(
              constraints: const BoxConstraints(minHeight: AppHeader.height),
              // [other] stands where it does beside the name.
              padding: const EdgeInsets.only(left: 20, right: 10),
              child: Row(children: [
                Expanded(child: _searchField()),
                const SizedBox(width: 4),
                other,
              ]))
        else
          AppHeader.brand(atmosphere: false, actions: [
            GlassIconButton(
                key: const ValueKey('map-search'),
                icon: AppIcons.search,
                tooltip: tr('Газар хайх'),
                onTap: () {
                  setState(() => _searching = true);
                  // Not autofocus: the map holds the focus of the page.
                  _searchFocus.requestFocus();
                }),
            other,
          ]),
        // Compact intro (iPhone layout audit): one 24 px line, so the map
        // keeps its height.
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Stack(children: [
              // Keeps its height while searching, so the map stays still.
              Visibility(
                  visible: !_searching,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.only(bottom: 10),
                      // One line at any size of the text: the map needs the
                      // room more.
                      child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(tr('Шинэ газар нээе'),
                              style: AppTextStyles.h1.copyWith(
                                  color: _foreground,
                                  fontSize: 24,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -.5))))),
              if (_searching)
                Positioned.fill(
                    child: Semantics(
                        button: true,
                        child: InkWell(
                            onTap: () => context.push('/discovery'),
                            child: Row(children: [
                              Icon(Icons.travel_explore,
                                  size: 20, color: _accent),
                              const SizedBox(width: 8),
                              Flexible(
                                  child: Text(tr('Хүмүүс, шалгасан газрууд'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTextStyles.labelLg
                                          .copyWith(color: _accent))),
                              Icon(Icons.chevron_right_rounded,
                                  size: 20, color: _accent),
                            ])))),
            ])),
      ]));
  }

  /// Takes the words of the search away, and with [close] its field.
  void _endSearch({required bool close}) {
    final asked = _query.trim().isNotEmpty;
    _search.clear();
    setState(() {
      _searching = !close;
      _query = '';
      if (!asked) return;
      _selectedId = null;
      _expandedVenueId = null;
      _dismissedSelection = false;
    });
    if (asked) _fitSearchSoon();
  }

  void _closeCard() => setState(() {
        _selectedId = null;
        _expandedVenueId = null;
        _dismissedSelection = true;
      });

  /// Android's back takes away what lies over the map, one thing at a press,
  /// before it leaves the page.
  Future<bool> _back() async {
    if (!TickerMode.of(context) || // another tab is in front
        ModalRoute.isCurrentOf(context) == false ||
        Navigator.of(context, rootNavigator: true).canPop()) {
      return false;
    }
    if (_searching) {
      _endSearch(close: true);
    } else if (_cardShown) {
      _closeCard();
    } else if (widget.onBack?.call() ?? false) {
      // The page around this one had something open.
    } else if (_showList) {
      setState(() => _showList = false);
    } else {
      return false;
    }
    return true;
  }

  // A root sheet: its content takes the bottom inset itself (showAppSheet).
  void _showStoryLevels() => showAppSheet<void>(
      context: context,
      builder: (_) => SafeArea(
          top: false,
          child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .88),
              child: const VenueStoryLegend())));

  Widget _storyActivityControl({required bool loading, required bool error}) =>
      Material(
          color: _control,
          elevation: 2,
          borderRadius: BorderRadius.circular(AppRadii.md),
          child: Tooltip(
            message: error
                ? tr('Газрын хэмнэл ачаалсангүй. Дахин оролдох')
                : tr('Газрын хэмнэлийн 4 түвшин'),
            child: InkWell(
                borderRadius: BorderRadius.circular(AppRadii.md),
                onTap: error
                    ? () => ref.invalidate(venueStoryActivityProvider)
                    : _showStoryLevels,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(
                            error
                                ? Icons.refresh_rounded
                                : loading
                                    ? Icons.schedule_rounded
                                    : Icons.auto_awesome_rounded,
                            size: 17,
                            color: _accent),
                        const SizedBox(width: 7),
                        Text(
                            error
                                ? tr('Идэвх шинэчлэх')
                                : loading
                                    ? tr('Хэмнэл уншиж байна…')
                                    : tr('Газрын хэмнэл'),
                            style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: _foreground)),
                        if (!error) ...[
                          const SizedBox(width: 7),
                          Icon(Icons.info_outline_rounded,
                              size: 15, color: _muted)
                        ],
                      ])),
                )),
          ));

  Widget _venueStoryStatus(Venue venue) {
    final state = ref.watch(venueStoryActivityProvider);
    final ready = _rhythmKnown(state);
    final activity =
        ready ? resolveVenueStoryActivity(venue, state.requireValue) : null;
    final text = activity == null
        ? state.hasError
            ? tr('Газрын хэмнэл ачаалсангүй')
            : tr('Газрын хэмнэл уншиж байна…')
        : '${activity.breakdownLabel} · ${activity.level.label}';
    return InkWell(
      onTap: _showStoryLevels,
      borderRadius: BorderRadius.circular(AppRadii.sm),
      child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(children: [
            if (activity != null)
              VenueStoryBadge(level: activity.level, size: 27)
            else
              Icon(
                  state.hasError
                      ? Icons.cloud_off_rounded
                      : Icons.schedule_rounded,
                  size: 19,
                  color: _muted),
            const SizedBox(width: 7),
            Expanded(
                child: Text(text,
                    style: TextStyle(fontSize: 12, color: _muted),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis)),
          ])),
    );
  }

  Widget _searchField() => TextField(
          controller: _search,
          focusNode: _searchFocus,
          textInputAction: TextInputAction.search,
          autocorrect: false,
          onChanged: (value) {
            setState(() {
              _query = value;
              _selectedId = null;
              _expandedVenueId = null;
              _dismissedSelection = false;
            });
            _fitSearchSoon();
          },
          style: AppTextStyles.bodyMd.copyWith(color: _foreground),
          cursorColor: _accent,
          decoration: InputDecoration(
            hintText: tr('Газар, дүүрэг, хаяг хайх…'),
            hintStyle: AppTextStyles.bodyMd.copyWith(color: _muted),
            prefixIcon: SculptedIcon(AppIcons.search,
                color: _muted, size: 22, onDark: _dark),
            suffixIcon: IconButton(
                tooltip: _query.isEmpty
                    ? tr('Хайлт хаах')
                    : tr('Хайлтыг цэвэрлэх'),
                icon: SculptedIcon(AppIcons.close,
                    color: _muted, size: 18, onDark: _dark),
                onPressed: () => _endSearch(close: _query.isEmpty)),
            filled: true,
            fillColor: _quiet,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            // A frameless capsule; the only outline is the focus ring.
            border: OutlineInputBorder(
                borderRadius: AppRadii.pillR, borderSide: BorderSide.none),
            enabledBorder: OutlineInputBorder(
                borderRadius: AppRadii.pillR, borderSide: BorderSide.none),
            focusedBorder: OutlineInputBorder(
                borderRadius: AppRadii.pillR,
                borderSide: BorderSide(color: _accent, width: 1.5)),
          ));
  Widget _filters() => SizedBox(
      height:
          math.max(52, MediaQuery.textScalerOf(context).scale(14) * 1.4 + 26),
      child: ListView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
          children: [
            for (final entry in _categories.entries)
              Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _pill(
                      entry.value,
                      _type == entry.key,
                      () => setState(() {
                            _type = entry.key;
                            _selectedId = null;
                            _expandedVenueId = null;
                            _dismissedSelection = false;
                          }))),
            _pill(tr('Хадгалсан'), _onlySaved, () {
              setState(() {
                _onlySaved = !_onlySaved;
                _selectedId = null;
                _expandedVenueId = null;
                _dismissedSelection = false;
              });
              // Saved places can be anywhere: show them all, then return.
              _fitSearchSoon();
            }, icon: _onlySaved ? AppIcons.saveActive : AppIcons.save),
          ]));
  Widget _pill(String label, bool selected, VoidCallback onTap,
          {IconData? icon}) =>
      // A screen reader hears which filter is on, not only its name.
      Semantics(
          button: true,
          selected: selected,
          child: PressFeedback(
          child: AnimatedContainer(
              duration: AppMotion.duration(context, AppMotion.release),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                color: selected ? _violet : _quiet,
                borderRadius: AppRadii.pillR,
              ),
              child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                      onTap: onTap,
                      borderRadius: AppRadii.pillR,
                      child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 7),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            if (icon != null) ...[
                              SculptedIcon(icon,
                                  size: 16,
                                  color: selected ? _light : _muted,
                                  onDark: selected || _dark),
                              const SizedBox(width: 5)
                            ],
                            Text(label,
                                style: AppTextStyles.bodySm.copyWith(
                                    color: selected ? _light : _foreground,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w500)),
                          ])))))));

  /// Reviews of the chosen place: how many and the average, and a tap to
  /// read them or write one (with or without photos).
  Widget _reviewsButton(Venue venue) {
    final place = (id: venue.id);
    final reviews = ref.watch(placeReviewsProvider(place)).valueOrNull;
    // Short, beside "Дэлгэрэнгүй": the sheet says the rest.
    final label = reviews == null || reviews.count == 0
        ? tr('Сэтгэгдэл##Reviews')
        : '★ ${reviews.average.toStringAsFixed(1)} · ${reviews.count}';
    return TextButton.icon(
        key: const ValueKey('place-reviews'),
        onPressed: () =>
            showPlaceReviews(context, place: place, name: venue.name),
        style: TextButton.styleFrom(
            foregroundColor: _accent,
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 6)),
        icon: const Icon(Icons.rate_review_outlined, size: 19),
        label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis));
  }

  /// "Танд ойр": my location and the places around it. [count] is null
  /// until the location is known. [compact] is the bare button, used while
  /// a place's card leaves little of the map to cover.
  Widget _nearbyControl(int? count, {bool compact = false}) => Material(
      color: _control,
      elevation: 4,
      borderRadius: BorderRadius.circular(AppRadii.lg),
      child: Tooltip(
          message: tr('Миний байршил'),
          child: InkWell(
              key: const ValueKey('nearby-places'),
              borderRadius: BorderRadius.circular(AppRadii.lg),
              onTap: _locating ? null : _locate,
              child: ConstrainedBox(
                  constraints:
                      const BoxConstraints(minHeight: 48, minWidth: 48),
                  child: Padding(
                      padding: compact
                          ? const EdgeInsets.all(12)
                          : const EdgeInsets.fromLTRB(12, 6, 16, 6),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        SizedBox(
                            width: 24,
                            height: 24,
                            child: _locating
                                ? OwlLoading(
                                    size: 20, compact: true, onDark: _dark)
                                : SculptedIcon(Icons.my_location_rounded,
                                    size: 22,
                                    color: _accent,
                                    active: true,
                                    onDark: _dark)),
                        if (!compact) const SizedBox(width: 8),
                        if (!compact)
                          Flexible(
                              child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                Text(tr('Танд ойр 💜'),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: _foreground)),
                                if (count != null)
                                  Text(
                                      count == 0
                                          ? tr('{0} дотор газар алга', [_radiusLabel])
                                          : tr('{0} дотор {1} газар', [_radiusLabel, count]),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: _muted)),
                              ])),
                      ]))))));

  Widget _notice(String message,
      {bool retry = false,
      bool showList = false,
      double? maxHeight,
      VoidCallback? onRetry}) {
    final text = Row(children: [
      if (retry) ...[
        const OwlEmotion(mood: OwlMood.patient, size: 32),
        const SizedBox(width: 10),
      ],
      Expanded(
          child: Text(message,
              style: AppTextStyles.bodySm.copyWith(color: _foreground))),
    ]);
    return Material(
        color: _control,
        borderRadius: BorderRadius.circular(AppRadii.md),
        child: ConstrainedBox(
            constraints:
                BoxConstraints(maxHeight: maxHeight ?? double.infinity),
            child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (maxHeight != null)
                    Flexible(child: SingleChildScrollView(child: text))
                  else
                    text,
                  if (retry)
                    TextButton(
                        onPressed: onRetry ??
                            (ref.read(venuesProvider).isLoading
                                ? null
                                : () =>
                                    ref.read(refreshVenueCatalogProvider)()),
                        child: Text(tr('Дахин оролдох'))),
                  if (showList)
                    TextButton(
                        onPressed: () => setState(() => _showList = true),
                        child: Text(tr('Жагсаалт харах'))),
                ]))));
  }

  Widget _venueList(List<Venue> venues, AsyncValue<List<Venue>> state,
      Set<String> bookmarks,
      {Map<String, VenueStoryActivity>? activities,
      Map<VenueStoryLevel, int>? rhythm,
      VenueStoryLevel? level}) {
    if (state.isLoading && !state.hasValue && venues.isEmpty) {
      return Center(
          child: OwlLoading(
              message: tr('Газрын мэдээлэл уншиж байна…'), onDark: _dark));
    }
    if (state.hasError && !state.hasValue) {
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(24),
              child: _notice(tr('Газрууд ачаалж чадсангүй.'), retry: true)));
    }
    final located = _myLocation != null;
    if (located) {
      // Nearest first; places without a position go last.
      venues = [...venues]..sort((a, b) => (_metersFromMe(a) ?? double.infinity)
          .compareTo(_metersFromMe(b) ?? double.infinity));
    }
    final nearby = located ? _nearbyCount(venues) : 0;
    final head = <Widget>[
              // The same rhythm chips as over the map: a level chosen
              // there is seen here, and can be changed here.
              if (rhythm != null)
                Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _rhythmFilter(rhythm, level, floating: false)),
              Text(tr('{0} газар', [venues.length]),
                  style: AppTextStyles.h3.copyWith(color: _foreground)),
              if (located) ...[
                const SizedBox(height: 4),
                Text(
                    nearby == 0
                        ? tr('Таны {0} дотор газар алга · ойрхноос нь эхлэн', [_radiusLabel])
                        : tr('Таны {0} дотор {1} газар · ойрхноос нь эхлэн', [_radiusLabel, nearby]),
                    key: const ValueKey('venue-list-nearby'),
                    style: AppTextStyles.bodySm.copyWith(color: _accent)),
              ],
              const SizedBox(height: 6),
              if (state.hasError)
                _notice(
                    tr('Шинэчилж чадсангүй. Өмнө ачаалсан газруудыг харуулж байна.'),
                    retry: true)
              else if (ref.watch(venueCatalogStatusProvider).notice != null)
                _notice(ref.watch(venueCatalogStatusProvider).notice!,
                    retry: true),
              Text(tr('Танд таалагдсан газраа хадгалаад, мэдээллийг нь нээгээрэй.'),
                  style: AppTextStyles.bodyXs.copyWith(color: _muted)),
              const SizedBox(height: 16),
              if (venues.isEmpty)
                _notice(level != null
                    ? _noneAt(level)
                    : tr('Хайлтад тохирох газар алга.')),
    ];
    return RefreshIndicator(
        onRefresh: () async {
          ref.read(refreshVenueCatalogProvider)();
          try {
            await ref.read(venuesProvider.future);
          } catch (_) {
            // The retained rows and explicit refresh error remain visible.
          }
        },
        // Only the rows in sight are made, not nine hundred with every letter.
        child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            // Scrolling through what the search found puts the keyboard
            // away; it covered half of the list.
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(
                20, 12, 20, 24 + widget.foot + (widget.pull == null ? 0 : 56)),
            itemCount: head.length + venues.length,
            itemBuilder: (context, at) {
              if (at < head.length) return head[at];
              final venue = venues[at - head.length];
              return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Material(
                      color: _surface,
                      borderRadius: BorderRadius.circular(AppRadii.lg),
                      child: InkWell(
                          onTap: () => _select(venue),
                          borderRadius: BorderRadius.circular(AppRadii.lg),
                          child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Row(children: [
                                _photo(venue, 60),
                                const SizedBox(width: 12),
                                Expanded(
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                      Text(venue.name,
                                          style: AppTextStyles.h3
                                              .copyWith(color: _foreground),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis),
                                      const SizedBox(height: 4),
                                      Text(
                                          [
                                            venue.typeLabel,
                                            if (_metersFromMe(venue) != null)
                                              distanceLabel(
                                                  _metersFromMe(venue)!)
                                          ].join(' · '),
                                          style: AppTextStyles.bodySm
                                              .copyWith(color: _muted)),
                                      // A place with something going on
                                      // says so; a quiet one stays plain.
                                      if ((activities?[venue.id]?.count ?? 0) >
                                          0)
                                        _listRhythm(activities![venue.id]!),
                                      if (venue.sourceLabel != null)
                                        Text(venue.sourceLabel!,
                                            style: AppTextStyles.bodyXs
                                                .copyWith(color: _muted)),
                                      if (!venue.hasLocation)
                                        Text(tr('Байршил нэмэгдээгүй'),
                                            style: AppTextStyles.bodyXs
                                                .copyWith(color: _muted)),
                                    ])),
                                IconButton(
                                    tooltip: _isSaved(venue, bookmarks)
                                        ? tr('Хадгалсан газраас хасах')
                                        : tr('Газар хадгалах'),
                                    onPressed:
                                        _saving ? null : () => _save(venue),
                                    icon: SculptedIcon(
                                        _isSaved(venue, bookmarks)
                                            ? AppIcons.saveActive
                                            : AppIcons.save,
                                        color: _accent,
                                        active: _isSaved(venue, bookmarks),
                                        onDark: _dark,
                                        size: 22)),
                              ])))));
            }));
  }

  Widget _listRhythm(VenueStoryActivity activity) => Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(children: [
        VenueStoryBadge(level: activity.level, size: 20),
        const SizedBox(width: AppSpacing.x1),
        Expanded(
            child: Text('${activity.level.label} · ${activity.breakdownLabel}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.bodyXs.copyWith(color: _foreground))),
      ]));

  Widget _photo(Venue venue, double size) {
    final url = venue.coverUrl?.trim().isNotEmpty == true
        ? venue.coverUrl!
        : venue.photos.where((photo) => photo.trim().isNotEmpty).firstOrNull;
    Widget fallback() => Container(
        color: _dark ? const Color(0xFF191B30) : const Color(0xFFE8E4F4),
        alignment: Alignment.center,
        child: NightOwlMark(size: size * .55));
    return ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.md),
        child: SizedBox(
            width: size,
            height: size,
            child: url == null
                ? fallback()
                : AuthorizedImage(
                    imageUrl: url,
                    fit: BoxFit.cover,
                    memCacheWidth: (size * 3).round(),
                    placeholder: (_, __) => fallback(),
                    errorWidget: (_, __, ___) => fallback())));
  }

  Widget _detail(Venue venue, double height, bool saved) {
    final expanded = _expandedVenueId == venue.id;
    final description = expanded && venue.communityEnabled
        ? ref.watch(_venueDescriptionProvider(venue.id))
        : const AsyncValue<String?>.data(null);
    final text = description.valueOrNull ??
        venue.address ??
        (description.isLoading
            ? tr('Мэдээлэл ачаалж байна…')
            : tr('Тайлбар хараахан нэмэгдээгүй.'));
    final secondary =
        _dark ? AppColors.textSecondaryDark : AppColors.textSecondaryLight;
    final source = venueWebsiteUrl(venue.sourceUrl ?? venue.locationSourceUrl);
    final website = venueWebsiteUrl(venue.websiteUrl);
    // The number of the reviews button: also what was written before the place
    // was registered, which the server's own rating leaves out.
    final reviews =
        ref.watch(placeReviewsProvider((id: venue.id))).valueOrNull;
    final rating = reviews != null && reviews.count > 0
        ? reviews.average
        : venue.rating;
    final card = DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: _dark
                  ? const [Color(0xFF201E35), Color(0xFF111522)]
                  : const [Colors.white, Color(0xFFF4F1FA)]),
          borderRadius: BorderRadius.circular(AppRadii.lg),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withValues(alpha: _dark ? .24 : .08),
                blurRadius: 22,
                offset: const Offset(0, 8))
          ],
        ),
        child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadii.lg),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
                key: const ValueKey('selected-venue-card'),
                constraints: BoxConstraints(maxHeight: height),
                child: SingleChildScrollView(
                    key: ValueKey('${venue.id}:$expanded'),
                    padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                              source == null
                                  ? tr('Байршил баталгаажаагүй · очихын өмнө шалгаарай')
                                  : tr('Байршлын эх сурвалжтай · очихын өмнө шалгаарай'),
                              style: AppTextStyles.bodyXs
                                  .copyWith(color: secondary, height: 1.4)),
                          const SizedBox(height: 9),
                          Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                    child: InkWell(
                                        onTap: () => _openVenue(venue),
                                        borderRadius: BorderRadius.circular(AppRadii.md),
                                        child: Row(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              _photo(venue, 48),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                  child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      children: [
                                                    Text(venue.name,
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: AppTextStyles
                                                            .title
                                                            .copyWith(
                                                                color:
                                                                    _foreground)),
                                                    const SizedBox(height: 3),
                                                    Text(
                                                        [
                                                          venue.typeLabel,
                                                          if (_metersFromMe(
                                                                  venue) !=
                                                              null)
                                                            distanceLabel(
                                                                _metersFromMe(
                                                                    venue)!),
                                                          if (venue.district
                                                                  ?.trim()
                                                                  .isNotEmpty ==
                                                              true)
                                                            venue.district!
                                                        ].join(' · '),
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: AppTextStyles
                                                            .bodySm
                                                            .copyWith(
                                                                color:
                                                                    secondary)),
                                                    const SizedBox(height: 3),
                                                    Wrap(
                                                        spacing: 4,
                                                        crossAxisAlignment:
                                                            WrapCrossAlignment
                                                                .center,
                                                        children: [
                                                          if (rating.isFinite &&
                                                              rating > 0 &&
                                                              rating <= 5) ...[
                                                            Icon(
                                                                Icons
                                                                    .star_rounded,
                                                                size: 15,
                                                                color: _dark
                                                                    ? AppColors
                                                                        .ratingDark
                                                                    : AppColors
                                                                        .ratingLight),
                                                            Text(
                                                                rating
                                                                    .toStringAsFixed(
                                                                        1),
                                                                style: AppTextStyles
                                                                    .bodySm
                                                                    .copyWith(
                                                                        color:
                                                                            _foreground)),
                                                          ] else
                                                            Text(
                                                                venue.communityEnabled
                                                                    ? tr('Үнэлгээ хараахан алга')
                                                                    : tr('Газрын мэдээлэл'),
                                                                style: AppTextStyles
                                                                    .bodyXs
                                                                    .copyWith(
                                                                        color:
                                                                            secondary)),
                                                          if (venue.verified)
                                                            Icon(
                                                                Icons
                                                                    .verified_rounded,
                                                                size: 16,
                                                                color: _accent),
                                                        ]),
                                                  ])),
                                            ]))),
                                IconButton(
                                    tooltip: tr('Сонголт хаах'),
                                    constraints: const BoxConstraints(
                                        minWidth: 44, minHeight: 44),
                                    padding: EdgeInsets.zero,
                                    onPressed: _closeCard,
                                    icon: Icon(AppIcons.close,
                                        size: 19, color: secondary)),
                              ]),
                          _venueStoryStatus(venue),
                          const SizedBox(height: 9),
                          const SizedBox(height: 10),
                          Row(children: [
                            Expanded(
                                child: GradientButton(
                                    label: tr('Чиглэл авах'),
                                    height: 44,
                                    size: GradientButtonSize.md,
                                    icon: const Icon(Icons.directions_outlined,
                                        size: 20),
                                    onPressed: () => _directions(venue))),
                            const SizedBox(width: 10),
                            IconButton.filledTonal(
                                tooltip: saved
                                    ? tr('Хадгалсан газраас хасах')
                                    : tr('Газар хадгалах'),
                                onPressed: _saving ? null : () => _save(venue),
                                style: IconButton.styleFrom(
                                    backgroundColor: _surface,
                                    foregroundColor:
                                        saved ? _accent : _foreground,
                                    minimumSize: const Size(48, 48)),
                                icon: _saving
                                    ? const SizedBox(
                                        width: 18,
                                        height: 18,
                                        child:
                                            OwlLoading(size: 18, compact: true))
                                    : Icon(
                                        saved
                                            ? AppIcons.saveActive
                                            : AppIcons.save,
                                        size: 23,
                                        color: saved ? _accent : _foreground)),
                          ]),
                          Row(children: [
                            Semantics(
                                value: expanded
                                    ? tr('Дэлгэрэнгүй мэдээлэл нээлттэй')
                                    : tr('Дэлгэрэнгүй мэдээлэл хураасан'),
                                child: TextButton.icon(
                                    onPressed: () => setState(() =>
                                        _expandedVenueId =
                                            expanded ? null : venue.id),
                                    style: TextButton.styleFrom(
                                        minimumSize: const Size(0, 44),
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 4)),
                                    icon: Icon(
                                        expanded
                                            ? Icons.expand_less_rounded
                                            : Icons.expand_more_rounded,
                                        size: 20),
                                    label: Text(
                                        expanded ? tr('Хураах') : tr('Дэлгэрэнгүй')))),
                            Expanded(
                                child: Align(
                                    alignment: Alignment.centerRight,
                                    child: _reviewsButton(venue))),
                          ]),
                          if (expanded) ...[
                            Divider(
                                color: _dark
                                    ? AppColors.hairlineDark
                                    : AppColors.hairlineLight,
                                height: 16),
                            Text(text,
                                style: AppTextStyles.bodySm
                                    .copyWith(color: _foreground, height: 1.5)),
                            if (venue.sourceLabel != null) ...[
                              const SizedBox(height: 6),
                              Text(venue.sourceLabel!,
                                  style: AppTextStyles.bodyXs
                                      .copyWith(color: secondary)),
                            ],
                            const SizedBox(height: 8),
                            TextButton.icon(
                                onPressed: () => _showInformation(venue),
                                icon: const Icon(Icons.info_outline_rounded,
                                    size: 17),
                                label: Text(
                                    tr('Мэдээлэл, Google Maps, холбоос'))),
                            if (website != null)
                              TextButton.icon(
                                  onPressed: () => _openExternal(website),
                                  icon: const Icon(Icons.language_rounded,
                                      size: 17),
                                  label: Text(tr('Вэбсайт нээх'))),
                            if (source != null)
                              TextButton.icon(
                                  onPressed: () => _openExternal(source),
                                  icon: const Icon(Icons.open_in_new_rounded,
                                      size: 15),
                                  label: Text(tr('Байршлын эх сурвалж'))),
                          ],
                        ])))));
    if (AppMotion.reduced(context)) return card;
    return AnimatedSize(
        duration: AppMotion.enter,
        curve: Curves.easeOutCubic,
        alignment: Alignment.bottomCenter,
        child: card);
  }
}
