import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/supabase_service.dart';
import '../../../core/utils/image_compress.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart'
    show socialVersionProvider;
import '../providers/venue_provider.dart';
import '../../../core/l10n/tr.dart';

/// A place that can be reviewed: a registered venue (its id) or a place
/// of the map's OpenStreetMap catalogue ('osm:node:123').
typedef PlaceKey = ({String id});

final _osmRef = RegExp(r'^osm:(node|way|relation):[1-9][0-9]{0,18}$');

/// The review column naming the place: map places by their reference,
/// registered venues by their id.
String placeColumn(PlaceKey place) =>
    _osmRef.hasMatch(place.id) ? 'place_ref' : 'venue_id';

/// Up to this many photos per review (the server refuses more).
const maxReviewPhotos = 4;

class PlaceReview {
  final String id;
  final String userId;
  final int rating;
  final String comment;
  final List<String> photos;
  final DateTime createdAt;
  final String moderationStatus;
  final String? username;
  final String? avatarUrl;
  const PlaceReview({
    required this.id,
    required this.userId,
    required this.rating,
    required this.comment,
    required this.photos,
    required this.createdAt,
    this.moderationStatus = 'approved',
    this.username,
    this.avatarUrl,
  });

  factory PlaceReview.fromJson(Map<String, dynamic> json) {
    final profile = json['profiles'];
    return PlaceReview(
      id: json['id'] as String,
      userId: json['user_id'] as String,
      rating: (json['rating'] as num?)?.toInt() ?? 0,
      comment: (json['comment'] as String? ?? '').trim(),
      photos: [
        for (final url in (json['photos'] as List?) ?? const [])
          if (url is String && url.isNotEmpty) url
      ],
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now(),
      moderationStatus: json['moderation_status'] as String? ?? 'approved',
      username: profile is Map ? profile['username'] as String? : null,
      avatarUrl: profile is Map ? profile['avatar_url'] as String? : null,
    );
  }
}

/// Reviews of one place and what they add up to.
class PlaceReviews {
  final List<PlaceReview> items;
  const PlaceReviews(this.items);

  int get count => items.length;
  double get average => items.isEmpty
      ? 0
      : items.map((r) => r.rating).reduce((a, b) => a + b) / items.length;

  PlaceReview? mine(String? userId) => userId == null
      ? null
      : items.where((r) => r.userId == userId).firstOrNull;
}

class PlaceReviewService {
  static const _patience = Duration(seconds: 15);
  final SupabaseClient client;
  PlaceReviewService([SupabaseClient? client])
      : client = client ?? SupabaseService.client;

  static const _select = 'id, user_id, rating, comment, photos, created_at, '
      'moderation_status, profiles!user_id (username, avatar_url)';

  /// The reviews of [place], also those written under its other [refs].
  Future<PlaceReviews> load(PlaceKey place,
      {List<String> refs = const []}) async {
    final rows = await client
        .from('venue_reviews')
        .select(_select)
        .or([
          for (final ref in {place.id, ...refs})
            '${placeColumn((id: ref))}.eq."$ref"'
        ].join(','))
        .order('created_at', ascending: false)
        .limit(100)
        .timeout(_patience);
    return PlaceReviews([
      for (final row in (rows as List).cast<Map<String, dynamic>>())
        PlaceReview.fromJson(row)
    ]);
  }

  /// Uploads [newPhotos] and saves the review: a new one, or [existing]
  /// (the person's own) changed. [keptPhotos] are photos of [existing] that
  /// stay. Returns the moderation status the server gave it.
  Future<String> save(PlaceKey place,
      {PlaceReview? existing,
      required int rating,
      required String comment,
      List<String> keptPhotos = const [],
      List<Uint8List> newPhotos = const []}) async {
    final me = client.auth.currentUser?.id;
    if (me == null) throw StateError(tr('Нэвтэрнэ үү'));
    if (rating < 1 || rating > 5) throw ArgumentError('rating');
    if (keptPhotos.length + newPhotos.length > maxReviewPhotos) {
      throw ArgumentError('photos');
    }
    final photos = [...keptPhotos];
    for (var i = 0; i < newPhotos.length; i++) {
      final jpeg = await prepareReviewPhoto(newPhotos[i]);
      final path = '$me/review_${_token()}_$i.jpg';
      // Half a megabyte: a minute is enough for ten kilobytes a second.
      await client.storage
          .from('posts')
          .uploadBinary(path, jpeg,
              fileOptions: const FileOptions(
                  contentType: 'image/jpeg', cacheControl: '31536000'))
          .timeout(const Duration(minutes: 1));
      photos.add(client.storage.from('posts').getPublicUrl(path));
    }
    final text = comment.trim();
    final written = {
      'rating': rating,
      'comment': text.isEmpty ? null : text,
      'photos': photos,
    };
    Future<Map<String, dynamic>> change(String column, String value) => client
        .from('venue_reviews')
        .update(written)
        .eq(column, value)
        .eq('user_id', me)
        .select('id, moderation_status')
        .single()
        .timeout(_patience);
    Map<String, dynamic> saved;
    if (existing == null) {
      try {
        saved = await client
            .from('venue_reviews')
            .insert({placeColumn(place): place.id, 'user_id': me, ...written})
            .select('id, moderation_status')
            .single()
            .timeout(_patience);
      } on PostgrestException catch (error) {
        // Sent before: it arrived, and only the answer was lost.
        if (error.code != '23505') rethrow;
        saved = await change(placeColumn(place), place.id);
      }
    } else {
      saved = await change('id', existing.id);
    }
    // Photos taken off the review are not needed any more.
    final dropped = existing?.photos.where((p) => !keptPhotos.contains(p));
    await _removeFiles(dropped ?? const []);
    return saved['moderation_status'] as String? ?? 'approved';
  }

  Future<void> delete(PlaceReview review) async {
    final me = client.auth.currentUser?.id;
    if (me == null || review.userId != me) return;
    await client
        .from('venue_reviews')
        .delete()
        .eq('id', review.id)
        .eq('user_id', me)
        .timeout(_patience);
    await _removeFiles(review.photos);
  }

  /// Best effort: a file left behind is never shown (no review names it).
  Future<void> _removeFiles(Iterable<String> urls) async {
    final paths = [
      for (final url in urls)
        if (url.contains('/object/public/posts/'))
          Uri.decodeComponent(url.split('/object/public/posts/').last)
    ];
    if (paths.isEmpty) return;
    try {
      await client.storage.from('posts').remove(paths).timeout(_patience);
    } catch (_) {}
  }

  static String _token() {
    final random = Random.secure();
    return List.generate(12, (_) => random.nextInt(36).toRadixString(36))
        .join();
  }
}

/// A photo as uploaded: JPEG, at most 1440 px. Tests replace it.
Future<Uint8List> Function(Uint8List bytes) prepareReviewPhoto =
    (bytes) => compressToJpeg(bytes, maxDim: 1440, quality: 0.82);

final placeReviewServiceProvider =
    Provider<PlaceReviewService>((ref) => PlaceReviewService());

/// The reviews of a place, reloaded for another account.
final placeReviewsProvider =
    FutureProvider.autoDispose.family<PlaceReviews, PlaceKey>((ref, place) {
  ref.watch(sessionUserIdProvider);
  ref.watch(socialVersionProvider);
  return ref
      .watch(placeReviewServiceProvider)
      .load(place, refs: ref.watch(placeRefsProvider(place.id)));
});
