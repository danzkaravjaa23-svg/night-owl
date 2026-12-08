/// Places the Night Owl team highlights on the map tab ("Онцлох газрууд").
///
/// Listing details come from the venue itself; photos and longer texts will
/// be added by the venue owners through the business flow and reviewed in the
/// admin console.
class FeaturedPlace {
  final String id;
  final String name;
  final String tagline;
  final String description;
  final String address;
  final String hours;
  final String? phone;
  final String? bookingPhone;
  final String? instagram;
  final String? website;

  /// Facebook page name, searched on Facebook (exact page link not stored).
  final String? facebook;

  /// Bundled logo (light artwork on a transparent background). Empty for
  /// places that come from the server; those use [coverUrl].
  final String logoAsset;

  /// Server venue id when an admin featured this place in the app.
  final String? venueId;

  /// Cover photo of a server venue.
  final String? coverUrl;

  /// Text searched in Google Maps for directions.
  final String mapsQuery;

  const FeaturedPlace({
    required this.id,
    required this.name,
    required this.tagline,
    required this.description,
    required this.address,
    required this.hours,
    required this.logoAsset,
    required this.mapsQuery,
    this.phone,
    this.bookingPhone,
    this.instagram,
    this.website,
    this.facebook,
    this.venueId,
    this.coverUrl,
  });

  Uri? get facebookUri => facebook == null
      ? null
      : Uri.https('www.facebook.com', '/search/top/', {'q': facebook});

  Uri get directionsUri => Uri.https(
      'www.google.com', '/maps/search/', {'api': '1', 'query': mapsQuery});
}

const kFeaturedPlaces = <FeaturedPlace>[
  FeaturedPlace(
    id: 'sugar-lounge-ub',
    name: 'Sugar Lounge',
    tagline: 'Dining · Lounge · Karaoke · Events',
    description:
        'Шөнөө арай илүү амттай болго. Mega Centro-д байрлах lounge: оройн '
        'хоол, коктейль, KTV өрөөнүүд, долоо хоног бүрийн эвент, уран '
        'бүтээлчдийн тоглолт.',
    address: 'Нарны зам 31/2, Mega Centro, 1-р давхар',
    hours: 'Өдөр бүр 11:00 - 04:00',
    phone: '88217108',
    bookingPhone: '80088056',
    instagram: 'sugarlounge.ub',
    website: 'sugarlounge.mn',
    facebook: 'Sugar Lounge UB',
    logoAsset: 'assets/images/featured/sugar_lounge_logo.png',
    mapsQuery: 'Sugar Lounge Mega Centro Ulaanbaatar',
  ),
];
