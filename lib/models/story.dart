import 'user_profile.dart';

class Story {
  final String id;
  final String moderationStatus;
  final String userId;
  final String mediaUrl;
  final String mediaType; // 'image' | 'video'
  final String? caption;
  final int duration; // seconds per story
  final int viewCount;
  final DateTime expiresAt;
  final DateTime createdAt;
  final UserProfile? author;
  final String? venueId;
  final String? venueRef;
  final String? venueName;
  final List<String> mentions;

  /// The names of [mentions] by id; someone who cannot be found has none.
  final Map<String, String> mentionNames;
  final String? musicUrl;
  final String? musicTitle;
  final String? musicArtist;

  /// The post this story shares ("Нийтлэлийг харах" opens it).
  final String? sharedPostId;

  /// `stories.stickers` of a video story, as saved (StorySticker.listFrom).
  final List<Object?> stickers;

  /// A question with two answers, read by StoryPoll.
  final Object? poll;

  /// Only the people on the author's list of close friends see it.
  final bool closeFriends;

  const Story({
    required this.id,
    this.moderationStatus = 'approved',
    required this.userId,
    required this.mediaUrl,
    this.mediaType = 'image',
    this.caption,
    this.duration = 5,
    this.viewCount = 0,
    required this.expiresAt,
    required this.createdAt,
    this.author,
    this.venueId,
    this.venueRef,
    this.venueName,
    this.mentions = const [],
    this.mentionNames = const {},
    this.musicUrl,
    this.musicTitle,
    this.musicArtist,
    this.sharedPostId,
    this.stickers = const [],
    this.poll,
    this.closeFriends = false,
  });

  bool get isExpired => DateTime.now().isAfter(expiresAt);

  factory Story.fromJson(Map<String, dynamic> json) => Story(
        id: json['id'] as String,
        moderationStatus: json['moderation_status'] as String? ?? 'approved',
        userId: json['user_id'] as String,
        mediaUrl: json['media_url'] as String,
        mediaType: json['media_type'] as String? ?? 'image',
        caption: json['caption'] as String?,
        duration: (json['duration'] as num?)?.toInt() ?? 5,
        viewCount: (json['view_count'] as num?)?.toInt() ?? 0,
        expiresAt: DateTime.tryParse(json['expires_at']?.toString() ?? '') ??
            DateTime.now().add(const Duration(hours: 24)),
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
            DateTime.now(),
        author: _parseProfile(json['profiles']),
        venueId: json['venue_id'] as String?,
        venueRef: (json['venue_ref'] ?? json['venue_id']) as String?,
        venueName: ((json['venue_catalog'] as Map?)?['name'] ??
            (json['venues'] as Map?)?['name']) as String?,
        mentions:
            (json['mentions'] as List?)?.map((e) => e.toString()).toList() ??
                const [],
        mentionNames: {
          if (json['mention_names'] case final Map names)
            for (final name in names.entries) '${name.key}': '${name.value}'
        },
        musicUrl: json['music_url'] as String?,
        musicTitle: json['music_title'] as String?,
        musicArtist: json['music_artist'] as String?,
        sharedPostId: json['shared_post_id'] as String?,
        stickers:
            json['stickers'] is List ? json['stickers'] as List : const [],
        poll: json['poll'],
        closeFriends: json['close_friends'] == true,
      );

  /// This story after its author changed it. [people] are the tagged ones
  /// by id, with an empty name where it is not known.
  Story edited(
          {required String? caption,
          required String? venueRef,
          required String? venueName,
          required Map<String, String> people,
          required String status}) =>
      Story(
          id: id,
          moderationStatus: status,
          userId: userId,
          mediaUrl: mediaUrl,
          mediaType: mediaType,
          caption: caption,
          duration: duration,
          viewCount: viewCount,
          expiresAt: expiresAt,
          createdAt: createdAt,
          author: author,
          venueRef: venueRef,
          venueName: venueName,
          mentions: people.keys.toList(),
          mentionNames: {
            for (final person in people.entries)
              if (person.value.isNotEmpty) person.key: person.value
          },
          musicUrl: musicUrl,
          musicTitle: musicTitle,
          musicArtist: musicArtist,
          sharedPostId: sharedPostId,
          stickers: stickers,
          poll: poll,
          closeFriends: closeFriends);

  static UserProfile? _parseProfile(dynamic p) {
    if (p == null) return null;
    try {
      return UserProfile.fromJson(p as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }
}

/// A user's story ring (grouped stories for the bar)
class StoryRing {
  final String userId;
  final UserProfile author;
  final List<Story> stories;
  final bool hasUnseenStories;

  /// Stories I have seen, by id; there can be other people's among them.
  final Set<String> seenIds;

  const StoryRing({
    required this.userId,
    required this.author,
    required this.stories,
    this.hasUnseenStories = true,
    this.seenIds = const {},
  });

  Story get latest => stories.last;

  /// Where watching starts: at the first new story, or at the first of all
  /// when every one was seen.
  int get firstNew {
    final at = stories.indexWhere((story) => !seenIds.contains(story.id));
    return at < 0 ? 0 : at;
  }

  /// One of them is for close friends only: the ring is green.
  bool get closeFriends => stories.any((story) => story.closeFriends);
}

/// [rings] without the stories whose 24 hours are over.
List<StoryRing> unexpiredRings(List<StoryRing> rings) => [
      for (final ring in rings)
        if (ring.stories.every((story) => !story.isExpired))
          ring
        else if (ring.stories.any((story) => !story.isExpired))
          StoryRing(
              userId: ring.userId,
              author: ring.author,
              stories: [
                for (final story in ring.stories)
                  if (!story.isExpired) story
              ],
              hasUnseenStories: ring.hasUnseenStories,
              seenIds: ring.seenIds)
    ];
