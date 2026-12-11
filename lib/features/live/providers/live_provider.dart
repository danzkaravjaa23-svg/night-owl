import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';
import '../services/media_service.dart';

/// Идэвхтэй live-ийн нэг мөр
class LiveItem {
  final String id;
  final String userId;
  final String title;
  final int viewers;
  final String username;
  final String? avatarUrl;
  final String? venueName;
  const LiveItem({
    required this.id,
    required this.userId,
    required this.title,
    required this.viewers,
    required this.username,
    this.avatarUrl,
    this.venueName,
  });

  /// Газрын нэр байвал түүгээр, эс бол хэрэглэгчийн нэрээр
  String get displayName =>
      (venueName != null && venueName!.isNotEmpty) ? venueName! : username;
}

/// Lives of people I follow (and mine), for the story row. Empty when
/// signed out, offline or on an older server.
final activeLivesProvider = FutureProvider<List<LiveItem>>((ref) async {
  if (ref.watch(sessionUserIdProvider) == null) return const [];
  ref.watch(socialVersionProvider);
  try {
    return await ref.read(mediaServiceProvider).activeLives();
  } catch (_) {
    return const [];
  }
});
