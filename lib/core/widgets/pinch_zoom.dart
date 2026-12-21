import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// A photo or a video that two fingers pull larger, the way feeds do it:
/// the picture lifts above the whole page, follows the fingers, and goes
/// back into its place when they let go.
///
/// One finger is never taken: scrolling the feed, swiping a carousel, a tap
/// and a double tap all work as before. Only when a second finger lands
/// before anything else has claimed the first does the pinch begin, and then
/// it holds both fingers, so the page under it cannot scroll.
///
/// While it is lifted the child itself moves into the root overlay (it is
/// not built a second time), so a video keeps playing from where it was.
class PinchZoom extends StatefulWidget {
  final Widget child;

  /// How far the picture can be pulled, as a multiple of its own size.
  final double maxScale;

  /// True when the picture lifts, false once it is back in its place: a
  /// story waits meanwhile.
  final ValueChanged<bool>? onZoom;

  const PinchZoom(
      {super.key, required this.child, this.maxScale = 4, this.onZoom});

  @override
  State<PinchZoom> createState() => _PinchZoomState();
}

@immutable
class _Zoom {
  final double scale;
  final Offset offset;
  const _Zoom(this.scale, this.offset);
  static const rest = _Zoom(1, Offset.zero);
}

class _PinchZoomState extends State<PinchZoom>
    with SingleTickerProviderStateMixin {
  final _childKey = GlobalKey();
  final _zoom = ValueNotifier<_Zoom>(_Zoom.rest);
  late final AnimationController _settle;

  OverlayEntry? _entry;
  RenderBox? _overlayBox;

  /// Where the child sat in the overlay when it was lifted.
  Rect _home = Rect.zero;

  /// The point of the child the fingers first held, in the child's own space.
  Offset _anchor = Offset.zero;
  Offset _focalAtStart = Offset.zero;
  double _spanAtStart = 1;
  _Zoom _zoomAtStart = _Zoom.rest;
  _Zoom _settleFrom = _Zoom.rest;

  bool get _lifted => _entry != null;

  @override
  void initState() {
    super.initState();
    _settle = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 220))
      ..addListener(_onSettle)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed) _drop();
      });
  }

  Offset _inOverlay(Offset global) =>
      _overlayBox?.globalToLocal(global) ?? global;

  void _start(Offset a, Offset b) {
    final box = context.findRenderObject();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final overlayBox = overlay?.context.findRenderObject();
    if (box is! RenderBox ||
        !box.hasSize ||
        overlay == null ||
        overlayBox is! RenderBox) {
      return;
    }
    _settle.stop();
    _overlayBox = overlayBox;
    final first = _inOverlay(a), second = _inOverlay(b);
    _focalAtStart = (first + second) / 2;
    _spanAtStart = (first - second).distance.clamp(1.0, double.infinity);
    _zoomAtStart = _zoom.value;
    if (_lifted) return;
    _home = box.localToGlobal(Offset.zero, ancestor: overlayBox) & box.size;
    _anchor = _focalAtStart - _home.topLeft;
    _zoomAtStart = _Zoom.rest;
    _zoom.value = _Zoom.rest;
    final entry = OverlayEntry(builder: _lift);
    setState(() => _entry = entry);
    overlay.insert(entry);
    widget.onZoom?.call(true);
  }

  void _update(Offset a, Offset b) {
    if (!_lifted) return;
    final first = _inOverlay(a), second = _inOverlay(b);
    final span = (first - second).distance;
    _zoom.value = _Zoom(
        (_zoomAtStart.scale * span / _spanAtStart).clamp(1.0, widget.maxScale),
        _zoomAtStart.offset + ((first + second) / 2 - _focalAtStart));
  }

  void _end() {
    if (!_lifted) return;
    _settleFrom = _zoom.value;
    _settle.forward(from: 0);
  }

  void _onSettle() {
    final t = Curves.easeOutCubic.transform(_settle.value);
    _zoom.value = _Zoom(_settleFrom.scale + (1 - _settleFrom.scale) * t,
        Offset.lerp(_settleFrom.offset, Offset.zero, t)!);
  }

  /// Puts the child back into the page.
  void _drop() {
    final entry = _entry;
    if (entry == null) return;
    if (mounted) {
      setState(() => _entry = null);
    } else {
      _entry = null;
    }
    entry
      ..remove()
      ..dispose();
    _zoom.value = _Zoom.rest;
    if (mounted) widget.onZoom?.call(false);
  }

  Widget _lift(BuildContext context) => IgnorePointer(
        child: ValueListenableBuilder<_Zoom>(
          valueListenable: _zoom,
          // The same element that sat in the page: a video keeps its player.
          child: KeyedSubtree(key: _childKey, child: widget.child),
          builder: (context, zoom, child) => Stack(children: [
            Positioned.fill(
                child: ColoredBox(
                    color: Colors.black.withValues(
                        alpha: ((zoom.scale - 1) * .7).clamp(0.0, .7)))),
            Positioned.fromRect(
                rect: _home,
                child: Transform.translate(
                    offset: zoom.offset,
                    child: Transform(
                        origin: _anchor,
                        transform:
                            Matrix4.diagonal3Values(zoom.scale, zoom.scale, 1),
                        child: child))),
          ]),
        ),
      );

  @override
  void didUpdateWidget(covariant PinchZoom oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The lifted copy is built by the overlay, from this widget's child;
    // the overlay is outside this subtree, so not during this build.
    if (_entry != null) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _entry?.markNeedsBuild());
    }
  }

  @override
  void dispose() {
    _settle.dispose();
    final entry = _entry;
    _entry = null;
    entry
      ?..remove()
      ..dispose();
    _zoom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A browser keeps its own pinch; nothing is taken from it.
    if (kIsWeb) return widget.child;
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        _TwoFingers: GestureRecognizerFactoryWithHandlers<_TwoFingers>(
            () => _TwoFingers(debugOwner: this),
            (recognizer) => recognizer
              ..onStart = _start
              ..onUpdate = _update
              ..onEnd = _end),
      },
      // The page keeps the picture's room while it is away.
      child: _lifted
          ? SizedBox.fromSize(size: _home.size)
          : KeyedSubtree(key: _childKey, child: widget.child),
    );
  }
}

