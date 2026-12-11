/// A circle on the map: a centre and a radius in metres.
typedef MapAround = ({double lat, double lng, double radius});

class LeafletMapController {
  void Function(double lat, double lng, {int zoom})? centerImpl;
  void Function()? fitImpl;
  void Function(double lat, double lng, double radiusMeters)? fitAroundImpl;
  MapAround? Function()? aroundShownImpl;

  void center(double lat, double lng, {int zoom = 15}) =>
      centerImpl?.call(lat, lng, zoom: zoom);

  /// Shows the venues on the map (without the few far-away ones).
  void fitVenues() => fitImpl?.call();

  /// Shows the circle of [radiusMeters] around a point, as large as it fits.
  void fitAround(double lat, double lng, {double radiusMeters = 5000}) =>
      fitAroundImpl?.call(lat, lng, radiusMeters);

  /// The circle the map still shows exactly as [fitAround] left it; null
  /// once the map has been moved or zoomed since, by hand or otherwise.
  MapAround? get aroundShown => aroundShownImpl?.call();
}
