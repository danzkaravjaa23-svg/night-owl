import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Goes to the next or the previous tab when the page under [child] is
/// pulled sideways, as a tap on the tab's icon would. Scrolling up and down
/// stays as it is, and rows that scroll sideways themselves keep their drags.
class TabSwipe extends StatefulWidget {
  final int index;
  final int count;
  final ValueChanged<int> onChanged;

  /// Pulled back from the first one.
  final VoidCallback? onBefore;
  final Widget child;
  const TabSwipe(
      {super.key,
      required this.index,
      required this.count,
      required this.onChanged,
      this.onBefore,
      required this.child});

  /// A slow pull has to go this far; a flick only needs its speed.
  static const distance = 64.0;
  static const flick = 350.0;

  @override
  State<TabSwipe> createState() => _TabSwipeState();
}

class _TabSwipeState extends State<TabSwipe> {
  double _pulled = 0;

  void _end(DragEndDetails details) {
    final speed = details.primaryVelocity ?? 0;
    // A flick back at the end takes the pull back.
    final direction = speed.abs() >= TabSwipe.flick
        ? speed.sign
        : _pulled.abs() >= TabSwipe.distance
            ? _pulled.sign
            : 0;
    if (direction == 0 || direction != _pulled.sign) return;
    final next = widget.index - direction.toInt();
    if (next < 0) return widget.onBefore?.call();
    if (next >= widget.count) return;
    HapticFeedback.selectionClick();
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        onHorizontalDragStart: (_) => _pulled = 0,
        onHorizontalDragUpdate: (details) =>
            _pulled += details.primaryDelta ?? 0,
        onHorizontalDragEnd: _end,
        child: widget.child,
      );
}
