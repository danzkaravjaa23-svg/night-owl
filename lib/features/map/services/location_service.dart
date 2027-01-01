import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import '../../../core/l10n/tr.dart';

class LocationFailure implements Exception {
  final String message;

  /// Refused for good: the phone does not ask again, only its settings help.
  final bool refused;

  /// The location of the whole phone is switched off.
  final bool off;
  const LocationFailure(this.message, {this.refused = false, this.off = false});

  /// What to say about a [LocationFix] that is only rough: the exact place was
  /// refused, or could not be found again.
  LocationFailure.rough()
      : this(tr('Таны байршил зөвхөн ойролцоогоор тодорхойлогдлоо.'),
            refused: true);

  /// The page of the phone's settings that helps; null when none does.
  Future<bool> Function()? get settings => refused
      ? Geolocator.openAppSettings
      : off
          ? Geolocator.openLocationSettings
          : null;
}

/// Where the person is, as far as they have allowed it. A [rough] place may be
/// kilometres off and must not pass for the exact one.
typedef LocationFix = ({double latitude, double longitude, bool rough});

/// The permission prompt appears only after the person taps the location
/// button. Once they have allowed it, later visits may read the position
/// without asking again ([ifAllowed]).
class LocationService {
  /// Tests replace these two; the app never does.
  @visibleForTesting
  static Future<LocationFix> Function()? currentOverride;
  @visibleForTesting
  static Future<LocationFix?> Function()? ifAllowedOverride;

  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// "No" was said to the question of Google's service, which wants more
  /// switched on than the location. It is not asked again: the phone finds its
  /// place by itself, only slower.
  static bool _withoutGoogle = false;

  static Future<LocationFix> current() async {
    final override = currentOverride;
    if (override != null) return override();
    try {
      // Android says it below, after its own question to switch it on. Asked
      // for it here, Google's service ends the app on some phones.
      if (!_android && !await Geolocator.isLocationServiceEnabled()) {
        throw const LocationServiceDisabledException();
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
      return _fix(await _read());
    } on LocationFailure {
      rethrow;
    } on LocationServiceDisabledException {
      throw LocationFailure(tr('Төхөөрөмжийн байршлын үйлчилгээг асаана уу.'),
          off: true);
    } catch (_) {
      // Indoors, or without Google's services, the last place is all there is.
      final last = await _last();
      if (last != null) return last;
      throw LocationFailure(
          tr('Байршил авч чадсангүй. Сүлжээ болон зөвшөөрлөө шалгана уу.'));
    }
  }

  static Future<Position> _read() async {
    Future<Position> read({required bool own}) => Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        forceAndroidLocationManager: own,
        timeLimit: const Duration(seconds: 15));
    try {
      return await read(own: _withoutGoogle);
    } on LocationServiceDisabledException {
      if (!_android || _withoutGoogle) rethrow;
      final position = await read(own: true);
      _withoutGoogle = true;
      return position;
    }
  }

  static LocationFix _fix(Position at, {bool old = false}) => (
        latitude: at.latitude,
        longitude: at.longitude,
        // The "approximate" place of Android and iPhones is kilometres off.
        rough: old || at.accuracy > 300,
      );

  /// The last place any app of the phone has read; rough once the person may
  /// have gone on.
  static Future<LocationFix?> _last() async {
    try {
      final at = await Geolocator.getLastKnownPosition();
      if (at == null) return null;
      return _fix(at,
          old: DateTime.now().difference(at.timestamp) >
              const Duration(minutes: 2));
    } catch (_) {
      return null; // A browser keeps none.
    }
  }

  /// The position when location is already allowed, without ever asking.
  /// Null when it is not allowed, switched off, or cannot be read quickly.
  static Future<LocationFix?> ifAllowed() async {
    final override = ifAllowedOverride;
    if (override != null) return override();
    try {
      final permission = await Geolocator.checkPermission();
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        return null;
      }
      if (!_android && !await Geolocator.isLocationServiceEnabled()) {
        return null;
      }
      // Google's service may ask to switch more on, and here nobody has tapped
      // anything. Android's own reader never asks, but up to Android 11 it
      // knows only the satellites: a place read a moment ago comes first, and
      // indoors the last one has to do.
      final last = _android ? await _last() : null;
      if (last != null && !last.rough) return last;
      try {
        return _fix(await Geolocator.getCurrentPosition(
            desiredAccuracy: LocationAccuracy.medium,
            forceAndroidLocationManager: true,
            timeLimit: const Duration(seconds: 6)));
      } catch (_) {
        // A slow fix: the last known place is good enough to start with.
        return last ?? await _last();
      }
    } catch (_) {
      return null;
    }
  }
}
