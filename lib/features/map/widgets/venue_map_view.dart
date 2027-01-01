import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:url_launcher/url_launcher.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/night_owl_brand.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../models/venue_story_activity.dart';
import 'map_controller.dart';
import 'map_tiles.dart';
import 'venue_map_label_layout.dart';
import 'venue_story_badge.dart';
import '../../../core/l10n/tr.dart';

class VenueMapMarker {
  final String id;
  final String name;
  final String type;
  final LatLng point;
  const VenueMapMarker(this.id, this.name, this.type, this.point);

  static List<VenueMapMarker> parse(String json) {
    try {
      final rows = jsonDecode(json);
      if (rows is! List) return [];
      final seen = <String>{};
      return [
        for (final row in rows)
          if (row is Map && row['id'] is String && seen.add(row['id']))
            if (_coordinate(row['lat'], 90) != null &&
                _coordinate(row['lng'], 180) != null)
              VenueMapMarker(
                  row['id'],
                  row['name']?.toString() ?? '',
                  row['type']?.toString() ?? 'venue',
                  LatLng(_coordinate(row['lat'], 90)!,
                      _coordinate(row['lng'], 180)!))
      ];
    } catch (_) {
      return [];
    }
  }

  static double? _coordinate(Object? value, double limit) {
    final number = double.tryParse(value?.toString() ?? '');
    return number != null && number.isFinite && number.abs() <= limit
        ? number
        : null;
  }
}

/// The box that holds the venues without the few far-away ones. One place in
/// another town would otherwise shrink the whole city to a single bubble.
LatLngBounds venueCoreBounds(List<VenueMapMarker> venues) {
  final points = [for (final venue in venues) venue.point];
  if (points.length < 12) return LatLngBounds.fromPoints(points);
  final lats = [for (final p in points) p.latitude]..sort();
  final lngs = [for (final p in points) p.longitude]..sort();
  double at(List<double> sorted, double share) =>
      sorted[((sorted.length - 1) * share).round()];
  return LatLngBounds(LatLng(at(lats, .03), at(lngs, .03)),
      LatLng(at(lats, .97), at(lngs, .97)));
}

/// The box around the circle of [radiusMeters] at [center].
LatLngBounds circleBounds(LatLng center, double radiusMeters) {
  final lat = radiusMeters / 111320;
  final lng = radiusMeters /
      (111320 * math.max(.2, math.cos(center.latitude * math.pi / 180)));
  return LatLngBounds(
      LatLng((center.latitude - lat).clamp(-85.0, 85.0),
          (center.longitude - lng).clamp(-180.0, 180.0)),
      LatLng((center.latitude + lat).clamp(-85.0, 85.0),
          (center.longitude + lng).clamp(-180.0, 180.0)));
}

/// Every marker belongs to exactly one group. The first member anchors its
/// position, so panning never moves a bubble or changes its membership.
class VenueMarkerGroup {
  final List<VenueMapMarker> members;
  VenueMarkerGroup(List<VenueMapMarker> members)
      : members = List.unmodifiable(members);
  LatLng get point => members.first.point;
  bool get isCluster => members.length > 1;
  bool get isCoincident => members.every((member) =>
      (member.point.latitude - point.latitude).abs() < 1e-7 &&
      (member.point.longitude - point.longitude).abs() < 1e-7);
}

/// Deterministic screen-space grouping with a bounded spatial neighborhood.
/// Fixed anchors cannot form a long chain; no all-pairs distance scan is used.
abstract class VenueMarkerGrouping {
  static const double radius = 72;

  /// From this zoom on every venue that stands apart has its own pin, and
  /// the names of a bubble are written under it.
  static const double individualZoom = 18;

  /// How near two venues must be at that zoom to share a bubble: closer than
  /// this their pins would cover each other (about 9 m at zoom 19). They are
  /// never moved apart: a pin and its name stand on the venue's real place.
  static const double closeRadius = 44;

  static double zoomBucket(double zoom) =>
      ((zoom.isFinite ? zoom.clamp(3, 19) : 13) * 2).floor() / 2;

