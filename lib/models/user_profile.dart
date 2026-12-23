import '../core/l10n/tr.dart';

/// Хэрэглэгчийн профайл
class UserProfile {
  final String id;
  final String moderationStatus;
  final String? username;
  final String? name;
  final String? bio;
  final String? avatarUrl;
  final String? coverUrl;
  final List<String> interests;
  final bool isVerified;
  final bool isBusiness;
  final bool isAdmin;
  final bool isBanned;
  final int followersCount;
  final int followingCount;
  final int postsCount;
  final DateTime createdAt;

  UserProfile({
    required this.id,
    this.moderationStatus = 'approved',
    this.username,
    this.name,
    this.bio,
    this.avatarUrl,
    this.coverUrl,
    this.interests = const [],
    this.isVerified = false,
    this.isBusiness = false,
    this.isAdmin = false,
    this.isBanned = false,
    this.followersCount = 0,
    this.followingCount = 0,
    this.postsCount = 0,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime(2024);

  /// Sign in with Apple hides the e-mail address, so a new account starts
  /// with the address's random letters as its username ("sr6rbkd4yk").
  static bool isPlaceholderUsername(String? username) =>
      RegExp(r'^(?=.*\d[a-z])[a-z0-9]{10}$')
          .hasMatch((username ?? '').replaceAll('@', ''));

  /// The name to show for [username]: the person's own name in place of a
  /// username nobody chose.
  static String nameToShow(String? username, String? name) {
    final handle = (username ?? '').replaceAll('@', '').trim();
    final own = (name ?? '').trim();
    return own.isNotEmpty && (handle.isEmpty || isPlaceholderUsername(handle))
        ? own
        : handle;
  }

  String get shownName => nameToShow(username, name);

  /// A `profiles` row for a list of people: its `username` is the name to
  /// show (needs `full_name` in the row). What an @ needs is kept as `handle`.
  static Map<String, dynamic> withShownName(Map<String, dynamic> row) => {
        ...row,
        'handle': row['username'],
        'username':
            nameToShow(row['username'] as String?, row['full_name'] as String?),
      };

  /// [shownName] of [person], or [unknown] when there is nothing to show.
  static String labelOf(UserProfile? person, [String? unknown]) {
    final shown = person?.shownName ?? '';
    return shown.isEmpty ? unknown ?? tr('Хэрэглэгч') : shown;
  }

  factory UserProfile.fromJson(Map<String, dynamic> json) => UserProfile(
        id: json['id'] as String,
        moderationStatus: json['moderation_status'] as String? ?? 'approved',
        username: json['username'] as String?,
        name: (json['full_name'] ?? json['name']) as String?,
        bio: json['bio'] as String?,
        avatarUrl: json['avatar_url'] as String?,
        coverUrl: json['cover_url'] as String?,
        interests: List<String>.from(json['interests'] ?? []),
        isVerified: json['is_verified'] as bool? ?? false,
        isBusiness: json['is_business'] as bool? ?? false,
        isAdmin: json['is_admin'] as bool? ?? false,
        isBanned: json['is_banned'] as bool? ?? false,
        followersCount: (json['followers_count'] as num?)?.toInt() ?? 0,
        followingCount: (json['following_count'] as num?)?.toInt() ?? 0,
        postsCount: (json['posts_count'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse(json['created_at']?.toString() ?? ''),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'full_name': name,
        'bio': bio,
        'avatar_url': avatarUrl,
        'cover_url': coverUrl,
        'interests': interests,
        'is_business': isBusiness,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      };

  UserProfile copyWith({
    String? username,
    String? name,
    String? bio,
    String? avatarUrl,
    String? coverUrl,
    List<String>? interests,
    bool? isVerified,
    bool? isBusiness,
    bool? isAdmin,
    bool? isBanned,
    int? followersCount,
    int? followingCount,
    int? postsCount,
  }) =>
      UserProfile(
        id: id,
        moderationStatus: moderationStatus,
        username: username ?? this.username,
        name: name ?? this.name,
        bio: bio ?? this.bio,
        avatarUrl: avatarUrl ?? this.avatarUrl,
        coverUrl: coverUrl ?? this.coverUrl,
        interests: interests ?? this.interests,
        isVerified: isVerified ?? this.isVerified,
        isBusiness: isBusiness ?? this.isBusiness,
        isAdmin: isAdmin ?? this.isAdmin,
        isBanned: isBanned ?? this.isBanned,
        followersCount: followersCount ?? this.followersCount,
        followingCount: followingCount ?? this.followingCount,
        postsCount: postsCount ?? this.postsCount,
        createdAt: createdAt,
      );

  /// Only controls the entry point; the server checks every admin request.
  bool canModerate(String? ownerId) =>
      ownerId != null && id == ownerId && isAdmin && !isBanned;

  /// Avatar initial letter (хоосон тэмдэгт дээр RangeError гаргахгүй)
  String get initial {
    final n = name?.trim() ?? '';
    if (n.isNotEmpty) return n[0].toUpperCase();
    final u = (username ?? '').replaceAll('@', '').trim();
    return (u.isNotEmpty ? u[0] : '?').toUpperCase();
  }
}
