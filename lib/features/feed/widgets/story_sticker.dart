import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/constants/stickers.dart';
import '../../../core/widgets/owl_sticker.dart';
import 'story_overlays.dart';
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

/// Where the words of a story stand, with their font and colour. For a video
/// this travels among its stickers, while the words stay in the caption: there
/// they are checked and searched, and older builds show them at the bottom.
class StoryWordsPlace extends StorySticker {
  int font, color;

  /// Which side the lines keep to: 0 the middle, 1 left, 2 right.
  int lines;

  /// On a ground of their colour.
  bool ground;
  StoryWordsPlace(
      {super.center = const Offset(0.5, 0.45),
      super.scale,
      super.angle,
      this.font = 0,
      this.color = 0,
      this.lines = 0,
      this.ground = false})
      : super(_mark);

  /// Has letters, so [StorySticker.listFrom] of every build leaves it out.
  static const _mark = '#words';

  @override
  Map<String, dynamic> toJson() => {
        ...super.toJson(),
        'f': font,
        'c': color,
        if (lines != 0) 'l': lines,
        if (ground) 'b': 1,
      };

  static StoryWordsPlace? from(Object? json) {
    if (json is! List) return null;
    for (final row in json) {
      if (row
          case {
            't': _mark,
            'x': final num x,
            'y': final num y,
            's': final num scale,
            'a': final num angle
          }) {
        final font = row['f'], color = row['c'], lines = row['l'];
        return StoryWordsPlace(
            center: Offset(
                x.toDouble().clamp(0.0, 1.0), y.toDouble().clamp(0.0, 1.0)),
            scale: scale
                .toDouble()
                .clamp(StorySticker.minScale, StorySticker.maxScale),
            angle: angle.toDouble(),
            // A font of a newer build is the plain one here.
            font: font is int && font >= 0 && font < storyFonts.length
                ? font
                : 0,
            color: color is int
                ? color.clamp(0, storyTextColors.length - 1)
                : 0,
            lines: lines is int ? lines.clamp(0, 2) : 0,
            ground: row['b'] == 1);
      }
    }
    return null;
  }

  /// As wide as the words get before they go on in the next line.
  static double width(Size canvas) => canvas.width * 0.8;
  static double letters(Size canvas) => canvas.width / 13;

  TextAlign get align =>
      const [TextAlign.center, TextAlign.left, TextAlign.right][lines];

  /// Names its line height and spacing: else each page lends the words its
  /// own, and they look different where they are written, measured and shown.
  TextStyle style(double letters) =>
      storyTextStyle(font, color, letters, ground: ground)
          .copyWith(height: 1.43, letterSpacing: 0);

  static EdgeInsets groundPadding(double letters) =>
      EdgeInsets.symmetric(horizontal: letters * .4, vertical: letters * .2);

  BoxDecoration? decoration(double letters) => ground
      ? BoxDecoration(
          color: storyTextColors[color],
          borderRadius: BorderRadius.circular(letters * .35))
      : null;

  /// How much room [words] take on [canvas].
  Size sizeOn(Size canvas, String words) {
    final painter = TextPainter(
        text: TextSpan(
            text: words, style: style(letters(canvas))),
        textAlign: align,
        textDirection: TextDirection.ltr)
      ..layout(maxWidth: width(canvas));
    var size = painter.size;
    painter.dispose();
    if (ground) size = groundPadding(letters(canvas)).inflateSize(size);
    return size * scale;
  }

  /// The words themselves, to be put into a box of [sizeOn]. The phone's text
  /// size does not count: everybody sees them as the author did.
  Widget picture(Size canvas, String words,
          {void Function(String location)? onOpen}) =>
      FittedBox(
        child: Container(
          padding:
              ground ? groundPadding(letters(canvas)) : EdgeInsets.zero,
          decoration: decoration(letters(canvas)),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width(canvas)),
            child: MediaQuery.withNoTextScaling(
              child: StoryWords(words,
                  onOpen: onOpen,
                  align: align,
                  style: style(letters(canvas))),
            ),
          ),
        ),
      );
}

/// The words of a published video story, where their author put them.
class StoryWordsLayer extends StatefulWidget {
  final StoryWordsPlace place;
  final String words;
  final void Function(String location)? onOpen;
  const StoryWordsLayer(
      {super.key, required this.place, required this.words, this.onOpen});

  @override
  State<StoryWordsLayer> createState() => _StoryWordsLayerState();
}

