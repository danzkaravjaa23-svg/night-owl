import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/image_crop.dart';
import '../../../core/theme/app_radii.dart';

/// Backgrounds for a post made of words only. The words are drawn on one of
/// these and published as an ordinary picture, so every screen and every
/// older app build shows the post without knowing about text posts.
const textCardBackgrounds = <List<Color>>[
  [Color(0xFF7B5BFF), Color(0xFFE94BD8)],
  [Color(0xFF1E3CFF), Color(0xFF16B8D9)],
  [Color(0xFFFF7A3D), Color(0xFFFF3D77)],
  [Color(0xFF0B8F5A), Color(0xFF1FB6A6)],
  [Color(0xFFB3123C), Color(0xFF5B1A8C)],
  [Color(0xFF16161D), Color(0xFF34344A)],
];

/// The published picture: a 4:5 portrait, the feed's own frame.
const textCardSize = Size(1080, 1350);

/// Longest text a card takes (the composer's caption limit).
const textCardMaxLength = 300;

// Montserrat is a bundled pubspec family, registered at launch: nothing to load.
TextStyle _cardFont() => const TextStyle(
    fontFamily: AppTextStyles.fontFamily, fontWeight: FontWeight.w700);

/// Draws [text] centered on background [style], as large as fits. All
/// measures scale with [size], so the small preview matches the picture.
void paintTextCard(Canvas canvas, Size size, String text, int style,
    {TextStyle? font}) {
  final colors = textCardBackgrounds[style % textCardBackgrounds.length];
  final rect = Offset.zero & size;
  canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: colors)
            .createShader(rect));
  // Two soft shapes give the flat gradient some depth.
  canvas.drawCircle(Offset(size.width * .88, size.height * .1),
      size.width * .36, Paint()..color = Colors.white.withValues(alpha: .08));
  canvas.drawCircle(Offset(size.width * .08, size.height * .96),
      size.width * .46, Paint()..color = Colors.black.withValues(alpha: .1));

  // Grids crop this picture to a square or 3:4: the words stay inside the
  // part every crop keeps.
  final padX = size.width * .1, padY = size.height * .15;
  final maxWidth = size.width - 2 * padX, maxHeight = size.height - 2 * padY;
  final unit = size.width / textCardSize.width;
  final base = (font ?? _cardFont())
      .copyWith(color: Colors.white, height: 1.25, letterSpacing: 0);
  TextPainter layout(double points, {int? maxLines}) => TextPainter(
      text: TextSpan(text: text, style: base.copyWith(fontSize: points * unit)),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
      maxLines: maxLines,
      ellipsis: maxLines == null ? null : '…')
    ..layout(maxWidth: maxWidth);

  var low = 34.0, high = 96.0;
  var best = layout(low);
  if (best.height > maxHeight) {
    // Even the smallest size is too tall: keep the lines that fit.
    final line = best.preferredLineHeight;
    best.dispose();
    best = layout(low, maxLines: (maxHeight / line).floor().clamp(1, 99));
  } else {
    for (var i = 0; i < 7; i++) {
      final middle = (low + high) / 2;
      final candidate = layout(middle);
      if (candidate.height <= maxHeight) {
        best.dispose();
        best = candidate;
        low = middle;
      } else {
        candidate.dispose();
        high = middle;
      }
    }
  }
  best.paint(
      canvas,
      Offset(padX + (maxWidth - best.width) / 2,
          padY + (maxHeight - best.height) / 2));
  best.dispose();
}

/// The JPEG that is uploaded for a words-only post.
Future<Uint8List> renderTextCardJpeg(String text, int style) async {
  final font = _cardFont();
  final recorder = ui.PictureRecorder();
  paintTextCard(Canvas(recorder), textCardSize, text, style, font: font);
  final picture = recorder.endRecording();
  final image = await picture.toImage(
      textCardSize.width.round(), textCardSize.height.round());
  picture.dispose();
  try {
    return await cropPictureToJpeg(image,
        maxSide: textCardSize.height.round(), quality: 90);
  } finally {
    image.dispose();
  }
}

/// Live preview of the card in the composer.
class TextPostCard extends StatelessWidget {
  final String text;
  final int style;
  const TextPostCard({super.key, required this.text, required this.style});

  @override
  Widget build(BuildContext context) => AspectRatio(
        aspectRatio: textCardSize.width / textCardSize.height,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppRadii.lg),
          child: CustomPaint(
              painter: _TextCardPainter(text, style, _cardFont()),
              child: const SizedBox.expand()),
        ),
      );
}

class _TextCardPainter extends CustomPainter {
  final String text;
  final int style;
  final TextStyle font;
  const _TextCardPainter(this.text, this.style, this.font);

  @override
  void paint(Canvas canvas, Size size) =>
      paintTextCard(canvas, size, text, style, font: font);

  @override
  bool shouldRepaint(covariant _TextCardPainter old) =>
      old.text != text || old.style != style;
}
