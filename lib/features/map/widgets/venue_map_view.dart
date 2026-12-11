import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:http/http.dart' as http;
import 'package:http/retry.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:url_launcher/url_launcher.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/night_owl_brand.dart';
import '../../../core/widgets/sculpted_icon.dart';
import '../../../core/widgets/app_motion.dart';
import '../../../models/venue_story_activity.dart';
import 'map_controller.dart';
import 'venue_map_label_layout.dart';
import 'venue_story_badge.dart';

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
  static const double individualZoom = 18;

  static double zoomBucket(double zoom) =>
      ((zoom.isFinite ? zoom.clamp(3, 19) : 13) * 2).floor() / 2;

  static List<VenueMarkerGroup> group(List<VenueMapMarker> venues,
      {required double zoom, String? selectedId}) {
    final scale = 256 * math.pow(2, zoomBucket(zoom));
    final sorted = [...venues]..sort((a, b) => a.id.compareTo(b.id));
    if (zoomBucket(zoom) >= individualZoom) {
      return [
        for (final venue in sorted)
          if (venue.id != selectedId) VenueMarkerGroup([venue]),
        for (final venue in sorted)
          if (venue.id == selectedId) VenueMarkerGroup([venue]),
      ];
    }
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

/// Render-only positions for close zoom. The venue coordinates stay untouched.
/// Reserve spaced pin rectangles in world pixels, independent of the viewport
/// and selection. Panning or selecting cannot reshuffle overlapping venues.
abstract class VenuePinLayout {
  static const double horizontalSpacing = 64;
  static const double verticalSpacing = 104;

  static Map<String, LatLng> positions(List<VenueMapMarker> venues,
      {required double zoom,
      double horizontalGap = horizontalSpacing,
      double verticalGap = verticalSpacing}) {
    final scale = 256 * math.pow(2, VenueMarkerGrouping.zoomBucket(zoom));
    final cells = <(int, int), List<Offset>>{};
    final result = <String, LatLng>{};
    final sorted = [...venues]..sort((a, b) => a.id.compareTo(b.id));
    (int, int) cell(Offset p) =>
        ((p.dx / horizontalGap).floor(), (p.dy / verticalGap).floor());
    bool available(Offset p) {
      final key = cell(p);
      for (var x = -1; x <= 1; x++) {
        for (var y = -1; y <= 1; y++) {
          for (final other in cells[(key.$1 + x, key.$2 + y)] ?? <Offset>[]) {
            if ((other.dx - p.dx).abs() < horizontalGap - .001 &&
                (other.dy - p.dy).abs() < verticalGap - .001) {
              return false;
            }
          }
        }
      }
      return true;
    }

    for (final venue in sorted) {
      final sin = math.sin(
          venue.point.latitude.clamp(-85.05112878, 85.05112878) *
              math.pi /
              180);
      final anchor = Offset((venue.point.longitude + 180) / 360 * scale,
          (.5 - math.log((1 + sin) / (1 - sin)) / (4 * math.pi)) * scale);
      var position = anchor;
      // Expanding rectangular rings always find space, even in a building
      // with many venues. Spatial cells keep collision checks local.
      for (var ring = 1; !available(position); ring++) {
        final candidates = <Offset>[
          for (var x = -ring; x <= ring; x++)
            for (var y = -ring; y <= ring; y++)
              if (x.abs() == ring || y.abs() == ring)
                Offset(x * horizontalGap, y * verticalGap)
        ]..sort((a, b) {
            final distance = a.distanceSquared.compareTo(b.distanceSquared);
            if (distance != 0) return distance;
            final vertical = a.dy.compareTo(b.dy);
            return vertical != 0 ? vertical : a.dx.compareTo(b.dx);
          });
        for (final offset in candidates) {
          final candidate = anchor + offset;
          if (available(candidate)) {
            position = candidate;
            break;
          }
        }
      }
      (cells[cell(position)] ??= []).add(position);
      if (position == anchor) {
        result[venue.id] = venue.point;
      } else {
        final mercatorY = math.pi * (1 - 2 * position.dy / scale);
        result[venue.id] = LatLng(
            (2 * math.atan(math.exp(mercatorY)) - math.pi / 2) * 180 / math.pi,
            position.dx / scale * 360 - 180);
      }
    }
    return result;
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
      this.activityCounts,
      this.activityPostCounts,
      this.onVenueTap,
      this.controller});

  @override
  State<GoogleMapView> createState() => _VenueMapState();
}

