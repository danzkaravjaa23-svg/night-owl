import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../screens/call_screen.dart';

/// Shows the call above the whole app (it sits around the app's navigator,
/// in MaterialApp's builder). The call is not a page: tabs and pages can
/// change under it without ending it, and it can be a small window in a
/// corner while the app is used.
class CallLayer extends ConsumerStatefulWidget {
  final Widget child;
  const CallLayer({super.key, required this.child});
  @override
  ConsumerState<CallLayer> createState() => _CallLayerState();
}

class _CallLayerState extends ConsumerState<CallLayer>
    with WidgetsBindingObserver {
  /// Whether the pages under the call want Android's Back, as they last said.
  bool _pagesWantBack = false;

  static bool _covers(ActiveCall? call) => call != null && !call.small;

  @override
  void initState() {
    super.initState();
    // Before the router below does: Back is asked here first.
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back makes a full-screen call the small window, and does nothing while
  /// one rings in. The page under it, which nobody sees, stays.
  /// shortcut: a page opened with MaterialPageRoute still takes the back swipe
  /// itself on Android 14+; give those a page of the router if testers see it.
  @override
  Future<bool> didPopRoute() async {
    final call = ref.read(callLayerProvider);
    if (call == null || call.small) return false;
    if (!call.ringingIn) {
      ref.read(callLayerProvider.notifier).setSmall(call.args.callId, true);
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    // Android 13+ asks the app about Back only when it was told to.
    ref.listen(callLayerProvider, (before, now) {
      if (_covers(before) == _covers(now)) return;
      unawaited(SystemNavigator.setFrameworkHandlesBack(
          _covers(now) || _pagesWantBack));
    });
    final call = ref.watch(callLayerProvider);
    // A full-screen call covers the app the way a page does: what is under
    // it is not painted, and videos and music there stop (they follow
    // TickerMode). Under the small window the app runs as usual.
    final covered = _covers(call);
    return Stack(fit: StackFit.expand, children: [
      NotificationListener<NavigationNotification>(
          onNotification: (pages) {
            _pagesWantBack = pages.canHandlePop;
            // Under a call Android hears of it once the call is gone.
            return _covers(ref.read(callLayerProvider));
          },
          child: Offstage(
              offstage: covered,
              child: TickerMode(enabled: !covered, child: widget.child))),
      if (call != null)
        Positioned.fill(
            child: CallScreen(
                key: ValueKey('call-${call.args.callId}'), args: call.args)),
    ]);
  }
}
