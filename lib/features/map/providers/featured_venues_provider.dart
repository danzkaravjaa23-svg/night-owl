import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../data/featured_places.dart';

String _hours(String? open, String? close) {
  final o = (open ?? '').trim(), c = (close ?? '').trim();
  if (o.isEmpty && c.isEmpty) return '';
  return '$o - $c';
}

/// Places an admin marked as featured on the server. Empty on any error, so
/// the rail still shows the bundled places.
final featuredVenuesProvider = FutureProvider<List<FeaturedPlace>>((ref) async {
  try {
    final rows = await SupabaseService.client
        .rpc('featured_venues_list')
        .timeout(const Duration(seconds: 10));
    return [
      for (final r in (rows as List).cast<Map<String, dynamic>>())
        if ((r['name'] as String? ?? '').trim().isNotEmpty)
          FeaturedPlace(
            id: r['venue_id'] as String,
            venueId: r['venue_id'] as String,
            name: (r['name'] as String).trim(),
            tagline: (r['tagline'] as String?)?.trim().isNotEmpty == true
                ? (r['tagline'] as String).trim()
                : (r['district'] as String? ?? '').trim(),
            description: (r['description'] as String? ?? '').trim(),
            address: (r['address'] as String? ?? '').trim(),
            hours:
                _hours(r['open_time'] as String?, r['close_time'] as String?),
            phone: (r['phone'] as String?)?.trim(),
            coverUrl: r['cover_url'] as String?,
            logoAsset: '',
            mapsQuery: '${r['name']} Ulaanbaatar',
          ),
    ];
  } catch (_) {
    return const [];
  }
});
