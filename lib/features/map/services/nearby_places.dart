import 'package:latlong2/latlong.dart';

import '../../../core/l10n/tr.dart';
import '../../../models/venue.dart';

/// A place of the catalog and how far it is, in metres.
typedef NearbyPlace = ({Venue venue, int metres});

const _distance = Distance();

/// How far off a phone may put somebody who is inside a place.
const _hereMetres = 60;

/// Whether [at] is where [venue] is, as far as a phone can tell.
bool isAt(Venue venue, LatLng at, {int metres = _hereMetres}) =>
    venue.hasLocation &&
    _distance.as(LengthUnit.Meter, at, LatLng(venue.lat!, venue.lng!)) <=
        metres;

/// The places within [radius] metres of [at]. One where the person may well
/// be and that is registered with Night Owl comes first, then the nearest.
List<NearbyPlace> placesNear(Iterable<Venue> venues, LatLng at,
    {int radius = 150, int limit = 12}) {
  final near = <NearbyPlace>[
    for (final venue in venues)
      // Cheap test first: 0.005 degrees is more than 300 metres here.
      if (venue.hasLocation &&
          (venue.lat! - at.latitude).abs() < 0.005 &&
          (venue.lng! - at.longitude).abs() < 0.005)
        if (_distance
                .as(LengthUnit.Meter, at, LatLng(venue.lat!, venue.lng!))
                .round()
            case final metres when metres <= radius)
          (venue: venue, metres: metres)
  ];
  bool here(NearbyPlace place) =>
      place.venue.communityEnabled && place.metres <= _hereMetres;
  near.sort((a, b) => here(a) == here(b)
      ? a.metres.compareTo(b.metres)
      : here(a)
          ? -1
          : 1);
  return near.take(limit).toList();
}

/// "350 м", "1.2 км".
String distanceLabel(double meters) => meters < 950
    ? tr('{0} м', [(meters / 50).round() * 50])
    : meters < 9950
        ? tr('{0} км', [(meters / 1000).toStringAsFixed(1)])
        : tr('{0} км', [(meters / 1000).round()]);

/// The place the person is most likely at, or null when none is that close.
Venue? placeAt(List<NearbyPlace> near) =>
    near.isNotEmpty && near.first.metres <= _hereMetres
        ? near.first.venue
        : null;

/// The place called [name] at [at], from a message somebody sent.
Venue? placeNamed(Iterable<Venue> venues, String name, LatLng at) {
  for (final place in placesNear(venues, at, limit: 60)) {
    if (place.venue.name.trim().toLowerCase() == name.trim().toLowerCase()) {
      return place.venue;
    }
  }
  return null;
}