  static List<VenueMarkerGroup> group(List<VenueMapMarker> venues,
      {required double zoom, String? selectedId}) {
    final scale = 256 * math.pow(2, zoomBucket(zoom));
    final sorted = [...venues]..sort((a, b) => a.id.compareTo(b.id));
    final radius = zoomBucket(zoom) >= individualZoom
        ? closeRadius
        : VenueMarkerGrouping.radius;
    final cells = <(int, int), List<int>>{};
    final anchors = <Offset>[];
    final members = <List<VenueMapMarker>>[];
    VenueMapMarker? selected;
    for (final venue in sorted) {
      if (venue.id == selectedId) {
        selected = venue;
        continue;
      }
      final latitude = venue.point.latitude.clamp(-85.05112878, 85.05112878);
      final sin = math.sin(latitude * math.pi / 180);
      final pixel = Offset((venue.point.longitude + 180) / 360 * scale,
          (.5 - math.log((1 + sin) / (1 - sin)) / (4 * math.pi)) * scale);
      final cell = ((pixel.dx / radius).floor(), (pixel.dy / radius).floor());
      int? closest;
      var distance = radius * radius;
      for (var dx = -1; dx <= 1; dx++) {
        for (var dy = -1; dy <= 1; dy++) {
          for (final index in cells[(cell.$1 + dx, cell.$2 + dy)] ?? <int>[]) {
            final candidate = (pixel - anchors[index]).distanceSquared;
            if (candidate < distance ||
                (candidate == distance && closest != null && index < closest)) {
              closest = index;
              distance = candidate;
            }
          }
        }
      }
      if (closest != null) {
        members[closest].add(venue);
      } else {
        final index = members.length;
        anchors.add(pixel);
        members.add([venue]);
        (cells[cell] ??= []).add(index);
      }
    }
    return [
      for (final group in members) VenueMarkerGroup(group),
      if (selected != null) VenueMarkerGroup([selected]),
    ];
  }
}

VenueStoryActivity? _mapActivity(
    Iterable<String> refs, Map<String, int>? totals, Map<String, int>? posts) {
  if (totals == null) return null;
  var count = 0;
  var postCount = 0;
  for (final id in refs.toSet()) {
    count += totals[id] ?? 0;
    postCount += posts?[id] ?? 0;
  }
  return VenueStoryActivity(count: count, postCount: postCount);
}

class GoogleMapView extends StatefulWidget {
  final double lat;
  final double lng;
  final int zoom;
  final String markersJson;
  final String? selectedId;
  final LatLng? userLocation;

  /// When set, the map opens on the circle of [nearbyRadius] metres around
  /// this point (the person, or the city centre) instead of on every venue.
  final LatLng? focusCenter;

  /// Radius of the "near me" circle, in metres; drawn around [userLocation].
  final double nearbyRadius;
  final double bottomInset;
  final double topOverlayInset;

  /// How much of the foot of the map lies under something that stays (the
  /// dock). What is shown is centred above it.
  final double foot;

  /// Null is unavailable/loading; successful totals combine stories and posts.
  final Map<String, int>? activityCounts;
  final Map<String, int>? activityPostCounts;
  final void Function(String venueId)? onVenueTap;
  final LeafletMapController? controller;
  const GoogleMapView(
      {super.key,
      required this.lat,
      required this.lng,
      this.zoom = 13,
      this.markersJson = '[]',
      this.selectedId,
      this.userLocation,
      this.focusCenter,
      this.nearbyRadius = 5000,
      this.bottomInset = 0,
      this.topOverlayInset = 0,
      this.foot = 0,
      this.activityCounts,
      this.activityPostCounts,
      this.onVenueTap,
      this.controller});

  @override
  State<GoogleMapView> createState() => _VenueMapState();
}

class _VenueMapState extends State<GoogleMapView> {
  final _map = MapController();
  bool _ready = false;
  bool _tileError = false;
  int _tileRetry = 0;
  ({double lat, double lng, int zoom})? _pending;
  MapAround? _pendingAround;

  /// The last circle fitted and the camera that fit left behind.
  ({MapAround around, LatLng center, double zoom})? _aroundFit;
  List<VenueMapMarker> _venues = [];
  ModalRoute<dynamic>? _groupSheetRoute;

  @override
  void initState() {
    super.initState();
    _venues = VenueMapMarker.parse(widget.markersJson);
    _attach();
  }

  void _attach() {
    widget.controller?.centerImpl = _center;
    widget.controller?.fitImpl = _fit;
    widget.controller?.fitAroundImpl = _fitAround;
    widget.controller?.aroundShownImpl = _aroundShown;
  }

  void _detach(LeafletMapController? controller) {
    if (controller?.centerImpl == _center) controller?.centerImpl = null;
    if (controller?.fitImpl == _fit) controller?.fitImpl = null;
    if (controller?.fitAroundImpl == _fitAround) {
      controller?.fitAroundImpl = null;
    }
    if (controller?.aroundShownImpl == _aroundShown) {
      controller?.aroundShownImpl = null;
    }
  }

