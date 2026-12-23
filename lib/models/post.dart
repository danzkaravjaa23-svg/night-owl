import 'user_profile.dart';
import 'venue.dart';
import '../core/l10n/tr.dart';

/// Feed post — supports both direct table query and RPC (get_feed_posts) response
class Post {
  final String id;
  final String moderationStatus;
  final String userId;
  final String? venueId;
  final String? venueRef;
  final String? caption;
  final String? mediaUrl;
  final List<String> mediaUrls; // carousel — олон зураг (1+)
  final String mediaType; // 'image' | 'video'
  final int likesCount;
  final int commentsCount;
  final bool isLikedByMe;
  final DateTime createdAt;
  final String? venueName;

  /// A track from the app's own music (title and artist; every phone plays
  /// the copy bundled in the app). Null for a post without music.
  final String? musicTitle;
  final String? musicArtist;

  // Joined
  final UserProfile? author;
  final Venue? venue;

  const Post({
    required this.id,
    this.moderationStatus = 'approved',
    required this.userId,
    this.venueId,
    this.venueRef,
    this.caption,
    this.mediaUrl,
    this.mediaUrls = const [],
    this.mediaType = 'image',
    this.likesCount = 0,
    this.commentsCount = 0,
    this.isLikedByMe = false,
    required this.createdAt,
    this.venueName,
    this.musicTitle,
    this.musicArtist,
    this.author,
    this.venue,
  });

  factory Post.fromJson(Map<String, dynamic> json) {
    // RPC response uses flat keys (author_username etc.)
    final isRpc = json.containsKey('author_username');

    UserProfile? author;
    if (isRpc) {
      if (json['author_id'] != null) {
        author = UserProfile(
          id: json['author_id'] as String,
          username: json['author_username'] as String?,
          avatarUrl: json['author_avatar'] as String?,
          isVerified: json['author_verified'] as bool? ?? false,
        );
      }
    } else {
      author = _parseProfile(json['profiles']);
    }

    final mediaUrl = json['media_url'] as String?;
    final rawUrls = json['media_urls'];
    List<String> mediaUrls = [];
    if (rawUrls is List) {
      mediaUrls = rawUrls.whereType<String>().toList();
    }
    // Backfill: хуучин пост нэг л media_url-тэй
    if (mediaUrls.isEmpty && mediaUrl != null && mediaUrl.isNotEmpty) {
      mediaUrls = [mediaUrl];
    }

    return Post(
      id: json['id'] as String,
      moderationStatus: json['moderation_status'] as String? ?? 'approved',
      userId: (json['user_id'] ?? json['author_id']) as String,
      venueId: json['venue_id'] as String?,
      venueRef: (json['venue_ref'] ?? json['venue_id']) as String?,
      caption: json['caption'] as String?,
      mediaUrl: mediaUrl,
      mediaUrls: mediaUrls,
      mediaType: json['media_type'] as String? ?? 'image',
      likesCount: (json['likes_count'] as num?)?.toInt() ?? 0,
      commentsCount: (json['comments_count'] as num?)?.toInt() ?? 0,
      isLikedByMe: json['is_liked_by_me'] as bool? ?? false,
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now(),
      venueName: (json['venue_name'] ?? json['venues']?['name']) as String?,
      musicTitle: json['music_title'] as String?,
      musicArtist: json['music_artist'] as String?,
      author: author,
      venue: isRpc ? null : _parseVenue(json['venues']),
    );
  }

  Post copyWith({
    String? moderationStatus,
    bool? isLikedByMe,
    int? likesCount,
    int? commentsCount,
    String? caption,
  }) =>
      Post(
        moderationStatus: moderationStatus ?? this.moderationStatus,
        id: id,
        userId: userId,
        venueId: venueId,
        venueRef: venueRef,
        caption: caption ?? this.caption,
        mediaUrl: mediaUrl,
        mediaUrls: mediaUrls,
        mediaType: mediaType,
        likesCount: likesCount ?? this.likesCount,
        commentsCount: commentsCount ?? this.commentsCount,
        isLikedByMe: isLikedByMe ?? this.isLikedByMe,
        createdAt: createdAt,
        venueName: venueName,
        musicTitle: musicTitle,
        musicArtist: musicArtist,
        author: author,
        venue: venue,
      );

  static UserProfile? _parseProfile(dynamic p) {
    if (p == null) return null;
    try {
      return UserProfile.fromJson(p as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  static Venue? _parseVenue(dynamic v) {
    try {
      return v != null ? Venue.fromJson(v as Map<String, dynamic>) : null;
    } catch (_) {
      return null;
    }
  }

  String get timeAgo {
    final now = DateTime.now();
    final diff = now.difference(createdAt);
    if (diff.inSeconds < 60) return tr('Одоо');
    if (diff.inMinutes < 60) return tr('{0}м өмнө', [diff.inMinutes]);
    if (diff.inHours < 24) return tr('{0}ц өмнө', [diff.inHours]);
    if (diff.inDays < 7) return tr('{0}х өмнө', [diff.inDays]);
    final d = createdAt.toLocal();
    // 7 хоногоос дээш — он сар өдрийг харуулна
    if (d.year == now.year) return tr('{0}-р сарын {1}', [d.month, d.day]);
    return '${d.year}.${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')}';
  }

  String get formattedLikes => likesCount >= 1000
      ? '${(likesCount / 1000).toStringAsFixed(1)}k'
      : '$likesCount';

  String get formattedComments => commentsCount >= 1000
      ? '${(commentsCount / 1000).toStringAsFixed(1)}k'
      : '$commentsCount';
}
