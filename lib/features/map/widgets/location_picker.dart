import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';

/// Full-screen "drop a pin" picker: move the map under the fixed pin and
/// confirm. Returns null when closed without choosing.
Future<LatLng?> pickLocation(BuildContext context,
        {LatLng? initial,
        String title = 'Байршил сонгох',
        String hint =
            'Газрын зургийг хөдөлгөж улаан цэгийг газрынхаа яг дээр тавина уу.',
        String confirm = 'Энэ байршлыг сонгох'}) =>
    Navigator.of(context, rootNavigator: true).push<LatLng>(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => LocationPickerScreen(
            initial: initial, title: title, hint: hint, confirm: confirm)));

class LocationPickerScreen extends StatefulWidget {
  final LatLng? initial;
  final String title, hint, confirm;
  const LocationPickerScreen(
      {super.key,
      this.initial,
      this.title = 'Байршил сонгох',
      this.hint =
          'Газрын зургийг хөдөлгөж улаан цэгийг газрынхаа яг дээр тавина уу.',
      this.confirm = 'Энэ байршлыг сонгох'});

  /// Sükhbaatar Square: the starting view when no location is set yet.
  static const ulaanbaatar = LatLng(47.9188, 106.9176);

  @override
  State<LocationPickerScreen> createState() => _LocationPickerScreenState();
}

class _LocationPickerScreenState extends State<LocationPickerScreen> {
  final _map = MapController();
  late LatLng _center = widget.initial ?? LocationPickerScreen.ulaanbaatar;

  @override
  void dispose() {
    _map.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bgBase,
      appBar: AppBar(
        backgroundColor: AppColors.bgBase,
        title: Text(widget.title, style: AppTextStyles.h3),
      ),
      body: Stack(children: [
        FlutterMap(
          mapController: _map,
          options: MapOptions(
            initialCenter: _center,
            initialZoom: widget.initial == null ? 13 : 16,
            minZoom: 10,
            maxZoom: 19,
            interactionOptions: const InteractionOptions(
                flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
            onPositionChanged: (camera, _) => _center = camera.center,
          ),
          children: [
            TileLayer(
              urlTemplate: AppConstants.mapTileUrl,
              maxNativeZoom: 19,
              userAgentPackageName: 'com.nightowl.ub.night_owl_ub',
            ),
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
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                  color: AppColors.bgElevated.withValues(alpha: .92),
                  borderRadius: BorderRadius.circular(AppRadii.md)),
              child: Text(widget.hint, style: AppTextStyles.bodySm),
            ),
          ),
        ),
        Positioned(
          left: 8,
          bottom: 84,
          child: IgnorePointer(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              color: Colors.black54,
              child: Text(AppConstants.mapAttribution,
                  style: AppTextStyles.bodyXs.copyWith(color: Colors.white)),
            ),
          ),
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 0,
          child: SafeArea(
            minimum: const EdgeInsets.only(bottom: 16),
            child: FilledButton.icon(
              key: const ValueKey('location-picker-confirm'),
              style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52)),
              onPressed: () => Navigator.of(context).pop(_center),
              icon: const Icon(Icons.check_rounded),
              label: Text(widget.confirm),
            ),
          ),
        ),
      ]),
    );
  }
}
