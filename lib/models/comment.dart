import 'user_profile.dart';
import '../core/l10n/tr.dart';

class Comment {
  final String id;
  final String moderationStatus;
  final String postId;
  final String userId;
  final String body;
  final String? parentId; // reply бол эх сэтгэгдлийн id
  final int likesCount;
  final bool isLikedByMe;
  final DateTime createdAt;
  final DateTime? editedAt;
  final UserProfile? author;

  const Comment({
    required this.id,
    this.moderationStatus = 'approved',
    required this.postId,
    required this.userId,
    required this.body,
    this.parentId,
    this.likesCount = 0,
    this.isLikedByMe = false,
    required this.createdAt,
    this.editedAt,
    this.author,
  });

  factory Comment.fromJson(Map<String, dynamic> json) => Comment(
        id: json['id'] as String,
        moderationStatus: json['moderation_status'] as String? ?? 'approved',
        postId: json['post_id'] as String,
        userId: json['user_id'] as String,
        body: json['body'] as String,
        parentId: json['parent_id'] as String?,
        likesCount: (json['likes_count'] as num?)?.toInt() ?? 0,
        isLikedByMe: json['is_liked_by_me'] as bool? ?? false,
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
            DateTime.now(),
        editedAt: DateTime.tryParse(json['edited_at']?.toString() ?? ''),
        author: _parseProfile(json['profiles']),
      );

  static UserProfile? _parseProfile(dynamic p) {
    if (p == null) return null;
    try {
      return UserProfile.fromJson(p as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  /// The server takes a corrected comment for 15 minutes.
  bool get canEdit =>
      DateTime.now().difference(createdAt) < const Duration(minutes: 15);

  /// How long ago, and that the words were corrected.
  String get when =>
      editedAt == null ? timeAgo : tr('{0} · засварласан', [timeAgo]);

  String get timeAgo {
    final diff = DateTime.now().difference(createdAt);
    if (diff.inSeconds < 60) return tr('Одоо');
    if (diff.inMinutes < 60) return tr('{0}м', [diff.inMinutes]);
    if (diff.inHours < 24) return tr('{0}ц', [diff.inHours]);
    return tr('{0}х', [diff.inDays]);
  }
}
