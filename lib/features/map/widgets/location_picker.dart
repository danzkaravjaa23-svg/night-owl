import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../../models/venue.dart';
import '../providers/venue_provider.dart';
import '../services/location_service.dart';
import '../services/nearby_places.dart';
import 'map_tiles.dart';
import '../../../core/l10n/tr.dart';

/// A point on the map, with the name of the place there when one was chosen.
typedef PickedPlace = ({LatLng at, String? name});

/// Full-screen "drop a pin" picker: move the map under the fixed pin and
/// confirm. Returns null when closed without choosing.
Future<LatLng?> pickLocation(BuildContext context,
        {LatLng? initial,
        String? title,
        String? hint,
        String? confirm}) async =>
    (await _open(
            context,
            LocationPickerScreen(
                initial: initial, title: title, hint: hint, confirm: confirm)))
        ?.at;

/// The same, offering the places around the pin by name. With [locate] the map
/// opens at once and goes to where the person is when the phone has found it.
Future<PickedPlace?> pickPlace(BuildContext context,
        {LatLng? here,
        bool locate = false,
        required String title,
        required String hint,
        required String confirm}) =>
    _open(
        context,
        LocationPickerScreen(
            initial: here,
            here: here,
            locate: locate,
            title: title,
            hint: hint,
            confirm: confirm,
            places: true));

Future<PickedPlace?> _open(BuildContext context, LocationPickerScreen screen) =>
    Navigator.of(context, rootNavigator: true).push<PickedPlace>(
        MaterialPageRoute(fullscreenDialog: true, builder: (_) => screen));

class LocationPickerScreen extends ConsumerStatefulWidget {
  final LatLng? initial;

  /// Where the person is, when that is known already.
  final LatLng? here;

  /// Whether to look for it as soon as the map is open.
  final bool locate;
  final String? title, hint, confirm;

  /// Whether to offer the places around the pin.
  final bool places;
  const LocationPickerScreen(
      {super.key,
      this.initial,
      this.here,
      this.locate = false,
      this.title,
      this.hint,
      this.confirm,
      this.places = false});

  /// Sükhbaatar Square: the starting view when no location is set yet.
  static const ulaanbaatar = LatLng(47.9188, 106.9176);

  @override
  ConsumerState<LocationPickerScreen> createState() =>
      _LocationPickerScreenState();
}

class _LocationPickerScreenState extends ConsumerState<LocationPickerScreen> {
  final _map = MapController();
  late LatLng _center = widget.initial ?? LocationPickerScreen.ulaanbaatar;
  late LatLng? _here = widget.here;
  bool _locating = false;

  /// The place of the person is not exact: no name there goes along by itself.
  bool _rough = false;

  /// The map was moved by hand, or to a place that was tapped.
  bool _touched = false;

  /// What the person tapped in the row of places: one of them, which is
  /// forgotten when the map is moved away from it, or only the point.
  Venue? _tapped;
  bool _onlyPoint = false;

  /// The places around the pin, looked up when the map comes to rest.
  List<NearbyPlace>? _near;
  List<Venue>? _nearFrom;
  Timer? _rest;

