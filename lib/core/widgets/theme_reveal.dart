import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// Горим солиход шинэ өнгө нь товшсон цэгээс ТОЙРОГ болон тэлж
/// бүх дэлгэцийг бүрхэнэ (Telegram маягийн circular reveal).
///
/// Ажиллах зарчим: солихын өмнө одоогийн дэлгэцийн зургийг авч дээр нь
/// тавина → горимыг солино (доор нь шинэ өнгөөр зурагдана) → хуучин
/// зургийн голд өсөх нүх гаргаж шинийг ил болгоно.
///
/// Зураг авч чадахгүй (платформ) эсвэл "хөдөлгөөн багасгах" асаалттай
/// бол зүгээр шууд солино — эвдрэлгүй.
class ThemeReveal extends StatefulWidget {
  final Widget child;
  const ThemeReveal({super.key, required this.child});

  static ThemeRevealState? maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<ThemeRevealState>();

  @override
  State<ThemeReveal> createState() => ThemeRevealState();
}

class ThemeRevealState extends State<ThemeReveal>
    with SingleTickerProviderStateMixin {
  final _boundaryKey = GlobalKey();
  late final AnimationController _c;

  @override
  void initState() {
    super.initState();
    // Create the ticker while the element is active, even if run is never used.
    _c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 680),
    );
  }

  ui.Image? _snapshot;
  Offset _origin = Offset.zero;
  bool _busy = false;

  /// The choice not made yet: a tap while the picture of the screen is being
  /// taken takes the place of the one before it. Null once it is made.
  Future<void> Function()? _next;

  /// [origin] — дэлгэцийн (global) координат, ихэвчлэн toggle-ийн төв.
  /// [apply] — жинхэнэ горим солих үйлдэл.
  Future<void> run({
    required Offset? origin,
    required Future<void> Function() apply,
  }) async {
    if (_busy) {
      // Never dropped: the switch has moved already and the theme would stay
      // behind it. The circle that is spreading goes on over the new colours.
      if (_next != null) {
        _next = apply;
      } else {
        await apply();
      }
      return;
    }
    final reduceMotion = MediaQuery.of(context).disableAnimations;
    final boundary = _boundaryKey.currentContext?.findRenderObject()
        as RenderRepaintBoundary?;
    if (reduceMotion || boundary == null || origin == null) {
      await apply();
      return;
    }

    _busy = true;
    _next = apply;
    Future<void> make() {
      final choice = _next!;
      _next = null;
      return choice();
    }

    var made = false;
    try {
      final dpr = MediaQuery.of(context).devicePixelRatio;
      final image = await boundary.toImage(pixelRatio: dpr);
      if (!mounted) {
        image.dispose();
        return;
      }
      final box = context.findRenderObject() as RenderBox;
      setState(() {
        _snapshot = image;
        _origin = box.globalToLocal(origin);
      });

      await make();
      made = true;
      // 1) горимын rebuild, 2) бүх элементийг дахин зурах pass
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      await _c.forward(from: 0);
    } catch (_) {
      if (made) return;
      if (_next == null) rethrow; // the choice itself could not be kept
      await make(); // no picture of the screen: without the circle
    } finally {
      _next = null;
      final old = _snapshot;
      if (mounted) {
        setState(() => _snapshot = null);
        _c.value = 0;
      }
      old?.dispose();
      _busy = false;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    _snapshot?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snap = _snapshot;
    // Бүтэц нь үргэлж ижил (Stack) — child дахин mount хийгдэхгүй.
    return Stack(
      alignment: Alignment.topLeft,
      children: [
        RepaintBoundary(key: _boundaryKey, child: widget.child),
        if (snap != null)
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _c,
                builder: (_, __) => CustomPaint(
                  painter: _RevealPainter(
                    image: snap,
                    origin: _origin,
                    t: Curves.easeInOutCubic.transform(_c.value),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _RevealPainter extends CustomPainter {
  final ui.Image image;
  final Offset origin;
  final double t;

  _RevealPainter({required this.image, required this.origin, required this.t});

  @override
  void paint(Canvas canvas, Size size) {
    // Эх цэгээс хамгийн алс буланд хүрэх радиус
    final maxR = [
      Offset.zero,
      Offset(size.width, 0),
      Offset(0, size.height),
      Offset(size.width, size.height),
    ].map((c) => (c - origin).distance).reduce(math.max);
    final radius = maxR * t;

    // Хуучин зураг — голдоо өсөх тойрог нүхтэй
    canvas.save();
    canvas.clipPath(Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addOval(Rect.fromCircle(center: origin, radius: radius)));
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Offset.zero & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
    canvas.restore();

    // Тэлж буй ирмэг дээр зөөлөн неон гэрэл
    if (t > 0 && t < 1) {
      canvas.drawCircle(
        origin,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..color = const Color(0xFFC026D3).withValues(alpha: 0.45 * (1 - t))
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
    }
  }

  @override
  bool shouldRepaint(_RevealPainter old) =>
      old.t != t || old.image != image || old.origin != origin;
}