  @override
  void didUpdateWidget(covariant GoogleMapView old) {
    super.didUpdateWidget(old);
    if (!mapEquals(old.activityCounts, widget.activityCounts) ||
        !mapEquals(old.activityPostCounts, widget.activityPostCounts)) {
      // The modal is a separate route: a parent rebuild alone cannot remove
      // the previous viewer's private aggregate text from its open sheet.
      _dismissGroupSheet();
    }
    if (old.controller != widget.controller) {
      _detach(old.controller);
      _attach();
    }
    if (old.markersJson != widget.markersJson) {
      final wasEmpty = _venues.isEmpty;
      _venues = VenueMapMarker.parse(widget.markersJson);
      // With a focus the camera already shows the right neighbourhood.
      if (wasEmpty &&
          _venues.isNotEmpty &&
          _ready &&
          widget.focusCenter == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _fit();
        });
      }
    }
  }

  @override
  void dispose() {
    _dismissGroupSheet();
    _detach(widget.controller);
    _map.dispose();
    super.dispose();
  }

  void _dismissGroupSheet() {
    final route = _groupSheetRoute;
    _groupSheetRoute = null;
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void _center(double lat, double lng, {int zoom = 15}) {
    if (!lat.isFinite || !lng.isFinite || lat.abs() > 90 || lng.abs() > 180) {
      return;
    }
    if (!_ready) {
      _pending = (lat: lat, lng: lng, zoom: zoom);
      _pendingAround = null;
      return;
    }
    _map.move(LatLng(lat, lng), zoom.clamp(3, 19).toDouble(),
        offset: Offset(0, -(widget.bottomInset + widget.foot) / 2));
  }

  EdgeInsets _fitPadding(double edge) => EdgeInsets.fromLTRB(
      edge,
      edge,
      edge,
      (edge + widget.bottomInset + widget.foot)
          .clamp(
              edge,
              (_map.camera.nonRotatedSize.height - 92)
                  .clamp(edge, double.infinity))
          .toDouble());

  /// Shows the circle of [radius] metres around a point as large as it
  /// fits: the neighbourhood first, the rest of the city by zooming out.
  void _fitAround(double lat, double lng, double radius) {
    if (!lat.isFinite ||
        !lng.isFinite ||
        lat.abs() > 90 ||
        lng.abs() > 180 ||
        !radius.isFinite ||
        radius <= 0) {
      return;
    }
    if (!_ready) {
      _pendingAround = (lat: lat, lng: lng, radius: radius);
      _pending = null;
      return;
    }
    _map.fitCamera(CameraFit.bounds(
        bounds: circleBounds(LatLng(lat, lng), radius),
        padding: _fitPadding(8),
        minZoom: 9,
        // Close enough for the 100 m circle (about zoom 17.6 on a phone).
        maxZoom: 18));
    _aroundFit = (
      around: (lat: lat, lng: lng, radius: radius),
      center: _map.camera.center,
      zoom: _map.camera.zoom
    );
  }

  /// The fitted circle while the camera has not moved off it.
  MapAround? _aroundShown() {
    if (!_ready) return _pendingAround;
    final fit = _aroundFit;
    if (fit == null) return null;
    final camera = _map.camera;
    final still = (camera.zoom - fit.zoom).abs() < .01 &&
        (camera.center.latitude - fit.center.latitude).abs() < 1e-5 &&
        (camera.center.longitude - fit.center.longitude).abs() < 1e-5;
    return still ? fit.around : null;
  }

  void _fit() {
    if (!_ready || _venues.isEmpty) return;
    if (_venues.length == 1) {
      final p = _venues.first.point;
      _center(p.latitude, p.longitude);
    } else {
      _map.fitCamera(CameraFit.bounds(
          bounds: venueCoreBounds(_venues),
          padding: _fitPadding(44),
          maxZoom: 16));
    }
  }

  /// About the middle of what is seen above the foot.
  void _zoom(double step) {
    if (!_ready) return;
    final camera = _map.camera;
    final zoom = (camera.zoom + step).clamp(3.0, 19.0);
    _map.move(
        camera.focusedZoomCenter(
            camera.nonRotatedSize.center(Offset(0, -widget.foot / 2)), zoom),
        zoom);
  }

  void _openGroup(VenueMarkerGroup group) {
    if (!_ready || !mounted) return;
    if (group.isCoincident || _map.camera.zoom >= 18.9) {
      _showGroupMembers(group);
      return;
    }
    final height = _map.camera.nonRotatedSize.height;
    final fit = CameraFit.bounds(
      bounds:
          LatLngBounds.fromPoints(group.members.map((v) => v.point).toList()),
      padding: EdgeInsets.fromLTRB(
          40,
          44,
          40,
          (44 + widget.bottomInset + widget.foot)
              .clamp(44, math.max(44, height - 120))
              .toDouble()),
      maxZoom: 19,
    );
    // A small viewport with an open venue card may not permit a closer fit.
    // The member list is then a reachable alternative to a repeated no-op tap.
    if (fit.fit(_map.camera).zoom <= _map.camera.zoom + .1) {
      _showGroupMembers(group);
    } else {
      _map.fitCamera(fit);
    }
  }

  void _showGroupMembers(VenueMarkerGroup group) {
    ModalRoute<dynamic>? openedRoute;
    // Root sheet (DS-02). `_dismissGroupSheet` removes this route from the
    // root navigator, so it still closes when the private counts change.
    showAppSheet<void>(
      context: context,
      builder: (sheetContext) {
        openedRoute = ModalRoute.of(sheetContext);
        _groupSheetRoute = openedRoute;
        // The content takes the bottom inset itself (showAppSheet contract).
        return SafeArea(
          top: false,
          child: SizedBox(
            height:
                math.min(560, MediaQuery.sizeOf(sheetContext).height * .72),
            child: Column(children: [
              AppSheetHeader(
                  title: tr('{0} ойролцоох газар', [group.members.length]),
                  subtitle: widget.activityCounts == null
                      ? null
                      : _mapActivity(group.members.map((v) => v.id),
                              widget.activityCounts, widget.activityPostCounts)!
                          .breakdownLabel,
                  showClose: true),
              Expanded(
                  child: ListView.builder(
                padding: const EdgeInsets.only(bottom: 20),
                itemCount: group.members.length,
                itemBuilder: (_, index) {
                  final venue = group.members[index];
                  return ListTile(
                    key: ValueKey('venue-group-member-${venue.id}'),
                    leading: Container(
                        width: 40,
                        height: 40,
                        padding: const EdgeInsets.all(7),
                        decoration: const BoxDecoration(
                            shape: BoxShape.circle, color: Color(0xFF211737)),
                        child: const NightOwlMark(size: 26)),
                    title:
                        Text(venue.name.isEmpty ? tr('Нэргүй газар') : venue.name),
                    subtitle: Text(widget.activityCounts == null
                        ? tr('Газрын дэлгэрэнгүйг нээх')
                        : _mapActivity([venue.id], widget.activityCounts,
                                widget.activityPostCounts)!
                            .breakdownLabel),
                    trailing: const Icon(AppIcons.forward),
                    onTap: () {
                      Navigator.pop(sheetContext);
                      if (mounted) widget.onVenueTap?.call(venue.id);
                    },
                  );
                },
              )),
            ]),
          ),
        );
      },
    ).whenComplete(() {
      if (_groupSheetRoute == openedRoute) _groupSheetRoute = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tileGeneration = _tileRetry;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Stack(children: [
      FlutterMap(
          mapController: _map,
          options: MapOptions(
              initialCenter: LatLng(widget.lat, widget.lng),
              initialZoom: widget.zoom.toDouble(),
              minZoom: 3,
              maxZoom: 19,
              backgroundColor:
                  dark ? AppColors.bgSurfaceDark : AppColors.bgSurfaceLight,
              interactionOptions:
                  InteractionOptions(flags: mapGestures(context)),
              onMapReady: () {
                _ready = true;
                final pending = _pending;
                final around = _pendingAround;
                final focus = widget.focusCenter;
                _pending = null;
                _pendingAround = null;
                if (pending != null) {
                  _center(pending.lat, pending.lng, zoom: pending.zoom);
                } else if (around != null) {
                  _fitAround(around.lat, around.lng, around.radius);
                } else if (focus != null) {
                  _fitAround(
                      focus.latitude, focus.longitude, widget.nearbyRadius);
                } else if (_venues.isNotEmpty) {
                  _fit();
                }
              }),
          children: [
            ColorFiltered(
                colorFilter: dark
                    ? const ColorFilter.matrix([
                        -.1034,
                        -.3478,
                        -.0351,
                        0,
                        135,
                        -.1034,
                        -.3478,
                        -.0351,
                        0,
                        144,
                        -.1176,
                        -.3955,
                        -.0399,
                        0,
                        176,
                        0,
                        0,
                        0,
                        1,
                        0,
                      ])
                    : const ColorFilter.mode(Colors.transparent, BlendMode.dst),
                child: TileLayer(
                    key: ValueKey(_tileRetry),
                    urlTemplate: AppConstants.mapTileUrl,
                    tileProvider: mapTiles,
                    maxNativeZoom: 19,
                    userAgentPackageName: 'com.nightowl.ub.night_owl_ub',
                    keepBuffer: 2,
                    errorTileCallback: (_, __, ___) {
                      if (!mounted ||
                          _tileError ||
                          tileGeneration != _tileRetry) {
                        return;
                      }
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && tileGeneration == _tileRetry) {
                          setState(() => _tileError = true);
                        }
                      });
                    })),
            if (widget.userLocation != null && widget.nearbyRadius > 0)
              // The "near me" circle: what the map opens on after locating.
              IgnorePointer(
                  child: CircleLayer(circles: [
                CircleMarker(
                    point: widget.userLocation!,
                    radius: widget.nearbyRadius,
                    useRadiusInMeter: true,
                    color: (dark
                            ? AppColors.neonCyanDark
                            : AppColors.neonCyanLight)
                        .withValues(alpha: dark ? .07 : .06),
                    borderColor: (dark
                            ? AppColors.neonCyanDark
                            : AppColors.neonCyanLight)
                        .withValues(alpha: .55),
                    borderStrokeWidth: 1.5)
              ])),
            _VenueMarkerLayer(
                venues: _venues,
                selectedId: widget.selectedId,
                userLocation: widget.userLocation,
                dark: dark,
                activityCounts: widget.activityCounts,
                activityPostCounts: widget.activityPostCounts,
                onVenueTap: widget.onVenueTap,
                onGroupTap: _openGroup),
          ]),
      if (widget.bottomInset == 0)
        Positioned(
            right: 12,
            top: 12,
            child: Column(children: [
              _control(Icons.add, tr('Томруулах'), () => _zoom(1)),
              const SizedBox(height: 6),
              _control(Icons.remove, tr('Жижигрүүлэх##Zoom out'), () => _zoom(-1)),
              const SizedBox(height: 6),
              _control(Icons.center_focus_strong, tr('Бүх газрыг харах'), _fit),
            ])),
      Positioned(
          left: 4,
          bottom: 4 + widget.foot,
          child: Container(
              color: dark
                  ? const Color(0xE60B0D17)
                  : Colors.white.withValues(alpha: .94),
              child: InkWell(
                  onTap: () =>
                      launchUrl(Uri.parse(AppConstants.mapAttributionUrl)),
                  child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Text(AppConstants.mapAttribution,
                          style: TextStyle(
                              fontSize: 10,
                              color: dark
                                  ? const Color(0xFFB9B8CE)
                                  : AppColors.textSecondaryLight)))))),
      if (_tileError)
        Positioned(
            left: 12,
            right: 70,
            top: 12 + widget.topOverlayInset,
            child: Material(
                color: AppColors.bgElevated,
                borderRadius: BorderRadius.circular(AppRadii.md),
                child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(
                          tr('Газрын зургийн хэсэг ачаалсангүй. Сүлжээгээ шалгаарай.'),
                          style: TextStyle(
                              color: AppColors.textSecondary, fontSize: 12)),
                      TextButton.icon(
                          onPressed: () => setState(() {
                                _tileError = false;
                                _tileRetry++;
                              }),
                          icon: SculptedIcon(Icons.refresh_rounded,
                              size: 16,
                              color: dark
                                  ? AppColors.neonCyanDark
                                  : AppColors.neonCyanLight,
                              onDark: dark),
                          label: Text(tr('Зураг дахин ачаалах'))),
                    ])))),
    ]);
  }

  Widget _control(IconData icon, String label, VoidCallback onTap) => Material(
      color: Theme.of(context).brightness == Brightness.dark
          ? AppColors.bgElevatedDark
          : AppColors.bgElevatedLight,
      borderRadius: BorderRadius.circular(AppRadii.md),
      elevation: 2,
      child: IconButton(
          onPressed: onTap,
          tooltip: label,
          icon: SculptedIcon(icon,
              size: 22,
              color: Theme.of(context).brightness == Brightness.dark
                  ? AppColors.neonCyanDark
                  : AppColors.neonCyanLight,
              onDark: Theme.of(context).brightness == Brightness.dark)));
}