  @override
  void initState() {
    super.initState();
    if (widget.locate) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _recenter(asked: false));
    }
  }

  @override
  void dispose() {
    _rest?.cancel();
    _map.dispose();
    super.dispose();
  }

  void _moved(MapCamera camera, bool byHand) {
    _center = camera.center;
    if (byHand) _touched = true;
    if (!widget.places) return;
    final tapped = _tapped;
    if (byHand && tapped != null && !isAt(tapped, _center, metres: 25)) {
      _tapped = null;
    }
    _rest?.cancel();
    _rest = Timer(const Duration(milliseconds: 250), () {
      if (mounted) setState(() => _near = null);
    });
  }

  void _choose(Venue venue) {
    setState(() {
      _tapped = venue;
      _onlyPoint = false;
      _touched = true;
    });
    _map.move(LatLng(venue.lat!, venue.lng!), _map.camera.zoom);
  }

  /// Back to where the person is. When nobody [asked] for it, only as long as
  /// the map has not been put somewhere else meanwhile.
  Future<void> _recenter({bool asked = true}) async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      final fix = await LocationService.current();
      if (!mounted) return;
      final here = LatLng(fix.latitude, fix.longitude);
      if (asked) _touched = false;
      setState(() {
        _here = here;
        _rough = fix.rough;
        if (!_touched) _tapped = null;
      });
      if (!_touched) {
        _map.move(here, _map.camera.zoom < 16 ? 16 : _map.camera.zoom);
      }
    } on LocationFailure catch (failure) {
      if (!mounted) return;
      final settings = failure.settings;
      ScaffoldMessenger.of(context).showSnackBar(settings == null
          ? SnackBar(content: Text(failure.message))
          : permissionHint(failure.message, lift: 72, open: settings));
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  /// [place] is the marked one. Its name does not go along when the map was
  /// moved away from it just now, before the row could follow.
  void _confirm(Venue? place) => Navigator.of(context).pop<PickedPlace>((
        at: _center,
        name: place != null && isAt(place, _center) ? place.name : null
      ));

  @override
  Widget build(BuildContext context) {
    final venues = widget.places
        ? ref.watch(venuesProvider).valueOrNull ?? const <Venue>[]
        : const <Venue>[];
    if (_near == null || !identical(venues, _nearFrom)) {
      _near = placesNear(venues, _center);
      _nearFrom = venues;
    }
    final near = _near!;
    final here = _here;
    // Until the phone has answered the pin stands on the middle of the city.
    final waits = widget.locate && _locating && here == null && !_touched;
    final place =
        _onlyPoint ? null : _tapped ?? (_rough || waits ? null : placeAt(near));
    final hint = widget.hint ??
        tr('Газрын зургийг хөдөлгөж улаан цэгийг газрынхаа яг дээр тавина уу.');
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        title: Text(widget.title ?? tr('Байршил сонгох'), style: AppTextStyles.h3),
      ),
      body: Stack(children: [
        FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: _center,
            initialZoom: widget.initial == null ? 13 : 16,
            minZoom: 10,
            maxZoom: 19,
            interactionOptions: InteractionOptions(flags: mapGestures(context)),
            onPositionChanged: _moved,
          ),
          children: [
            TileLayer(
              urlTemplate: AppConstants.mapTileUrl,
              tileProvider: mapTiles,
              maxNativeZoom: 19,
              userAgentPackageName: 'com.nightowl.ub.night_owl_ub',
            ),
            if (here != null)
              MarkerLayer(markers: [
                Marker(
                    point: here, width: 20, height: 20, child: const _HereDot())
              ]),
          ],
        ),
        // The pin stays in the middle; its tip marks the chosen point.
        const IgnorePointer(
          child: Center(
            child: Padding(
              padding: EdgeInsets.only(bottom: 44),
              child: Icon(Icons.location_on_rounded,
                  size: 48,
                  color: Color(0xFFFF3B5C),
                  shadows: [Shadow(color: Color(0x88000000), blurRadius: 8)]),
            ),
          ),
        ),
        Positioned(
          left: 12,
          top: 12,
          right: 12,
          child: IgnorePointer(
            ignoring: !_rough,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                  color: AppColors.bgElevated.withValues(alpha: .92),
                  borderRadius: BorderRadius.circular(AppRadii.md)),
              child: _rough
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                          Text('${LocationFailure.rough().message} $hint',
                              style: AppTextStyles.bodySm),
                          PhoneSettingsButton(color: AppColors.accentText),
                        ])
                  : Text(
                      widget.locate && here != null && !_touched
                          ? tr('Улаан цэг таны байгаа газар дээр байна. Доороос газрын нэрийг сонгоно уу.')
                          : hint,
                      style: AppTextStyles.bodySm),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SafeArea(
            minimum: const EdgeInsets.only(bottom: AppSpacing.x4),
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                        AppSpacing.x2, 0, AppSpacing.x4, AppSpacing.x3),
                    child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                              child: IgnorePointer(
                                  child: Align(
                            alignment: Alignment.bottomLeft,
                            heightFactor: 1,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              color: Colors.black54,
                              child: Text(AppConstants.mapAttribution,
                                  style: AppTextStyles.bodyXs
                                      .copyWith(color: Colors.white)),
                            ),
                          ))),
                          _RecenterButton(busy: _locating, onTap: _recenter),
                        ]),
                  ),
                  if (near.isNotEmpty) _placesRow(near, place),
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: AppSpacing.x4),
                    child: FilledButton.icon(
                      key: const ValueKey('location-picker-confirm'),
                      style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(52)),
                      onPressed: waits ? null : () => _confirm(place),
                      icon: const Icon(Icons.check_rounded),
                      label: Text(widget.confirm ?? tr('Энэ байршлыг сонгох')),
                    ),
                  ),
                ]),
          ),
        ),
      ]),
    );
  }

  /// The places around the pin; the one that is sent along is marked.
  Widget _placesRow(List<NearbyPlace> near, Venue? chosen) =>
      SingleChildScrollView(
        key: const ValueKey('location-picker-places'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.x4, 0, AppSpacing.x2, AppSpacing.x3),
        child: Row(children: [
          for (final item in near)
            _PlaceChip(
                key: ValueKey('location-place-${item.venue.id}'),
                icon: AppIcons.venue,
                title: item.venue.name,
                note: [
                  item.venue.typeLabel,
                  if (item.metres >= 10) tr('{0} м', [item.metres])
                ].join(' · '),
                selected: item.venue.id == chosen?.id,
                onTap: () => _choose(item.venue)),
          _PlaceChip(
              key: const ValueKey('location-place-none'),
              icon: Icons.location_on_outlined,
              title: tr('Зөвхөн цэг'),
              note: tr('Газрын нэргүй'),
              selected: chosen == null,
              onTap: () => setState(() {
                    _tapped = null;
                    _onlyPoint = true;
                  })),
        ]),
      );
}