class _StoryWordsLayerState extends State<StoryWordsLayer> {
  @override
  void initState() {
    super.initState();
    // Measured anew once the font itself has come.
    storyTextStyle(widget.place.font, widget.place.color, 20);
    storyFontsReady().then((_) {
      if (mounted) setState(() {});
    }, onError: (Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final StoryWordsLayer(:place, :words, :onOpen) = widget;
    return IgnorePointer(
        // A tap goes to the next story, unless there is a name or tag to open.
        ignoring: !words.contains(RegExp('[@#]')),
        child: LayoutBuilder(builder: (_, box) {
          final canvas = box.biggest, size = place.sizeOn(canvas, words);
          return Stack(clipBehavior: Clip.none, children: [
            Positioned(
              left: place.center.dx * canvas.width - size.width / 2,
              top: place.center.dy * canvas.height - size.height / 2,
              width: size.width,
              height: size.height,
              child: Transform.rotate(
                  angle: place.angle,
                  child: place.picture(canvas, words, onOpen: onOpen)),
            ),
          ]);
        }),
      );
  }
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

/// Nearly upright or lying becomes exactly that: a finger does not find it.
double _straightened(double turned) {
  // Within one turn, however often the finger went around.
  final angle = math.atan2(math.sin(turned), math.cos(turned));
  final quarter = (angle / (math.pi / 2)).round() * math.pi / 2;
  return (angle - quarter).abs() < 0.07 ? quarter : angle;
}

/// Draws [sticker] on a canvas of [canvas]. One finger moves it, two make it
/// larger or smaller and turn it; a tap selects it, and the selected one has
/// a button that takes it away and two corners for one finger: one changes
/// its size, the other turns it.
class StoryStickerView extends StatefulWidget {
  final StorySticker sticker;
  final Size canvas;
  final bool enabled, selected;
  final VoidCallback onSelect, onChanged, onRemove;

  /// Words are drawn by their owner, and a tap on them edits them.
  final ({Size size, Widget child, VoidCallback onTap})? words;
  const StoryStickerView(
      {super.key,
      this.words,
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
    final words = widget.words;
    final size = words?.size ?? Size.square(sticker.side(canvas.width));
    // Turned words need another room than they do lying flat.
    final turned = words == null ? 0.0 : sticker.angle;
    final sin = math.sin(turned).abs(), cos = math.cos(turned).abs();
    // Room around it for a finger and for the button.
    const margin = 22.0;
    final box = Size(size.width * cos + size.height * sin + margin * 2,
        size.width * sin + size.height * cos + margin * 2);
    final left = sticker.center.dx * canvas.width - box.width / 2;
    final top = sticker.center.dy * canvas.height - box.height / 2;
    // The button stays on the canvas, where a finger can reach it, also
    // when a large sticker hangs over the edge.
    const button = 44.0;
    final buttonLeft =
        math.min(box.width - button, canvas.width - left - button);
    final turnLeft = math.max(0.0, -left);
    final buttonTop = math.max(0.0, -top);
    final cornerTop =
        math.min(box.height - button, canvas.height - top - button);
    return Positioned(
      left: left,
      top: top,
      width: box.width,
      height: box.height,
      child: Stack(children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.enabled ? words?.onTap ?? widget.onSelect : null,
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
                    sticker.angle = _straightened(_angle + move.rotation);
                  }
                  widget.onChanged();
                },
          child: OverflowBox(
            maxWidth: double.infinity,
            maxHeight: double.infinity,
            child: Transform.rotate(
              angle: sticker.angle,
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                    border: Border.all(
                        color: widget.selected
                            ? Colors.white70
                            : Colors.transparent)),
                child: SizedBox.fromSize(
                    size: size, child: words?.child ?? _picture(sticker.text)),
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
                      buttonLeft + button / 2 - box.width / 2,
                      cornerTop + button / 2 - box.height / 2);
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
          Positioned(
            left: turnLeft,
            top: cornerTop,
            child: Semantics(
              label: tr('Sticker-ийн өнцөг'),
              child: GestureDetector(
                key: const ValueKey('story-sticker-turn'),
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) {
                  _angle = sticker.angle;
                  _corner = _cornerFrom = Offset(
                      turnLeft + button / 2 - box.width / 2,
                      cornerTop + button / 2 - box.height / 2);
                },
                // Turns with the finger, around the middle.
                onPanUpdate: (drag) {
                  _corner += drag.delta;
                  sticker.angle = _straightened(
                      _angle + _corner.direction - _cornerFrom.direction);
                  widget.onChanged();
                },
                child: const _Knob(Icons.rotate_right_rounded, size: button),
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
