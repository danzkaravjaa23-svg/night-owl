import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/constants/stickers.dart';
import '../../../core/widgets/owl_sticker.dart';
import '../../../core/l10n/tr.dart';

/// The words and the owl sticker of a video story travel together in its
/// caption, the sticker on the last line.
({String words, String? sticker}) splitStoryCaption(String? caption) {
  final text = (caption ?? '').trim();
  if (isOwlSticker(text)) return (words: '', sticker: text);
  final at = text.lastIndexOf('\n');
  final last = text.substring(at + 1).trim();
  return at >= 0 && isOwlSticker(last)
      ? (words: text.substring(0, at).trim(), sticker: last)
      : (words: text, sticker: null);
}

String joinStoryCaption(String words, String? sticker) => [
      words.trim(),
      if (sticker != null) sticker
    ].where((part) => part.isNotEmpty).join('\n');

/// An owl sticker or an emoji put on a story photo. [center] is a share of
/// the canvas, so it keeps its place whatever the canvas measures.
class StorySticker {
  final String text;
  Offset center;
  double scale;
  double angle;
  StorySticker(this.text,
      {this.center = const Offset(0.5, 0.35), this.scale = 1, this.angle = 0});

  static const minScale = 0.35, maxScale = 2.4;

  /// As `stories.stickers` keeps it: a video cannot have its stickers drawn
  /// into the picture.
  Map<String, dynamic> toJson() => {
        't': text,
        'x': double.parse(center.dx.toStringAsFixed(4)),
        'y': double.parse(center.dy.toStringAsFixed(4)),
        's': double.parse(scale.toStringAsFixed(3)),
        'a': double.parse(angle.toStringAsFixed(3)),
      };

  /// The stickers of a saved story. Only owl stickers and emoji are shown:
  /// the column is no way to put other words on a story.
  static List<StorySticker> listFrom(Object? json) => [
        if (json is List)
          for (final row in json.take(20))
            if (row is Map)
              if ((row['t'], row['x'], row['y'], row['s'], row['a'])
                  case (
                    final String text,
                    final num x,
                    final num y,
                    final num scale,
                    final num angle
                  ))
                if (isOwlSticker(text) ||
                    (text.length <= 12 &&
                        !text.contains(RegExp(r'[\p{L}\p{N}]', unicode: true))))
                  StorySticker(text,
                      center: Offset(x.toDouble().clamp(0.0, 1.0),
                          y.toDouble().clamp(0.0, 1.0)),
                      scale: scale.toDouble().clamp(minScale, maxScale),
                      angle: angle.toDouble()),
      ];

  /// How wide and high it is on a canvas that is [width] wide.
  double side(double width) =>
      width * (isOwlSticker(text) ? 0.42 : 0.22) * scale;
}

/// The stickers of a published video story, where its author put them.
class StoryStickersLayer extends StatelessWidget {
  final List<StorySticker> stickers;
  const StoryStickersLayer({super.key, required this.stickers});

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: LayoutBuilder(
          builder: (_, box) => Stack(children: [
            for (final sticker in stickers)
              Positioned(
                left: sticker.center.dx * box.maxWidth -
                    sticker.side(box.maxWidth) / 2,
                top: sticker.center.dy * box.maxHeight -
                    sticker.side(box.maxWidth) / 2,
                child: Transform.rotate(
                  angle: sticker.angle,
                  child: SizedBox.square(
                      dimension: sticker.side(box.maxWidth),
                      child: _picture(sticker.text, animated: true)),
                ),
              ),
          ]),
        ),
      );
}

Widget _picture(String text, {bool animated = false}) => isOwlSticker(text)
    ? OwlSticker(text, animated: animated)
    : FittedBox(child: Text(text));

/// Draws [sticker] on a canvas of [canvas]. One finger moves it, two make it
/// larger or smaller and turn it; a tap selects it, and the selected one has
/// a button that takes it away and a corner that is dragged to change its
/// size with one finger.
class StoryStickerView extends StatefulWidget {
  final StorySticker sticker;
  final Size canvas;
  final bool enabled, selected;
  final VoidCallback onSelect, onChanged, onRemove;
  const StoryStickerView(
      {super.key,
      required this.sticker,
      required this.canvas,
      required this.enabled,
      required this.selected,
      required this.onSelect,
      required this.onChanged,
      required this.onRemove});

