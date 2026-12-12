import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Follows a finger moving to the right and goes back once it has gone far
/// enough or fast enough; otherwise the page slides back into place.
/// Vertical swipes still move between pages, and widgets with their own
/// sideways drags (a seek line, a photo carousel) keep them.
class SwipeBack extends StatefulWidget {
  final bool enabled;
  final VoidCallback onBack;
  final Widget child;
  const SwipeBack(
      {super.key,
      required this.enabled,
      required this.onBack,
      required this.child});

  @override
  State<SwipeBack> createState() => _SwipeBackState();
}

class _SwipeBackState extends State<SwipeBack>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shift;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _shift = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 180));
  }

  @override
  void dispose() {
    _shift.dispose();
    super.dispose();
  }

  void _settle(double width, double velocity) {
    if (_leaving) return;
    if (_shift.value > 0.3 || (velocity > 700 && _shift.value > 0.02)) {
      _leaving = true;
      HapticFeedback.selectionClick();
      widget.onBack();
    } else {
      _shift.animateBack(0, curve: Curves.easeOut);
    }
  }

  @override
  Widget build(BuildContext context) {
    // The same tree whether or not going back is possible: switching it
    // (a page opened on top changes that) must not rebuild the reels.
    final enabled = widget.enabled;
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth <= 0 ? 1.0 : box.maxWidth;
      return GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: !enabled
            ? null
            : (d) {
                if (_leaving) return;
                _shift.value = (_shift.value + (d.primaryDelta ?? 0) / width)
                    .clamp(0.0, 1.0);
              },
        onHorizontalDragEnd:
            !enabled ? null : (d) => _settle(width, d.primaryVelocity ?? 0),
        onHorizontalDragCancel: !enabled ? null : () => _settle(width, 0),
        child: AnimatedBuilder(
          animation: _shift,
          builder: (context, child) => Transform.translate(
              offset: Offset(_shift.value * width, 0), child: child),
          child: widget.child,
        ),
      );
    });
  }
}
