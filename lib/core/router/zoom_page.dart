import 'package:flutter/cupertino.dart';
import 'package:go_router/go_router.dart';

import '../widgets/app_motion.dart';

/// The tile a post is opened from. Its page grows out of that tile and
/// shrinks back into it, so the eye never loses the picture.
class ZoomFrom {
  final Rect tile;

  /// What the tile shows, for the page to show until its own photo is there.
  final String photo;
  const ZoomFrom({required this.tile, required this.photo});
}

/// Opens the post [id] out of [tile], the context of the tile itself.
/// Without a [photo] (a video, words only) the page slides in as others do.
Future<void> openPostFrom(BuildContext tile, String id, {String? photo}) {
  final box = tile.findRenderObject();
  return tile.push('/post/$id',
      extra: photo == null || box is! RenderBox || !box.hasSize
          ? null
          : ZoomFrom(
              tile: box.localToGlobal(Offset.zero) & box.size, photo: photo));
}

class ZoomPage extends Page<void> {
  final ZoomFrom from;

  /// From the top of the page, under the status bar, to its photo.
  final double photoTop;
  final Widget child;
  const ZoomPage(
      {super.key,
      required this.from,
      required this.photoTop,
      required this.child});

  @override
  Route<void> createRoute(BuildContext context) => _ZoomRoute(this);
}

/// Opens and closes by zooming; a swipe from the left edge drags the page
/// aside as on every other page of an iPhone app.
class _ZoomRoute extends PageRoute<void>
    with CupertinoRouteTransitionMixin<void> {
  _ZoomRoute(ZoomPage page) : super(settings: page);

  ZoomPage get _page => settings as ZoomPage;

  @override
  Widget buildContent(BuildContext context) => _page.child;

  @override
  String? get title => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 340);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 260);

  /// The page underneath stays where it is: the tile must not move away.
  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      (_, __, ___, ____, child) => child;

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    final dragged = navigator?.userGestureInProgress ?? false;
    return _Zoom(
        animation: dragged || AppMotion.reduced(context)
            ? kAlwaysCompleteAnimation
            : animation,
        page: _page,
        child: super.buildTransitions(
            context,
            dragged || AppMotion.reduced(context)
                ? animation
                : kAlwaysCompleteAnimation,
            secondaryAnimation,
            child));
  }
}

class _Zoom extends StatelessWidget {
  final Animation<double> animation;
  final ZoomPage page;
  final Widget child;
  const _Zoom(
      {required this.animation, required this.page, required this.child});

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final tile = page.from.tile;
    final small = tile.width / size.width;
    // The page's photo lies on the tile when it starts.
    final start = Offset(tile.left,
        tile.top - (MediaQuery.paddingOf(context).top + page.photoTop) * small);
    return AnimatedBuilder(
        animation: animation,
        child: child,
        builder: (_, child) {
          final t = Curves.easeOutCubic.transform(animation.value);
          final scale = small + (1 - small) * t;
          final at = Offset.lerp(start, Offset.zero, t)!;
          final window = Rect.lerp(tile, Offset.zero & size, t)!;
          return ClipRect(
              clipper: _Window(window),
              clipBehavior: t == 1 ? Clip.none : Clip.hardEdge,
              child: Transform(
                  transform: Matrix4.translationValues(at.dx, at.dy, 0)
                    ..scaleByDouble(scale, scale, 1, 1),
                  child: child));
        });
  }
}

class _Window extends CustomClipper<Rect> {
  final Rect window;
  const _Window(this.window);

  @override
  Rect getClip(Size size) => window;

  @override
  bool shouldReclip(_Window old) => old.window != window;
}