class _VenueMapState extends State<GoogleMapView> {
  final _map = MapController();

  // One HTTP client and one tile provider for the life of the map. The
  // library's default makes a new provider on every rebuild and aborts the
  // request of a tile it drops; an aborted request resolves to a
  // transparent picture, and a tile that is wanted again in that moment
  // then stays blank (seen at the zoom the map opens on). Requests here
  // always finish, so a tile is either its picture or a reported error.
  late final http.Client _tileClient = RetryClient(http.Client());
  late final NetworkTileProvider _tileProvider = NetworkTileProvider(
      httpClient: _tileClient, abortObsoleteRequests: false);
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
    _tileClient.close();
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
        offset: Offset(0, -widget.bottomInset / 2));
  }

  EdgeInsets _fitPadding(double edge) => EdgeInsets.fromLTRB(
      edge,
      edge,
      edge,
      (edge + widget.bottomInset)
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

  void _zoom(double step) {
    if (_ready) {
      _map.move(_map.camera.center, (_map.camera.zoom + step).clamp(3, 19));
    }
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
          (44 + widget.bottomInset)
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
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: AppMotion.reduced(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: AppMotion.enter, reverseDuration: AppMotion.exit),
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheetContext) {
        openedRoute = ModalRoute.of(sheetContext);
        _groupSheetRoute = openedRoute;
        return SizedBox(
          height: math.min(560, MediaQuery.sizeOf(sheetContext).height * .72),
          child: Column(children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
                child: Row(children: [
                  Expanded(
                      child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        Text('${group.members.length} ойролцоох газар',
                            style: const TextStyle(
                                fontSize: 17, fontWeight: FontWeight.w700)),
                        if (widget.activityCounts != null)
                          Text(
                              _mapActivity(
                                      group.members.map((v) => v.id),
                                      widget.activityCounts,
                                      widget.activityPostCounts)!
                                  .breakdownLabel,
                              style: const TextStyle(fontSize: 12)),
                      ])),
                  IconButton(
                      tooltip: 'Хаах',
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(Icons.close_rounded)),
                ])),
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
                  title: Text(venue.name.isEmpty ? 'Нэргүй газар' : venue.name),
                  subtitle: Text(widget.activityCounts == null
                      ? 'Газрын дэлгэрэнгүйг нээх'
                      : _mapActivity([venue.id], widget.activityCounts,
                              widget.activityPostCounts)!
                          .breakdownLabel),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    if (mounted) widget.onVenueTap?.call(venue.id);
                  },
                );
              },
            )),
          ]),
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
              interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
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
                    tileProvider: _tileProvider,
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
              _control(Icons.add, 'Томруулах', () => _zoom(1)),
              const SizedBox(height: 6),
              _control(Icons.remove, 'Жижигрүүлэх', () => _zoom(-1)),
              const SizedBox(height: 6),
              _control(Icons.center_focus_strong, 'Бүх газрыг харах', _fit),
            ])),
      Positioned(
          left: 4,
          bottom: 4,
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
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(
                          'Газрын зургийн хэсэг ачаалсангүй. Сүлжээгээ шалгаарай.',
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
                          label: const Text('Зураг дахин ачаалах')),
                    ])))),
    ]);
  }

  Widget _control(IconData icon, String label, VoidCallback onTap) => Material(
      color: Theme.of(context).brightness == Brightness.dark
          ? AppColors.bgElevatedDark
          : AppColors.bgElevatedLight,
      borderRadius: BorderRadius.circular(14),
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
  bool _foreground = true;
  double? _cachedZoom;
  String? _cachedSelected;
  List<VenueMapMarker>? _cachedVenues;
  bool? _cachedHasActivity;
  double? _cachedLabelHeight;
  List<VenueMarkerGroup> _groups = [];
  Map<String, LatLng> _pinPositions = {};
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
      _phase.stop();
      _phase.value = 0;
    } else if (!_phase.isAnimating) {
      // One shared, paint-only clock keeps visible emotions alive. Data
      // refreshes preserve its phase and never rebuild tiles/camera per frame.
      _phase.repeat();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncMotion();
  }

  @override
  void didUpdateWidget(_VenueMarkerLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncMotion();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
        _cachedLabelHeight != _labelHeight) {
      _groups = VenueMarkerGrouping.group(widget.venues,
          zoom: zoom, selectedId: widget.selectedId);
      _pinPositions = zoom >= VenueMarkerGrouping.individualZoom
          ? VenuePinLayout.positions(widget.venues,
              zoom: zoom,
              horizontalGap: _labelWidth + 12,
              // Keep placement stable when activity finishes loading.
              verticalGap: 96 + _labelGap + _labelHeight + 12)
          : {};
      _visibleLabelIds = zoom >= VenueMarkerGrouping.individualZoom
          ? widget.venues.map((venue) => venue.id).toSet()
          : VenueMapLabelLayout.visibleIds([
              for (final group in _groups)
                VenueLabelAnchor(
                    id: group.members.first.id,
                    point: group.point,
                    width: group.isCluster ? 64 : 60,
                    above:
                        group.isCluster ? (hasActivity ? 40 : 24) : pinHeight,
                    below: group.isCluster ? (hasActivity ? 40 : 24) : 0,
                    hasLabel: !group.isCluster),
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
    }
    return Stack(children: [
      if (_pinPositions.isNotEmpty)
        IgnorePointer(
            child: PolylineLayer(polylines: [
          for (final venue in widget.venues)
            if (_pinPositions[venue.id] != venue.point)
              Polyline(
                  points: [venue.point, _pinPositions[venue.id]!],
                  strokeWidth: 1.5,
                  color: widget.dark
                      ? const Color(0xCCB6A4FF)
                      : const Color(0xCC7654D6)),
        ])),
      MarkerLayer(markers: [
        for (final group in _groups)
          if (group.isCluster)
            Marker(
                key: ValueKey('venue-group-${group.members.first.id}'),
                point: group.point,
                width: 64,
                height: widget.activityCounts == null ? 48 : 80,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  if (widget.activityCounts != null)
                    IgnorePointer(
                        child: VenueStoryBadge(
                            level: _groupActivity(group).level,
                            phase: _phase,
                            size: 32)),
                  _VenueGroupBubble(
                      count: group.members.length,
                      activity: widget.activityCounts == null
                          ? null
                          : _groupActivity(group),
                      onTap: () => widget.onGroupTap(group)),
                ]))
          else
            _venuePin(group.members.single),
        if (widget.userLocation != null)
          Marker(
              point: widget.userLocation!,
              width: 28,
              height: 28,
              child: Semantics(
                  label: 'Миний байршил',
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

  VenueStoryActivity _groupActivity(VenueMarkerGroup group) => _mapActivity(
      group.members.map((v) => v.id),
      widget.activityCounts,
      widget.activityPostCounts)!;

  Marker _venuePin(VenueMapMarker venue) {
    final activity = _mapActivity(
        [venue.id], widget.activityCounts, widget.activityPostCounts);
    final name = venue.name.trim().isEmpty ? 'Нэргүй газар' : venue.name.trim();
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
        point: _pinPositions[venue.id] ?? venue.point,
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
              borderRadius: BorderRadius.circular(12),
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
          borderRadius: BorderRadius.circular(22),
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
            '$count газар${activity == null ? '' : ' · ${activity!.breakdownLabel}'} · Газруудыг харах',
        child: Semantics(
            button: true,
            label:
                '$count ойролцоох газар${activity == null ? '' : ', ${activity!.breakdownLabel}'}',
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
