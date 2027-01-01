import 'package:go_router/go_router.dart';

import '../../../core/router/app_router.dart' show AppRoutes;
import '../../../core/utils/lost_pick.dart';

/// Opens the composer of a post or a short video in which [lost] was chosen or
/// taken while Android closed the app, with what was in it before. Nothing
/// happens for the media of a chat, or when there is nothing to put back.
void openLostPost(GoRouter router, LostMedia lost) {
  final route = switch (lost.kind) {
    'post' => AppRoutes.createPost,
    'reel' => AppRoutes.createReel,
    _ => null,
  };
  final chosen = lost.note['files'] as List? ?? const [];
  final caption = '${lost.note['caption'] ?? ''}'.trim();
  if (route == null ||
      lost.files.isEmpty && chosen.isEmpty && caption.isEmpty) {
    return;
  }
  router.push(route, extra: lost);
}