/// Takes a touch only as a pair: nothing with one finger, both fingers at
/// once when the second lands while the first is still undecided.
class _TwoFingers extends OneSequenceGestureRecognizer {
  _TwoFingers({super.debugOwner});

  void Function(Offset first, Offset second)? onStart;
  void Function(Offset first, Offset second)? onUpdate;
  VoidCallback? onEnd;

  final _points = <int, Offset>{};
  bool _pinching = false;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      _points.length < 2 && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _points[event.pointer] = event.position;
    if (_points.length == 2 && !_pinching) {
      _pinching = true;
      // Before a scroll, a page swipe or a tap can take either finger.
      resolve(GestureDisposition.accepted);
      final pair = _points.values.toList();
      onStart?.call(pair[0], pair[1]);
    }
  }

  @override
  void handleEvent(PointerEvent event) {
    if (!_points.containsKey(event.pointer)) return;
    if (event is PointerMoveEvent) {
      _points[event.pointer] = event.position;
      if (_pinching && _points.length == 2) {
        final pair = _points.values.toList();
        onUpdate?.call(pair[0], pair[1]);
      }
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      final held = _pinching;
      _release(event.pointer);
      // A lone finger that lifts was never ours: the tap under it wins.
      if (!held) {
        resolvePointer(event.pointer, GestureDisposition.rejected);
      }
      stopTrackingPointer(event.pointer);
    }
  }

  void _release(int pointer) {
    if (_points.remove(pointer) == null) return;
    if (_pinching && _points.length < 2) {
      _pinching = false;
      onEnd?.call();
      // The finger that stays does nothing more until it lifts.
    }
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {
    // A scroll or a long press took this finger first.
    _release(pointer);
    stopTrackingPointer(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _points.clear();
    _pinching = false;
  }

  @override
  String get debugDescription => 'two fingers';
}
