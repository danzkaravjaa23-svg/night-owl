import 'package:flutter/material.dart';

import 'app_motion.dart';
import 'keyboard_dismiss_area.dart';

/// The bottom tabs, all kept alive: switching tabs shows the other tab as it
/// was left (same scroll position, nothing loads again) with a short soft
/// fade. Hidden tabs are offstage with their tickers off, so their videos
/// and animations pause.
class TabStack extends StatefulWidget {
  final int index;
  final List<Widget> children;
  const TabStack({super.key, required this.index, required this.children});

  @override
  State<TabStack> createState() => _TabStackState();
}

class _TabStackState extends State<TabStack>
    with SingleTickerProviderStateMixin {
  static const _fade = Duration(milliseconds: 170);
  late final AnimationController _shown =
      AnimationController(vsync: this, duration: _fade, value: 1);
  late final Animation<double> _opacity =
      CurvedAnimation(parent: _shown, curve: Curves.easeOutCubic);

  @override
  void didUpdateWidget(TabStack old) {
    super.didUpdateWidget(old);
    if (old.index == widget.index) return;
    // A hidden tab keeps its widgets, and a text field among them would
    // keep the keyboard up over the tab now shown.
    closeKeyboard();
    if (AppMotion.reduced(context)) {
      _shown.value = 1;
    } else {
      // Not from zero: the tab is there at once, it only settles in.
      _shown.forward(from: .35);
    }
  }

  @override
  void dispose() {
    _shown.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        for (var i = 0; i < widget.children.length; i++)
          Offstage(
            offstage: i != widget.index,
            child: TickerMode(
              enabled: i == widget.index,
              // The same widgets around every tab, shown or hidden: changing
              // the shape here would rebuild the tab and lose its state.
              child: FadeTransition(
                  opacity:
                      i == widget.index ? _opacity : kAlwaysCompleteAnimation,
                  child: widget.children[i]),
            ),
          ),
      ]);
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