class _VenueMarkerLayer extends StatefulWidget {
  final List<VenueMapMarker> venues;
  final String? selectedId;
  final LatLng? userLocation;
  final bool dark;
  final Map<String, int>? activityCounts;
  final Map<String, int>? activityPostCounts;
  final void Function(String)? onVenueTap;
  final void Function(VenueMarkerGroup) onGroupTap;
  const _VenueMarkerLayer(
      {required this.venues,
      required this.selectedId,
      required this.userLocation,
      required this.dark,
      required this.activityCounts,
      required this.activityPostCounts,
      required this.onVenueTap,
      required this.onGroupTap});

  @override
  State<_VenueMarkerLayer> createState() => _VenueMarkerLayerState();
}

class _VenueMarkerLayerState extends State<_VenueMarkerLayer>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _phase =
      AnimationController(vsync: this, duration: const Duration(seconds: 6));
  Timer? _clock;
  ModalRoute<dynamic>? _page;
  NavigatorState? _root;
  bool _foreground = true;

  /// The pins as they are drawn. Moving the map asks for them with every
  /// frame: only other places, numbers or words make them anew.
  Widget? _layer;
  double? _cachedZoom;
  String? _cachedSelected;
  List<VenueMapMarker>? _cachedVenues;
  bool? _cachedHasActivity;
  double? _cachedLabelHeight;
  String? _cachedLanguage;
  List<VenueMarkerGroup> _groups = [];
  Set<String> _visibleLabelIds = {};
  static const _labelWidth = 148.0;
  static const _labelGap = 4.0;
  static const _labelFontSize = 12.5;
  double _labelHeight = 30;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  void _syncMotion() {
    if (!_foreground ||
        !TickerMode.of(context) ||
        AppMotion.reduced(context) ||
        widget.activityCounts == null) {
      _clock?.cancel();
      _clock = null;
      if (_phase.value != 0) _phase.value = 0;
    } else {
      // One shared, paint-only clock keeps visible emotions alive. Data
      // refreshes preserve its phase and never rebuild tiles/camera per frame.
      // A round takes six seconds, in steps of a twentieth of a second: a
      // ticker would draw the map again with every frame of the screen.
      _clock ??= Timer.periodic(const Duration(milliseconds: 50), (_) {
        if (!_covered) _phase.value = (_phase.value + 1 / 120) % 1;
      });
    }
  }

  /// Under a window or another page nobody watches the owls.
  bool get _covered =>
      _page?.isCurrent == false || (_root?.canPop() ?? false);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _page = ModalRoute.of(context);
    _root = Navigator.maybeOf(context, rootNavigator: true);
    _syncMotion();
  }

  @override
  void didUpdateWidget(_VenueMarkerLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncMotion();
    // The taps are not among them: they are looked up when they happen.
    if (oldWidget.dark != widget.dark ||
        oldWidget.userLocation != widget.userLocation ||
        !mapEquals(oldWidget.activityCounts, widget.activityCounts) ||
        !mapEquals(oldWidget.activityPostCounts, widget.activityPostCounts)) {
      _layer = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncMotion();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock?.cancel();
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final zoom = VenueMarkerGrouping.zoomBucket(MapCamera.of(context).zoom);
    final hasActivity = widget.activityCounts != null;
    // Reserve actual scaled text space instead of shrinking accessibility text.
    _labelHeight = math.max(
        30,
        (MediaQuery.textScalerOf(context).scale(_labelFontSize) * 1.2)
                .ceilToDouble() +
            12);
    final pinHeight = hasActivity ? 96.0 : 64.0;
    if (_cachedZoom != zoom ||
        _cachedSelected != widget.selectedId ||
        _cachedVenues != widget.venues ||
        _cachedHasActivity != hasActivity ||
        _cachedLabelHeight != _labelHeight ||
        _cachedLanguage != appLanguage) {
      _layer = null;
      _groups = VenueMarkerGrouping.group(widget.venues,
          zoom: zoom, selectedId: widget.selectedId);
      final close = zoom >= VenueMarkerGrouping.individualZoom;
      _visibleLabelIds = VenueMapLabelLayout.visibleIds([
        for (final group in _groups)
          VenueLabelAnchor(
              id: group.members.first.id,
              point: group.point,
              width: group.isCluster ? 64 : 60,
              above: group.isCluster ? (hasActivity ? 40 : 24) : pinHeight,
              below: group.isCluster ? (hasActivity ? 40 : 24) : 0,
              // Only what can be shown is measured: it is the slow part.
              labelWidth: close || !group.isCluster
                  ? _widthOf(_labelOf(group))
                  : null,
              hasLabel: close || !group.isCluster),
      ],
          zoom: zoom,
          labelWidth: _labelWidth,
          labelHeight: _labelHeight,
          gap: _labelGap,
          selectedId: widget.selectedId);
      _cachedZoom = zoom;
      _cachedSelected = widget.selectedId;
      _cachedVenues = widget.venues;
      _cachedHasActivity = hasActivity;
      _cachedLabelHeight = _labelHeight;
      _cachedLanguage = appLanguage;
    }
    return _layer ??= Stack(children: [
      MarkerLayer(markers: [
        for (final group in _groups)
          if (group.isCluster)
            _groupMarker(group)
          else
            _venuePin(group.members.single),
        if (widget.userLocation != null)
          Marker(
              point: widget.userLocation!,
              width: 28,
              height: 28,
              child: Semantics(
                  label: tr('Миний байршил'),
                  child: Container(
                      decoration: BoxDecoration(
                          color: const Color(0xFF2563EB),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 3),
                          boxShadow: const [
                        BoxShadow(color: Color(0x662563EB), blurRadius: 12)
                      ])))),
      ]),
    ]);
  }

  /// "Shashlik House" for one venue, "Shashlik House +2" for a bubble.
  static String _labelOf(VenueMarkerGroup group) {
    final name = group.members.first.name.trim();
    final shown = name.isEmpty ? tr('Нэргүй газар') : name;
    return group.isCluster ? '$shown +${group.members.length - 1}' : shown;
  }

  /// How wide the caption of [label] really is, so that short names leave
  /// room for their neighbours'.
  double _widthOf(String label) {
    final scaler = MediaQuery.textScalerOf(context);
    final key = (label, scaler.scale(_labelFontSize));
    return _measured[key] ??= () {
      final text = TextPainter(
          text: TextSpan(
              text: label,
              style: DefaultTextStyle.of(context).style.merge(const TextStyle(
                  fontSize: _labelFontSize,
                  height: 1.2,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -.1))),
          textScaler: scaler,
          maxLines: 1,
          textDirection: TextDirection.ltr)
        ..layout();
      final width = math.min(_labelWidth, text.width.ceilToDouble() + 26);
      text.dispose();
      return width;
    }();
  }

  static final _measured = <(String, double), double>{};

  Marker _groupMarker(VenueMarkerGroup group) {
    final hasActivity = widget.activityCounts != null;
    final showLabel = _visibleLabelIds.contains(group.members.first.id);
    final bubble = hasActivity ? 80.0 : 48.0;
    final height = bubble + (showLabel ? _labelGap + _labelHeight : 0);
    final width = showLabel ? _labelWidth : 64.0;
    final activity = hasActivity ? _groupActivity(group) : null;
    return Marker(
        key: ValueKey('venue-group-${group.members.first.id}'),
        point: group.point,
        width: width,
        height: height,
        // The bubble stays centred on the place; names hang below it.
        alignment: Marker.computePixelAlignment(
            width: width, height: height, left: width / 2, top: bubble / 2),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(
            height: bubble,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (activity != null)
                IgnorePointer(
                    child: VenueStoryBadge(
                        level: activity.level, phase: _phase, size: 32)),
              _VenueGroupBubble(
                  count: group.members.length,
                  activity: activity,
                  onTap: () => widget.onGroupTap(group)),
            ]),
          ),
          if (showLabel) ...[
            const SizedBox(height: _labelGap),
            GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.onGroupTap(group),
                child: _VenueNameLabel(
                    key: ValueKey('venue-name-${group.members.first.id}'),
                    name: _labelOf(group),
                    dark: widget.dark,
                    selected: false,
                    height: _labelHeight)),
          ],
        ]));
  }

  VenueStoryActivity _groupActivity(VenueMarkerGroup group) => _mapActivity(
      group.members.map((v) => v.id),
      widget.activityCounts,
      widget.activityPostCounts)!;

  Marker _venuePin(VenueMapMarker venue) {
    final activity = _mapActivity(
        [venue.id], widget.activityCounts, widget.activityPostCounts);
    final name = venue.name.trim().isEmpty ? tr('Нэргүй газар') : venue.name.trim();
    final selected = venue.id == widget.selectedId;
    final showLabel = _visibleLabelIds.contains(venue.id);
    final pinHeight = activity == null ? 64.0 : 96.0;
    final height = pinHeight + (showLabel ? _labelGap + _labelHeight : 0);
    final width = showLabel ? _labelWidth : 60.0;
    final description = activity == null
        ? name
        : '$name · ${activity.breakdownLabel} · ${activity.level.label}';
    return Marker(
        key: ValueKey(venue.id),
        point: venue.point,
        width: width,
        height: height,
        // The pin tip stays on its coordinate; the name lives below that tip.
        alignment: Marker.computePixelAlignment(
            width: width, height: height, left: width / 2, top: pinHeight),
        child: Semantics(
            label: description,
            excludeSemantics: true,
            button: true,
            selected: selected,
            onTap: widget.onVenueTap == null
                ? null
                : () => widget.onVenueTap!(venue.id),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              // Keep the tooltip and its hit area inside the pin body.
              // A wide caption must not block a neighboring pin's taps.
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.onVenueTap?.call(venue.id),
                child: Tooltip(
                  message: description,
                  child: SizedBox(
                    width: 60,
                    height: pinHeight,
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      if (activity != null)
                        VenueStoryBadge(
                            level: activity.level, phase: _phase, size: 32),
                      SizedBox(
                          width: 52,
                          height: 64,
                          child: CustomPaint(
                              painter: _OwlPinPainter(
                                  dark: widget.dark, selected: selected),
                              child: const Padding(
                                  padding: EdgeInsets.fromLTRB(10, 8, 10, 24),
                                  child: NightOwlMark(size: 30)))),
                    ]),
                  ),
                ),
              ),
              if (showLabel) ...[
                const SizedBox(height: _labelGap),
                GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => widget.onVenueTap?.call(venue.id),
                    child: _VenueNameLabel(
                        key: ValueKey('venue-name-${venue.id}'),
                        name: name,
                        dark: widget.dark,
                        selected: selected,
                        height: _labelHeight)),
              ],
            ])));
  }
}

