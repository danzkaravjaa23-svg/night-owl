import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../auth/providers/auth_provider.dart' show sessionUserIdProvider;
import '../services/media_service.dart';
import 'live_viewer_screen.dart';

/// The live that was opened and, pulled up like short videos, the others that
/// are on now. Only the one in front is joined.
class LivePager extends ConsumerStatefulWidget {
  final String liveId;
  const LivePager({super.key, required this.liveId});
  @override
  ConsumerState<LivePager> createState() => _LivePagerState();
}

class _LivePagerState extends ConsumerState<LivePager> {
  late final _ids = [widget.liveId];
  late final Timer _again;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _ask();
    // Others begin and end while this one is watched.
    _again = Timer.periodic(const Duration(seconds: 30), (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state == null || state == AppLifecycleState.resumed) _ask();
    });
  }

  @override
  void dispose() {
    _again.cancel();
    super.dispose();
  }

  /// What is on now goes after this one; what ended meanwhile is left out.
  Future<void> _ask() async {
    try {
      final lives = await ref.read(mediaServiceProvider).activeLives();
      if (!mounted) return;
      final me = ref.read(sessionUserIdProvider);
      setState(() {
        _ids.length = _page + 1;
        _ids.addAll([
          for (final live in lives)
            if (live.userId != me && !_ids.contains(live.id)) live.id
        ]);
      });
    } catch (_) {} // the one that is open goes on
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
      color: Colors.black,
      child: PageView.builder(
          scrollDirection: Axis.vertical,
          // A flick would take the comment that is being written along.
          physics: MediaQuery.viewInsetsOf(context).bottom > 0
              ? const NeverScrollableScrollPhysics()
              : null,
          itemCount: _ids.length,
          onPageChanged: (page) {
            setState(() => _page = page);
            _ask();
          },
          itemBuilder: (_, i) => i == _page
              ? LiveViewerScreen(key: ValueKey(_ids[i]), liveId: _ids[i])
              : const Center(
                  child: CircularProgressIndicator(color: Colors.white))));
}