/// Where the person is.
class _HereDot extends StatelessWidget {
  const _HereDot();

  @override
  Widget build(BuildContext context) => const DecoratedBox(
        decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 6)]),
        child: Padding(
          padding: EdgeInsets.all(AppSpacing.x1),
          child: DecoratedBox(
              decoration: BoxDecoration(
                  color: Colors.blueAccent, shape: BoxShape.circle)),
        ),
      );
}

class _RecenterButton extends StatelessWidget {
  final bool busy;
  final VoidCallback onTap;
  const _RecenterButton({required this.busy, required this.onTap});

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tr('Миний байгаа газар'),
        child: Material(
          key: const ValueKey('location-picker-recenter'),
          color: AppColors.bgElevated,
          shape: const CircleBorder(),
          elevation: 4,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox.square(
              dimension: 52,
              child: Center(
                child: busy
                    ? const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(Icons.my_location_rounded,
                        color: AppColors.accentText),
              ),
            ),
          ),
        ),
      );
}

class _PlaceChip extends StatelessWidget {
  final IconData icon;
  final String title, note;
  final bool selected;
  final VoidCallback onTap;
  const _PlaceChip(
      {super.key,
      required this.icon,
      required this.title,
      required this.note,
      required this.selected,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    final ink = selected ? Colors.white : AppColors.textPrimary;
    return Padding(
      padding: const EdgeInsets.only(right: AppSpacing.x2),
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? AppColors.accentStart : AppColors.bgElevated,
          elevation: 2,
          borderRadius: AppRadii.mdR,
          child: InkWell(
            borderRadius: AppRadii.mdR,
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.x3, vertical: AppSpacing.x2),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(selected ? Icons.check_circle_rounded : icon,
                    size: 20, color: ink),
                const SizedBox(width: AppSpacing.x2),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 180),
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.labelMd.copyWith(color: ink)),
                        Text(note,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTextStyles.bodyXs.copyWith(
                                color: selected
                                    ? Colors.white
                                    : AppColors.textSecondary)),
                      ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