/// A quiet, legible caption. No blur or ticker per label: the emotion above the
/// pin owns motion, while this surface only eases its selection highlight.
class _VenueNameLabel extends StatelessWidget {
  final String name;
  final bool dark;
  final bool selected;
  final double height;
  const _VenueNameLabel(
      {super.key,
      required this.name,
      required this.dark,
      required this.selected,
      required this.height});

  @override
  Widget build(BuildContext context) {
    final ink = selected
        ? Colors.white
        : dark
            ? const Color(0xFFF0EBFF)
            : const Color(0xFF34274B);
    return SizedBox(
      // Text scaling updates the marker's geometry immediately. Animate only
      // the surface, so shrinking text cannot temporarily overflow the marker.
      height: height,
      child: AnimatedContainer(
          duration:
              AppMotion.duration(context, const Duration(milliseconds: 180)),
          curve: Curves.easeOutCubic,
          constraints: const BoxConstraints(
              maxWidth: _VenueMarkerLayerState._labelWidth),
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadii.md),
              gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: selected
                      ? const [Color(0xFF8966DC), Color(0xFF6040AF)]
                      : dark
                          ? const [Color(0xF52A2540), Color(0xF5191C2C)]
                          : const [Color(0xFFFEFCFF), Color(0xFFF2EDF9)]),
              border: Border.all(
                  color: selected
                      ? const Color(0xFFD2BEFF)
                      : dark
                          ? const Color(0x997D6B9F)
                          : const Color(0xFFD1C3E9)),
              boxShadow: [
                BoxShadow(
                    color: Colors.black.withValues(alpha: dark ? .28 : .12),
                    offset: const Offset(0, 3),
                    blurRadius: 7),
                if (selected)
                  const BoxShadow(color: Color(0x387654D6), blurRadius: 12),
              ]),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
                child: Text(name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        color: ink,
                        fontSize: _VenueMarkerLayerState._labelFontSize,
                        height: 1.2,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.1))),
            if (selected) ...[
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, size: 14, color: ink),
            ],
          ])),
    );
  }
}

