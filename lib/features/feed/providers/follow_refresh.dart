import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../live/providers/live_provider.dart' show activeLivesProvider;
import '../../profile/providers/follow_provider.dart' show followStatesProvider;
import 'feed_provider.dart' show followingFeedProvider;
import 'reels_provider.dart' show followingReelsProvider;
import 'stories_provider.dart' show storiesProvider;

/// After I followed or unfollowed somebody: what is made of the people I
/// follow is asked for again; the pages underneath keep their place.
///
/// Leaving a private account also hides what it showed. Then
/// `socialVersionProvider` goes up instead, and everything starts again.
void refreshAfterFollow(void Function(ProviderOrFamily) invalidate) {
  invalidate(followingFeedProvider);
  invalidate(storiesProvider);
  invalidate(activeLivesProvider);
  invalidate(followingReelsProvider);
  invalidate(followStatesProvider);
}