  @override
  State<StoryStickerView> createState() => _StoryStickerViewState();
}

class _StoryStickerViewState extends State<StoryStickerView> {
  double _scale = 1, _angle = 0;

  /// Where the size corner is held, from the middle of the sticker.
  Offset _corner = Offset.zero, _cornerFrom = Offset.zero;

  @override
  Widget build(BuildContext context) {
    final sticker = widget.sticker, canvas = widget.canvas;
    final side = sticker.side(canvas.width);
    // Room around it for a finger and for the button.
    const margin = 22.0;
    final box = side + margin * 2;
    final left = sticker.center.dx * canvas.width - box / 2;
    final top = sticker.center.dy * canvas.height - box / 2;
    // The button stays on the canvas, where a finger can reach it, also
    // when a large sticker hangs over the edge.
    const button = 44.0;
    final buttonLeft = math.min(box - button, canvas.width - left - button);
    final buttonTop = math.max(0.0, -top);
    final cornerTop = math.min(box - button, canvas.height - top - button);
    return Positioned(
      left: left,
      top: top,
      width: box,
      height: box,
      child: Stack(children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.enabled ? widget.onSelect : null,
          onScaleStart: !widget.enabled
              ? null
              : (_) {
                  _scale = sticker.scale;
                  _angle = sticker.angle;
                  widget.onSelect();
                },
          onScaleUpdate: !widget.enabled
              ? null
              : (move) {
                  sticker.center = Offset(
                      (sticker.center.dx +
                              move.focalPointDelta.dx / canvas.width)
                          .clamp(0.0, 1.0),
                      (sticker.center.dy +
                              move.focalPointDelta.dy / canvas.height)
                          .clamp(0.0, 1.0));
                  if (move.pointerCount > 1) {
                    sticker.scale = (_scale * move.scale)
                        .clamp(StorySticker.minScale, StorySticker.maxScale);
                    sticker.angle = _angle + move.rotation;
                  }
                  widget.onChanged();
                },
          child: Center(
            child: Transform.rotate(
              angle: sticker.angle,
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                    border: Border.all(
                        color: widget.selected
                            ? Colors.white70
                            : Colors.transparent)),
                child: SizedBox.square(
                    dimension: side, child: _picture(sticker.text)),
              ),
            ),
          ),
        ),
        if (widget.selected && widget.enabled) ...[
          Positioned(
            left: buttonLeft,
            top: buttonTop,
            child: Semantics(
              button: true,
              label: tr('Sticker хасах'),
              child: GestureDetector(
                key: const ValueKey('story-sticker-remove'),
                behavior: HitTestBehavior.opaque,
                onTap: widget.onRemove,
                child: const _Knob(Icons.close_rounded, size: button),
              ),
            ),
          ),
          Positioned(
            left: buttonLeft,
            top: cornerTop,
            child: Semantics(
              label: tr('Sticker-ийн хэмжээ'),
              child: GestureDetector(
                key: const ValueKey('story-sticker-size'),
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) {
                  _scale = sticker.scale;
                  _corner = _cornerFrom = Offset(
                      buttonLeft + button / 2 - box / 2,
                      cornerTop + button / 2 - box / 2);
                },
                onPanUpdate: (drag) {
                  _corner += drag.delta;
                  final from = math.max(1.0, _cornerFrom.distance);
                  sticker.scale = (_scale * _corner.distance / from)
                      .clamp(StorySticker.minScale, StorySticker.maxScale);
                  widget.onChanged();
                },
                // Arrows along the way this corner is dragged.
                child: Transform.flip(
                    flipX: true,
                    child:
                        const _Knob(Icons.open_in_full_rounded, size: button)),
              ),
            ),
          ),
        ],
      ]),
    );
  }
}

/// A small round button on the edge of a sticker, with room for a finger.
class _Knob extends StatelessWidget {
  final IconData icon;
  final double size;
  const _Knob(this.icon, {required this.size});

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: size,
        child: Center(
          child: DecoratedBox(
            decoration: const BoxDecoration(
                color: Colors.black87, shape: BoxShape.circle),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(icon, color: Colors.white, size: 16),
            ),
          ),
        ),
      );
}
