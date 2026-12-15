import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/constants/stickers.dart';
import '../../../core/widgets/owl_sticker.dart';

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
}

/// Draws [sticker] on a canvas of [canvas]. One finger moves it, two make it
/// larger or smaller and turn it; a tap selects it, and the selected one has
/// a button that takes it away.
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

  @override
  Widget build(BuildContext context) {
    final sticker = widget.sticker, canvas = widget.canvas;
    final owl = isOwlSticker(sticker.text);
    final side = canvas.width * (owl ? 0.42 : 0.22) * sticker.scale;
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
                    sticker.scale = (_scale * move.scale).clamp(0.35, 2.4);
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
                    dimension: side,
                    child: owl
                        ? OwlSticker(sticker.text)
                        : FittedBox(child: Text(sticker.text))),
              ),
            ),
          ),
        ),
        if (widget.selected && widget.enabled)
          Positioned(
            left: buttonLeft,
            top: buttonTop,
            child: Semantics(
              button: true,
              label: 'Sticker хасах',
              child: GestureDetector(
                key: const ValueKey('story-sticker-remove'),
                behavior: HitTestBehavior.opaque,
                onTap: widget.onRemove,
                child: const SizedBox.square(
                  dimension: button,
                  child: Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                          color: Colors.black87, shape: BoxShape.circle),
                      child: Padding(
                        padding: EdgeInsets.all(6),
                        child: Icon(Icons.close_rounded,
                            color: Colors.white, size: 16),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}
