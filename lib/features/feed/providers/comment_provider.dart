import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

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
              'edited_at': c.editedAt?.toIso8601String(),
              if (p != null) 'profiles': p,
            });
          }).toList();
        } catch (_) {
          return comments;
        }
      });
});

/// Whether a post takes comments, and the one its author keeps on top.
typedef CommentRules = ({bool off, String? pinned});

final commentRulesProvider = FutureProvider.autoDispose
    .family<CommentRules, String>((ref, postId) async {
  try {
    final row = await SupabaseService.client
        .from('posts')
        .select('comments_off, pinned_comment')
        .eq('id', postId)
        .maybeSingle();
    return (
      off: row?['comments_off'] == true,
      pinned: row?['pinned_comment'] as String?
    );
  } catch (_) {
    // The server says it once more when a comment is sent.
    return (off: false, pinned: null);
  }
});

/// Top-level comments, the pinned one first, each followed by its answers.
/// An answer whose comment is gone stands on its own.
List<Comment> orderedComments(List<Comment> comments, {String? pinned}) {
  final ids = {for (final c in comments) c.id};
  final roots = [
    for (final c in comments)
      if (c.parentId == null || !ids.contains(c.parentId)) c
  ];
  return [
    for (final c in [
      ...roots.where((c) => c.id == pinned),
      ...roots.where((c) => c.id != pinned),
    ]) ...[
      c,
      ...comments.where((x) => x.parentId == c.id),
    ]
  ];
}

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
          .maybeSingle()
          .timeout(const Duration(seconds: 15));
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

  /// Closes or opens the comments of my post, or keeps one of them on top.
  static Future<bool> setRules(String postId, Map<String, Object?> rules) async {
    try {
      final saved = await SupabaseService.client
          .from('posts')
          .update(rules)
          .eq('id', postId)
          .select('id');
      return saved.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Corrects my comment; the snackbar text when it was not saved.
  static Future<String?> editComment(String commentId, String body) async {
    try {
      await SupabaseService.client.rpc('edit_comment',
          params: {'p_comment': commentId, 'p_body': body.trim()});
      return null;
    } on PostgrestException catch (e) {
      return e.message.contains('window')
          ? tr('Засах хугацаа (15 минут) өнгөрсөн байна.')
          : discoveryError(e);
    } catch (e) {
      return discoveryError(e);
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
