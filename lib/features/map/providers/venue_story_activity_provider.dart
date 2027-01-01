import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/supabase_service.dart';
import '../../../models/venue_story_activity.dart';
import '../../auth/providers/auth_provider.dart';
import '../../discovery/services/discovery_service.dart';

/// A narrow request seam also keeps provider tests independent of real auth.
final venueStoryActivityLoaderProvider = Provider<Future<dynamic> Function()>(
  (ref) => () => SupabaseService.client
      .rpc('venue_map_activity')
      .timeout(const Duration(seconds: 8)),
);

/// Whether the map is in front. It stays alive behind the other tabs, where
/// nobody sees what it would ask for.
final placesShownProvider = StateProvider<bool>((ref) => true);

/// Errors stay explicit; a failed request must never masquerade as zero activity.
/// During a reload consumers should hide previous values until AsyncData arrives,
/// because a changed session or relationship may have different visibility.
final venueStoryActivityProvider =
    FutureProvider.autoDispose<Map<String, VenueStoryActivity>>((ref) async {
  // Also observe auth events: same-ID sign-out/re-login invalidates old work.
  ref.watch(authUserProvider);
  ref.watch(sessionUserIdProvider);
  ref.watch(socialVersionProvider);
  // Publish/delete flows already bump this version across feed and profile.
  ref.watch(postsVersionProvider);
  final load = ref.watch(venueStoryActivityLoaderProvider);
  var disposed = false;
  var foreground = WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  Timer? refresh;
  var due = false;
  void reload() {
    if (ref.read(placesShownProvider)) {
      ref.invalidateSelf();
    } else {
      due = true; // once, when the map is seen again
    }
  }

  ref.listen(placesShownProvider, (_, __) {
    if (due && foreground) reload();
  });
  final observer = _StoryActivityLifecycle(() {
    foreground = true;
    reload();
  }, () {
    foreground = false;
    refresh?.cancel();
  });
  WidgetsBinding.instance.addObserver(observer);
  ref.onDispose(() {
    disposed = true;
    refresh?.cancel();
    WidgetsBinding.instance.removeObserver(observer);
  });
  try {
    final activities = parseVenueStoryActivities(await load());
    if (!disposed && foreground) {
      refresh = Timer(
        nextVenueStoryActivityRefresh(DateTime.now(), activities.values),
        reload,
      );
    }
    return activities;
  } catch (_) {
    // Offline or rollout errors are retried without a table-wide subscription.
    if (!disposed && foreground) {
      refresh = Timer(const Duration(minutes: 1), reload);
    }
    rethrow;
  }
});

class _StoryActivityLifecycle extends WidgetsBindingObserver {
  final VoidCallback refresh;
  final VoidCallback pause;
  _StoryActivityLifecycle(this.refresh, this.pause);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      refresh();
    } else {
      pause();
    }
  }
}
