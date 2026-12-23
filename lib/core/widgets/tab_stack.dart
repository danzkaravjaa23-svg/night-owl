import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import 'app_motion.dart';
import 'keyboard_dismiss_area.dart';

/// The bottom tabs, all kept alive: switching tabs shows the other tab as it
/// was left (same scroll position, nothing loads again) with a short soft
/// fade. Hidden tabs are offstage with their tickers off, so their videos
/// and animations pause.
///
/// With [onSwipe] a finger pulls the next tab in from the side. Whatever in a
/// tab moves sideways itself (stories, a photo row, the map) feels it first.
class TabStack extends StatefulWidget {
  final int index;
  final List<Widget> children;

  /// The tab that was pulled in; null while the tabs cannot be pulled.
  final ValueChanged<int>? onSwipe;
  const TabStack(
      {super.key, required this.index, required this.children, this.onSwipe});

  @override
  State<TabStack> createState() => _TabStackState();
}

class _TabStackState extends State<TabStack> with TickerProviderStateMixin {
  static const _fade = Duration(milliseconds: 170);
  late final AnimationController _shown =
      AnimationController(vsync: this, duration: _fade, value: 1);
  late final Animation<double> _opacity =
      CurvedAnimation(parent: _shown, curve: Curves.easeOutCubic);

  /// How far the shown tab is pulled, in widths: -1 is all the way left.
  late final AnimationController _pull =
      AnimationController.unbounded(vsync: this, value: 0);
  int? _beside; // the tab that comes in, on screen only while it is pulled
  bool _pulledIn = false;

  @override
  void didUpdateWidget(TabStack old) {
    super.didUpdateWidget(old);
    if (old.index == widget.index) return;
    // A hidden tab keeps its widgets, and a text field among them would
    // keep the keyboard up over the tab now shown.
    closeKeyboard();
    _pull.value = 0;
    _beside = null;
    if (_pulledIn || AppMotion.reduced(context)) {
      _pulledIn = false; // it is in its place already
      _shown.value = 1;
    } else {
      // Not from zero: the tab is there at once, it only settles in.
      _shown.forward(from: .35);
    }
  }

  void _pulled(DragUpdateDetails details) {
    final width = context.size?.width ?? 0;
    if (width <= 0) return;
    var to = _pull.value + details.primaryDelta! / width;
    final beside = widget.index - to.sign.toInt();
    if (to != 0 && (beside < 0 || beside >= widget.children.length)) {
      to = 0; // nothing on that side
    }
    if (to != 0 && beside != _beside) setState(() => _beside = beside);
    _pull.value = to.clamp(-1, 1);
  }

  Future<void> _released(double speed) async {
    final pulled = _pull.value, next = _beside;
    if (next == null) return;
    // A flick back takes the pull back.
    final go = speed.abs() > 350
        ? speed.sign == pulled.sign
        : pulled.abs() > .4;
    await _pull.animateTo(go ? pulled.sign : 0,
        duration: AppMotion.duration(context, _fade),
        curve: Curves.easeOutCubic);
    if (!mounted || _beside != next) return;
    if (go) {
      _pulledIn = true;
      HapticFeedback.selectionClick();
      widget.onSwipe?.call(next);
    } else {
      setState(() => _beside = null);
    }
  }

  @override
  void dispose() {
    _shown.dispose();
    _pull.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
      onHorizontalDragUpdate: widget.onSwipe == null ? null : _pulled,
      onHorizontalDragEnd: widget.onSwipe == null
          ? null
          : (details) => _released(details.primaryVelocity ?? 0),
      onHorizontalDragCancel:
          widget.onSwipe == null ? null : () => _released(0),
      child: Stack(fit: StackFit.expand, children: [
        for (var i = 0; i < widget.children.length; i++)
          Offstage(
            offstage: i != widget.index && i != _beside,
            child: TickerMode(
              enabled: i == widget.index,
              // The same widgets around every tab, shown or hidden: changing
              // the shape here would rebuild the tab and lose its state.
              child: AnimatedBuilder(
                  animation: _pull,
                  builder: (_, child) => FractionalTranslation(
                      translation: Offset(
                          _pull.value + (i - widget.index).sign, 0),
                      child: child),
                  child: FadeTransition(
                      opacity: i == widget.index
                          ? _opacity
                          : kAlwaysCompleteAnimation,
                      child: widget.children[i])),
            ),
          ),
      ]));
}

/// For a screen that lives in a kept-alive tab: [onTabShown] runs each time
/// the screen comes back to the front (its tab is chosen again, or a page
/// opened over it is closed), so it can refresh quietly instead of loading
/// from nothing on every visit.
mixin TabShown<T extends StatefulWidget> on State<T> {
  bool? _tabOnstage;

  void onTabShown();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final onstage = TickerMode.of(context);
    final was = _tabOnstage;
    _tabOnstage = onstage;
    if (was == false && onstage) onTabShown();
  }
}
