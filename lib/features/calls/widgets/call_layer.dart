import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/call_screen.dart';

/// Shows the call above the whole app (it sits around the app's navigator,
/// in MaterialApp's builder). The call is not a page: tabs and pages can
/// change under it without ending it, and it can be a small window in a
/// corner while the app is used.
class CallLayer extends ConsumerWidget {
  final Widget child;
  const CallLayer({super.key, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final call = ref.watch(callLayerProvider);
    // A full-screen call covers the app the way a page does: what is under
    // it is not painted, and videos and music there stop (they follow
    // TickerMode). Under the small window the app runs as usual.
    final covered = call != null && !call.small;
    return Stack(fit: StackFit.expand, children: [
      Offstage(
          offstage: covered,
          child: TickerMode(enabled: !covered, child: child)),
      if (call != null)
        Positioned.fill(
            child: CallScreen(
                key: ValueKey('call-${call.args.callId}'), args: call.args)),
    ]);
  }
}