class _VenueGroupBubble extends StatelessWidget {
  final int count;
  final VenueStoryActivity? activity;
  final VoidCallback onTap;
  const _VenueGroupBubble(
      {required this.count, this.activity, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final bubble = Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadii.lg),
          gradient: const LinearGradient(colors: [
            Color(0xFF9879EC),
            Color(0xFF7654D6),
            Color(0xFF503294)
          ]),
          border: Border.all(color: const Color(0xFFBCA6F8)),
          boxShadow: const [
            BoxShadow(
                color: Color(0x55301B57), offset: Offset(0, 2), blurRadius: 4)
          ]),
      child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const NightOwlMark(size: 18),
            const SizedBox(width: 3),
            Text('$count',
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w800)),
          ])),
    );
    return Tooltip(
        message:
            tr('{0} газар{1} · Газруудыг харах', [count, activity == null ? '' : ' · ${activity!.breakdownLabel}']),
        child: Semantics(
            button: true,
            label:
                tr('{0} ойролцоох газар{1}', [count, activity == null ? '' : ', ${activity!.breakdownLabel}']),
            child: PressFeedback(
                pressedScale: .96,
                hover: false,
                child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onTap,
                    child: Center(child: bubble)))));
  }
}

class _OwlPinPainter extends CustomPainter {
  final bool selected;
  final bool dark;
  const _OwlPinPainter({required this.selected, required this.dark});
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(size.width / 2, size.height)
      ..cubicTo(size.width * .3, size.height * .7, 0, size.height * .52, 0,
          size.height * .36)
      ..cubicTo(0, -size.height * .12, size.width, -size.height * .12,
          size.width, size.height * .36)
      ..cubicTo(size.width, size.height * .52, size.width * .7,
          size.height * .7, size.width / 2, size.height)
      ..close();
    canvas.drawShadow(path, Colors.black.withValues(alpha: dark ? .8 : .28),
        selected ? 8 : 4, true);
    final base =
        selected && dark ? const Color(0xFFB6A4FF) : const Color(0xFF7654D6);
    canvas.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color.lerp(base, Colors.white, .26)!,
                base,
                Color.lerp(base, const Color(0xFF25114A), .30)!
              ],
              stops: const [
                0,
                .46,
                1
              ]).createShader(Offset.zero & size));
    canvas.drawPath(
        path,
        Paint()
          ..color = selected && dark
              ? const Color(0xFFE5DEFF)
              : const Color(0xFF9680EA)
          ..style = PaintingStyle.stroke
          ..strokeWidth = selected ? 2 : 1);
  }

  @override
  bool shouldRepaint(covariant _OwlPinPainter old) =>
      selected != old.selected || dark != old.dark;
}
