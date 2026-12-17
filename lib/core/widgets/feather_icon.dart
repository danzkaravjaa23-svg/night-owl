import 'package:flutter/material.dart';

/// The owl's feather: the mark of "Өд", the points of Night Owl. Material has
/// no feather, so it is drawn here. Takes its size and colour from the icon
/// theme around it, like an [Icon].
class FeatherIcon extends StatelessWidget {
  final double? size;
  final Color? color;
  const FeatherIcon({super.key, this.size, this.color});

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    return ExcludeSemantics(
      child: CustomPaint(
        size: Size.square(size ?? theme.size ?? 24),
        painter: _FeatherPainter(
            color ?? theme.color ?? Theme.of(context).colorScheme.onSurface),
      ),
    );
  }
}

class _FeatherPainter extends CustomPainter {
  final Color color;
  const _FeatherPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24, size.height / 24);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.9
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    // The vane: from the tip (top right) round both sides to the quill, with
    // one split on the lower edge.
    canvas.drawPath(
        Path()
          ..moveTo(20.6, 3.4)
          ..cubicTo(13.6, 2.9, 6.4, 6.2, 5.6, 13.4)
          ..lineTo(5.6, 18.4)
          ..lineTo(10.6, 18.4)
          ..cubicTo(12.6, 18.2, 14.3, 17.5, 15.7, 16.4)
          ..lineTo(13.9, 14.6)
          ..lineTo(17.7, 14.2)
          ..cubicTo(20, 11.2, 20.9, 7.2, 20.6, 3.4)
          ..close(),
        line);
    // The shaft runs out of the feather as the quill.
    canvas.drawLine(const Offset(3.2, 20.8), const Offset(14.6, 9.4), line);
  }

  @override
  bool shouldRepaint(_FeatherPainter old) => old.color != color;
}
