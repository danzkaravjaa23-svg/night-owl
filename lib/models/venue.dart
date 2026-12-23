// Venue — pub / lounge / nightclub / restaurant / rooftop
// Optional fields remain nullable when the database has no verified value.
import 'venue_location.dart';
import '../core/l10n/tr.dart';

class Venue {
  final String id;
  final String name;
  final String type;
  final String? address;
  final String? district;
  final double? lat;
  final double? lng;
  final String? locationSourceUrl;

  /// Supplemental public map records have no UUID/backend community contract.
  final bool communityEnabled;
  final String? sourceLabel;
  final String? sourceUrl;
  final DateTime? sourceRetrievedAt;
  final String? websiteUrl;

  /// Canonical catalog refs folded into this map pin by catalog deduplication.
  /// A story may still point at the original OSM ref after a UUID venue wins.
  final List<String> catalogAliases;

  /// Preserve OSM's native expression; do not guess today's opening status.
  final String? sourceOpeningHours;
  final String? coverUrl; // эзний оруулсан нүүр зураг
  final List<String> photos;
  final String? phone;
  final String? openTime;
  final String? closeTime;
  final bool verified;
  final bool isOpen;
  final int checkinCount; // бодит цагийн check-in тоо
  final double rating;
  final Map<String, String> openingHours; // {'mon': '21:00-05:00', ...}
  final DateTime createdAt;

  const Venue({
    required this.id,
    required this.name,
    required this.type,
    this.address,
    this.district,
    this.lat,
    this.lng,
    this.locationSourceUrl,
    this.communityEnabled = true,
    this.sourceLabel,
    this.sourceUrl,
    this.sourceRetrievedAt,
    this.websiteUrl,
    this.catalogAliases = const [],
    this.sourceOpeningHours,
    this.coverUrl,
    this.photos = const [],
    this.phone,
    this.openTime,
    this.closeTime,
    this.verified = false,
    this.isOpen = false,
    this.checkinCount = 0,
    this.rating = 0,
    this.openingHours = const {},
    required this.createdAt,
  });

  factory Venue.fromJson(Map<String, dynamic> json) {
    final location = VenueLocation.resolve(
        json['name'] as String? ?? '',
        double.tryParse(json['lat']?.toString() ?? ''),
        double.tryParse(json['lng']?.toString() ?? ''));
    return Venue(
      id: json['id'] as String,
      name: json['name'] as String? ?? '',
      type: json['venue_type'] as String? ?? json['type'] as String? ?? 'venue',
      address: json['address'] as String?,
      district: json['district'] as String?,
      lat: location.lat,
      lng: location.lng,
      locationSourceUrl: location.sourceUrl,
      communityEnabled: json['community_enabled'] as bool? ?? true,
      sourceLabel: json['source_label'] as String? ??
          (location.sourceUrl == null ? null : 'OpenStreetMap'),
      sourceUrl: json['source_url'] as String? ?? location.sourceUrl,
      sourceRetrievedAt:
          DateTime.tryParse(json['source_retrieved_at']?.toString() ?? ''),
      websiteUrl: json['website_url'] as String?,
      sourceOpeningHours: json['source_opening_hours'] as String?,
      coverUrl: json['cover_url'] as String?,
      photos: List<String>.from(json['photos'] ?? []),
      phone: json['phone'] as String?,
      openTime: json['open_time'] as String?,
      closeTime: json['close_time'] as String?,
      verified: json['verified'] as bool? ?? false,
      isOpen: json['is_open'] as bool? ?? false,
      checkinCount: (json['checkin_count'] as num?)?.toInt() ?? 0,
      rating: (json['rating'] as num?)?.toDouble() ?? 0,
      openingHours: Map<String, String>.from(json['opening_hours'] ?? {}),
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now(),
    );
  }

  bool get hasLocation =>
      lat != null &&
      lng != null &&
      lat!.isFinite &&
      lng!.isFinite &&
      lat!.abs() <= 90 &&
      lng!.abs() <= 180 &&
      !(lat == 0 && lng == 0);

  // These load-test rows are documented in supabase_cleanup_fake_venues.sql.
  bool get isDemo => RegExp(r' #\d+$').hasMatch(name);

  /// Preserve owned/community values while adding independently sourced fields.
  Venue withSupplementalDetails(Venue supplement) => Venue(
        id: id,
        name: name,
        type: type,
        address: address ?? supplement.address,
        district: district ?? supplement.district,
        lat: hasLocation ? lat : supplement.lat,
        lng: hasLocation ? lng : supplement.lng,
        locationSourceUrl: locationSourceUrl ?? supplement.sourceUrl,
        communityEnabled: communityEnabled,
        sourceLabel: sourceLabel ?? supplement.sourceLabel,
        sourceUrl: sourceUrl ?? supplement.sourceUrl,
        sourceRetrievedAt: sourceRetrievedAt ?? supplement.sourceRetrievedAt,
        websiteUrl: websiteUrl ?? supplement.websiteUrl,
        catalogAliases: List.unmodifiable({
          ...catalogAliases,
          if (supplement.id != id) supplement.id,
          ...supplement.catalogAliases.where((ref) => ref != id),
        }),
        sourceOpeningHours: sourceOpeningHours ?? supplement.sourceOpeningHours,
        coverUrl: coverUrl,
        photos: photos,
        phone: phone ?? supplement.phone,
        openTime: openTime,
        closeTime: closeTime,
        verified: verified,
        isOpen: isOpen,
        checkinCount: checkinCount,
        rating: rating,
        openingHours: openingHours,
        createdAt: createdAt,
      );

  /// null means hours are unknown; do not advertise an unverified open status.
  bool? isOpenAt(DateTime now) {
    final local = now.toUtc().add(const Duration(hours: 8));
    final start = _minutes(openTime);
    final end = _minutes(closeTime);
    if (start == null || end == null) return null;
    final minute = local.hour * 60 + local.minute;
    if (start == end) return null;
    return start < end
        ? minute >= start && minute < end
        : minute >= start || minute < end;
  }

  static int? _minutes(String? time) {
    final match = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2})?$')
        .firstMatch(time?.trim() ?? '');
    if (match == null) return null;
    final hour = int.parse(match[1]!);
    final minute = int.parse(match[2]!);
    return hour < 24 && minute < 60 ? hour * 60 + minute : null;
  }

  String get emoji => switch (type) {
        'bar' => '🍸',
        'karaoke' => '🎤',
        'jazz' => '🎷',
        'pub' => '🍺',
        'lounge' => '🍸',
        'nightclub' => '🎧',
        'restaurant' => '🍽️',
        'cafe' => '☕',
        'rooftop' => '🌃',
        _ => '🎵',
      };

  /// The kind of place, in the app's language (the stored key stays
  /// English). The same names the place editor offers.
  String get typeLabel => typeLabelOf(type);
  static String typeLabelOf(String? type) => switch (type) {
        'bar' => tr('Бар'),
        'karaoke' => tr('Караоке'),
        'jazz' => tr('Жазз'),
        'pub' => tr('Паб'),
        'lounge' => tr('Лаунж'),
        'nightclub' => tr('Шөнийн клуб'),
        'restaurant' => tr('Ресторан'),
        'cafe' => tr('Кафе'),
        'rooftop' => tr('Дээвэр бар'),
        _ => tr('Газар'),
      };
}
