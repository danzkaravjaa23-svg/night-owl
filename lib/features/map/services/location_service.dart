import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import '../../../core/l10n/tr.dart';

class LocationFailure implements Exception {
  final String message;

  /// Refused for good: the phone does not ask again, only its settings help.
  final bool refused;
  const LocationFailure(this.message, {this.refused = false});
}

/// Where the person is, as far as they have allowed it.
typedef LocationFix = ({double latitude, double longitude});

/// The permission prompt appears only after the person taps the location
/// button. Once they have allowed it, later visits may read the position
/// without asking again ([ifAllowed]).
class LocationService {
  /// Tests replace these two; the app never does.
  @visibleForTesting
  static Future<LocationFix> Function()? currentOverride;
  @visibleForTesting
  static Future<LocationFix?> Function()? ifAllowedOverride;

  static Future<LocationFix> current() async {
    final override = currentOverride;
    if (override != null) return override();
    if (!await Geolocator.isLocationServiceEnabled()) {
      throw LocationFailure(
          tr('Төхөөрөмжийн байршлын үйлчилгээг асаана уу.'));
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.deniedForever) {
      throw LocationFailure(
          tr('Тохиргооноос Night Owl-ийн байршлын зөвшөөрлийг нээнэ үү.'),
          refused: true);
    }
    if (permission == LocationPermission.denied) {
      throw LocationFailure(
          tr('Байршлын зөвшөөрөл олгоогүй байна. Газруудыг хайж болно.'));
    }
    try {
      final position = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
          timeLimit: const Duration(seconds: 15));
      return (latitude: position.latitude, longitude: position.longitude);
    } catch (_) {
      throw LocationFailure(
          tr('Байршил авч чадсангүй. Сүлжээ болон зөвшөөрлөө шалгана уу.'));
    }
  }

  /// The position when location is already allowed, without ever asking.
  /// Null when it is not allowed, switched off, or cannot be read quickly.
  static Future<LocationFix?> ifAllowed() async {
    final override = ifAllowedOverride;
    if (override != null) return override();
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      final permission = await Geolocator.checkPermission();
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        return null;
      }
      Position? position;
      try {
        position = await Geolocator.getCurrentPosition(
            desiredAccuracy: LocationAccuracy.medium,
            timeLimit: const Duration(seconds: 6));
      } catch (_) {
        // A slow fix: the last known place is good enough to start with.
        position = await Geolocator.getLastKnownPosition();
      }
      if (position == null) return null;
      return (latitude: position.latitude, longitude: position.longitude);
    } catch (_) {
      return null;
    }
  }
}
