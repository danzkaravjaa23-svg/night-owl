import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';
import '../../../models/comment.dart';
import '../../post/services/content_publication.dart'
    show savedModerationStatus;
import 'feed_provider.dart' show syncFeedComments;
import '../../../core/l10n/tr.dart';

// ─── Comments for a post (realtime stream) ───────────────────────────────────
// Its live channel closes with the page; the next visit reads them again.
final commentsProvider =
    StreamProvider.autoDispose.family<List<Comment>, String>((ref, postId) {
  final me = ref.watch(sessionUserIdProvider);
  ref.watch(socialVersionProvider);
  return SupabaseService.client
      .from('comments')
      .stream(primaryKey: ['id'])
      .eq('post_id', postId)
      // shortcut: the newest 200, read oldest first; pages once a post has
      // more. Without a limit the server gave the oldest 1,000.
      .order('created_at')
      .limit(200)
      .asyncMap((newest) async {
        final rows = newest.reversed;
        final comments = rows
            .cast<Map<String, dynamic>>()
            .map((r) => Comment.fromJson(r))
            .toList();

        // Enrich with author profiles in one batch query
        if (comments.isEmpty) return comments;
        final userIds = comments.map((c) => c.userId).toSet().toList();

        // Аль сэтгэгдлийг би лайк хийсэн бэ?
        final Set<String> likedIds = {};
        if (me != null) {
          try {
            final likes = await SupabaseService.client
                .from('comment_likes')
                .select('comment_id')
                .eq('user_id', me)
                .inFilter('comment_id', comments.map((c) => c.id).toList());
            for (final l in (likes as List)) {
              final id = l['comment_id'];
              if (id != null) likedIds.add(id.toString());
            }
          } catch (_) {}
        }

        try {
          final profiles = await SupabaseService.client
              .from('profiles')
              .select('id, username, full_name, avatar_url')
              .inFilter('id', userIds);

          final profileMap = {
            for (final p in (profiles as List).cast<Map<String, dynamic>>())
              p['id'] as String: p
          };

          return comments.map((c) {
            final p = profileMap[c.userId];
            return Comment.fromJson({
              'id': c.id,
              'post_id': c.postId,
              'user_id': c.userId,
              'body': c.body,
              'parent_id': c.parentId,
              'moderation_status': c.moderationStatus,
              'likes_count': c.likesCount,
              'is_liked_by_me': likedIds.contains(c.id),
              'created_at': c.createdAt.toIso8601String(),
              if (p != null) 'profiles': p,
            });
          }).toList();
        } catch (_) {
          return comments;
        }
      });
});

// ─── Comment actions ─────────────────────────────────────────────────────────
class CommentService {
  /// error: null on success, otherwise the snackbar text. status: the saved
  /// comment's moderation_status ('approved' = visible now, 'pending' = held),
  /// or null when the server did not return it.
  static Future<({String? error, String? status})> addComment({
    required String postId,
    required String body,
    String? parentId,
  }) async {
    final user = SupabaseService.currentUser;
    if (user == null) return (error: tr('Нэвтэрнэ үү'), status: null);
    final trimmed = body.trim();
    if (trimmed.isEmpty) return (error: tr('Сэтгэгдэл хоосон байна'), status: null);
    if (trimmed.length > 500) {
      return (error: tr('Хэт урт (500 тэмдэгт хүртэл)'), status: null);
    }

    try {
      final saved = await SupabaseService.client
          .from('comments')
          .insert({
            'post_id': postId,
            'user_id': user.id,
            'body': trimmed,
            if (parentId != null) 'parent_id': parentId,
          })
          .select('moderation_status')
          .maybeSingle();
      return (error: null, status: savedModerationStatus(saved));
    } catch (e) {
      // Words a person can read, not the exception's own text.
      return (error: discoveryError(e), status: null);
    }
  }

  /// Сэтгэгдэл лайк toggle
  static Future<String?> toggleLike(
      String commentId, bool currentlyLiked) async {
    final user = SupabaseService.currentUser;
    if (user == null) return tr('Нэвтэрнэ үү');
    try {
      if (currentlyLiked) {
        await SupabaseService.client.from('comment_likes').delete().match({
          'comment_id': commentId,
          'user_id': user.id,
        });
      } else {
        await SupabaseService.client.from('comment_likes').upsert({
          'comment_id': commentId,
          'user_id': user.id,
        }, onConflict: 'comment_id, user_id');
      }
      return null;
    } catch (e) {
      return e.toString();
    }
  }

  /// null = амжилттай, String = алдааны мессеж (snackbar-т)
  static Future<String?> deleteComment(String commentId) async {
    final user = SupabaseService.currentUser;
    if (user == null) return tr('Нэвтэрнэ үү');
    try {
      // Mine, or one under my post: the server decides, and answers with
      // nothing when it was neither.
      final gone = await SupabaseService.client
          .from('comments')
          .delete()
          .eq('id', commentId)
          .select('id');
      return gone.isEmpty ? tr('Сэтгэгдэл устгаж чадсангүй') : null;
    } catch (_) {
      return tr('Сэтгэгдэл устгаж чадсангүй');
    }
  }
}

/// Deletes [c] of an open list: my comment, or one under my post. The list is read again, because
/// its live stream is not told about a deleted row, and the feed's numbers go
/// down. gone: by how much; the replies go with it, and the server never
/// counted the held ones.
Future<({String? error, int gone})> deleteMyComment(
    ProviderContainer container, Comment c) async {
  final comments = container.read(commentsProvider(c.postId)).valueOrNull ??
      const <Comment>[];
  final error = await CommentService.deleteComment(c.id);
  if (error != null) return (error: error, gone: 0);
  final gone = comments
      .where((x) =>
          x.moderationStatus == 'approved' &&
          (x.id == c.id || x.parentId == c.id))
      .length;
  container.invalidate(commentsProvider(c.postId));
  syncFeedComments(container, c.postId, -gone);
  return (error: null, gone: gone);
}
