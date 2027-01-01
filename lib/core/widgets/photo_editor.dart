import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../constants/photo_filters.dart';
import '../constants/stickers.dart';
import '../theme/app_colors.dart';
import '../theme/app_radii.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';
import '../utils/image_crop.dart';
import 'app_sheet.dart';
import 'owl_sticker.dart';
import '../l10n/tr.dart';

/// What the row under the picture offers now.
enum PhotoTool { crop, filter, draw }

/// Colours to draw and to write with.
const photoInks = <Color>[
  Colors.white,
  Colors.black,
  Colors.redAccent,
  Colors.amberAccent,
  Colors.lightBlueAccent,
  Colors.lightGreenAccent,
  AppColors.accentPurple,
];

/// One line drawn by hand, in the picture's pixels.
class PhotoStroke {
  final Color color;
  final double width;
  final List<Offset> points;
  PhotoStroke(this.color, this.width, Offset start) : points = [start];
}

/// Words, an emoji or an owl sticker put on the picture, in its pixels.
class PhotoItem {
  final String text;

  /// The owl sticker's picture; null for words and emoji.
  final ui.Image? sticker;
  Offset center;

  /// Letter size of words, side of a sticker.
  double size;
  double angle;
  int ink;

  /// Words wrap at this width for [size]; it grows with them.
  final double wrap;
  PhotoItem(this.text,
      {this.sticker,
      required this.center,
      required this.size,
      required this.wrap,
      this.angle = 0,
      this.ink = 0})
      : _firstSize = size;

  final double _firstSize;

  TextPainter _words() => TextPainter(
      text: TextSpan(
          text: text,
          style: TextStyle(
              fontFamily: AppTextStyles.fontFamily,
              fontSize: size,
              height: 1.2,
              fontWeight: FontWeight.w800,
              color: photoInks[ink],
              shadows: [
                Shadow(
                    blurRadius: size * 0.18,
                    color: photoInks[ink] == Colors.black
                        ? Colors.white70
                        : Colors.black54)
              ])),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr)
    ..layout(maxWidth: wrap * size / _firstSize);

  Size measure() {
    if (sticker != null) return Size.square(size);
    final words = _words();
    final measured = words.size;
    words.dispose();
    return measured;
  }

  void paint(Canvas canvas) {
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(angle);
    final picture = sticker;
    if (picture != null) {
      canvas.drawImageRect(
          picture,
          Offset.zero &
              Size(picture.width.toDouble(), picture.height.toDouble()),
          Rect.fromCenter(center: Offset.zero, width: size, height: size),
          Paint()..filterQuality = FilterQuality.high);
    } else {
      final words = _words();
      words.paint(canvas, Offset(-words.width / 2, -words.height / 2));
      words.dispose();
    }
    canvas.restore();
  }

  /// Whether [point] is on it, with [slack] around it for a finger.
  bool holds(Offset point, double slack) {
    final from = point - center;
    final cos = math.cos(-angle), sin = math.sin(-angle);
    final local =
        Offset(from.dx * cos - from.dy * sin, from.dx * sin + from.dy * cos);
    final box = measure();
    return local.dx.abs() <= box.width / 2 + slack &&
        local.dy.abs() <= box.height / 2 + slack;
  }
}

/// Everything done to one photo: its crop and turn, a colour look, and what
/// was drawn, written or stuck on it. Nothing touches the photo itself until
/// [render].
class PhotoEditorController extends ChangeNotifier {
  final Uint8List photo;
  PhotoEditorController(this.photo) {
    _decode();
  }

  ui.Image? image;

  /// Unknown format: it can be shown and sent, not edited.
  bool undecodable = false;
  bool _gone = false;

  int turns = 0;
  double? shape;
  int filter = 0;
  PhotoTool tool = PhotoTool.crop;
  int ink = 2;
  int pen = 1;
  final strokes = <PhotoStroke>[];
  final items = <PhotoItem>[];
  final _history = <Object>[];
  PhotoItem? selected;

  // The crop is what shows inside the frame: the picture is laid out to
  // cover it (scale _cover) and the person zooms and drags it.
  TransformationController _view = TransformationController();
  String? _viewFor;
  Size _frame = Size.zero;
  double _cover = 1;

  static const pens = [4.0, 9.0, 18.0];

  bool get editable => image != null;
  bool get marked => strokes.isNotEmpty || items.isNotEmpty;

  Future<void> _decode() async {
    try {
      final decoded = await decodePicture(photo);
      if (_gone) {
        decoded.dispose();
        return;
      }
      image = decoded;
    } catch (_) {
      if (_gone) return;
      undecodable = true;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _gone = true;
    _view.dispose();
    image?.dispose();
    for (final item in items) {
      item.sticker?.dispose();
    }
    super.dispose();
  }

  void _change(VoidCallback change) {
    if (_gone) return;
    change();
    notifyListeners();
  }

  void use(PhotoTool next) => _change(() {
        tool = next;
        selected = null;
      });
  void turn() => _change(() => turns = (turns + 1) % 4);
  void setShape(double? next) => _change(() => shape = next);
  void setFilter(int next) => _change(() => filter = next);
  void setPen(int next) => _change(() => pen = next);
  void setInk(int next) => _change(() {
        ink = next;
        selected?.ink = next;
      });
  void select(PhotoItem? item) {
    if (selected != item) _change(() => selected = item);
  }

  void undo() => _change(() {
        if (_history.isEmpty) return;
        final last = _history.removeLast();
        strokes.remove(last);
        if (items.remove(last)) (last as PhotoItem).sticker?.dispose();
        if (selected == last) selected = null;
      });

  void remove(PhotoItem item) => _change(() {
        items.remove(item);
        _history.remove(item);
        item.sticker?.dispose();
        if (selected == item) selected = null;
      });

  /// Picture pixels in one point on the screen, at the zoom shown now.
  double get _perPoint => 1 / (_cover * _view.value.getMaxScaleOnAxis());

  void _startStroke(Offset at) => _change(() {
        final stroke = PhotoStroke(photoInks[ink], pens[pen] * _perPoint, at);
        strokes.add(stroke);
        _history.add(stroke);
      });
  void _extendStroke(Offset at) => _change(() => strokes.last.points.add(at));

  PhotoItem? itemAt(Offset point) {
    for (final item in items.reversed) {
      if (item.holds(point, 10 * _perPoint)) return item;
    }
    return null;
  }

  /// Puts [item] in the middle of what is shown, upright on the screen.
  void _place(PhotoItem item) => _change(() {
        items.add(item);
        _history.add(item);
        tool = PhotoTool.crop;
        selected = item;
      });

  Offset _middle() {
    final picture = image!;
    final at = _cropRect().center;
    final w = picture.width.toDouble(), h = picture.height.toDouble();
    return switch (turns % 4) {
      1 => Offset(at.dy, h - at.dx),
      2 => Offset(w - at.dx, h - at.dy),
      3 => Offset(w - at.dy, at.dx),
      _ => at,
    };
  }

  void addWords(String text) {
    if (image == null || text.trim().isEmpty) return;
    final shown = _cropRect();
    // An emoji on its own starts larger than words.
    final emoji = text.characters.length == 1;
    _place(PhotoItem(text.trim(),
        center: _middle(),
        size: shown.shortestSide * (emoji ? 0.28 : 0.1),
        wrap: shown.width * 0.9,
        angle: -turns * math.pi / 2,
        ink: emoji || ink == 2 ? 0 : ink));
  }

  Future<void> addSticker(String sticker) async {
    final asset = owlStickerAsset(sticker);
    if (asset == null || image == null) return;
    final data = await rootBundle.load(asset);
    final picture = await decodePicture(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    if (_gone) {
      picture.dispose();
      return;
    }
    final shown = _cropRect();
    _place(PhotoItem(sticker,
        sticker: picture,
        center: _middle(),
        size: shown.shortestSide * 0.42,
        wrap: shown.width,
        angle: -turns * math.pi / 2));
  }

  void paintMarks(Canvas canvas) {
    for (final stroke in strokes) {
      final points = stroke.points;
      final paint = Paint()
        ..color = stroke.color
        ..strokeWidth = stroke.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      if (points.length == 1) {
        canvas.drawPoints(ui.PointMode.points, points, paint);
        continue;
      }
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (var i = 1; i < points.length - 1; i++) {
        final next = (points[i] + points[i + 1]) / 2;
        path.quadraticBezierTo(points[i].dx, points[i].dy, next.dx, next.dy);
      }
      path.lineTo(points.last.dx, points.last.dy);
      canvas.drawPath(path, paint);
    }
    for (final item in items) {
      item.paint(canvas);
    }
  }

  /// The part of the turned picture inside the frame, in its pixels.
  Rect _cropRect() {
    final matrix = _view.value;
    final shift = matrix.getTranslation();
    final unit = matrix.getMaxScaleOnAxis() * _cover;
    return Rect.fromLTWH(-shift.x / unit, -shift.y / unit, _frame.width / unit,
        _frame.height / unit);
  }

  /// Whether nothing was done to the photo. One that was never shown has no
  /// frame yet, and so no crop.
  bool get untouched {
    final picture = image;
    if (picture == null || _frame.isEmpty) return true;
    final crop = _cropRect();
    final full = Offset.zero & turnedSize(picture, turns);
    return turns == 0 &&
        filter == 0 &&
        !marked &&
        (crop.left - full.left).abs() < 1.5 &&
        (crop.top - full.top).abs() < 1.5 &&
        (crop.right - full.right).abs() < 1.5 &&
        (crop.bottom - full.bottom).abs() < 1.5;
  }

  /// The edited photo as a JPEG, or [photo] itself when nothing was done.
  Future<Uint8List> render({int maxSide = 1600, int quality = 86}) async {
    final picture = image;
    if (picture == null || untouched) return photo;
    return cropPictureToJpeg(picture,
        quarterTurns: turns,
        crop: _cropRect(),
        filter: kPhotoFilters[filter].matrix,
        draw: marked ? paintMarks : null,
        maxSide: maxSide,
        quality: quality);
  }
}

/// The picture in its crop frame, with everything that was put on it.
class PhotoEditorCanvas extends StatelessWidget {
  final PhotoEditorController controller;
  const PhotoEditorCanvas({super.key, required this.controller});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) => LayoutBuilder(
          builder: (context, box) => Center(child: _picture(box))));

  Widget _picture(BoxConstraints box) {
    final edit = controller;
    final image = edit.image;
    if (image == null) {
      return edit.undecodable
          ? Image.memory(edit.photo, fit: BoxFit.contain)
          : const CircularProgressIndicator(color: Colors.white70);
    }
    final turned = turnedSize(image, edit.turns);
    final shape = edit.shape ?? turned.width / turned.height;
    final maxW = box.maxWidth, maxH = box.maxHeight;
    final width = maxW / maxH > shape ? maxH * shape : maxW;
    final frame = Size(width, width / shape);
    final cover =
        math.max(frame.width / turned.width, frame.height / turned.height);
    final laid = Size(turned.width * cover, turned.height * cover);
    // A new shape, turn or screen size starts centered, at full view.
    final key = '${frame.width.toStringAsFixed(1)}x'
        '${frame.height.toStringAsFixed(1)}/${edit.turns}';
    if (key != edit._viewFor) {
      final old = edit._view;
      edit._view = TransformationController(Matrix4.translationValues(
          -(laid.width - frame.width) / 2,
          -(laid.height - frame.height) / 2,
          0));
      edit._viewFor = key;
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
    edit._frame = frame;
    edit._cover = cover;
    final matrix = kPhotoFilters[edit.filter].matrix;
    final drawing = edit.tool == PhotoTool.draw;
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.md),
      child: SizedBox.fromSize(
        size: frame,
        child: GestureDetector(
          onTap: () => edit.select(null),
          child: InteractiveViewer(
            key: ValueKey(key),
            transformationController: edit._view,
            constrained: false,
            panEnabled: !drawing,
            scaleEnabled: !drawing,
            minScale: 1,
            maxScale: 5,
            child: SizedBox.fromSize(
              size: laid,
              child: RotatedBox(
                quarterTurns: edit.turns,
                child: Stack(fit: StackFit.expand, children: [
                  RawImage(
                      image: image,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.medium),
                  // Over the picture only: ColorFiltered around a RawImage
                  // keeps the drawings' own colours.
                  if (matrix != null)
                    ColorFiltered(
                        colorFilter: ColorFilter.matrix(matrix),
                        child: RawImage(
                            image: image,
                            fit: BoxFit.fill,
                            filterQuality: FilterQuality.medium)),
                  _Marks(controller: edit, cover: cover),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The drawings and stickers over the picture, and the fingers on them.
class _Marks extends StatefulWidget {
  final PhotoEditorController controller;
  final double cover;
  const _Marks({required this.controller, required this.cover});

  @override
  State<_Marks> createState() => _MarksState();
}

class _MarksState extends State<_Marks> {
  int? _pointer;
  PhotoItem? _held;
  Offset _from = Offset.zero, _center = Offset.zero;
  double _size = 0, _angle = 0;

  PhotoEditorController get _edit => widget.controller;
  Offset _pixel(Offset local) => local / widget.cover;

  @override
  Widget build(BuildContext context) {
    final drawing = _edit.tool == PhotoTool.draw;
    return Listener(
      // Raw events, so a line starts exactly where the finger came down.
      onPointerDown: !drawing
          ? null
          : (event) {
              if (_pointer != null) return;
              _pointer = event.pointer;
              _edit._startStroke(_pixel(event.localPosition));
            },
      onPointerMove: (event) {
        if (event.pointer == _pointer) {
          _edit._extendStroke(_pixel(event.localPosition));
        }
      },
      onPointerUp: (event) {
        if (event.pointer == _pointer) _pointer = null;
      },
      onPointerCancel: (event) {
        if (event.pointer == _pointer) _pointer = null;
      },
      child: GestureDetector(
        key: const ValueKey('photo-marks'),
        onTapUp: drawing
            ? null
            : (tap) => _edit.select(_edit.itemAt(_pixel(tap.localPosition))),
        onScaleStart: drawing
            ? null
            : (start) {
                final item = _edit.itemAt(_pixel(start.localFocalPoint)) ??
                    _edit.selected;
                _held = item;
                if (item == null) return;
                _edit.select(item);
                _from = _pixel(start.localFocalPoint);
                _center = item.center;
                _size = item.size;
                _angle = item.angle;
              },
        onScaleUpdate: drawing
            ? null
            : (move) {
                final item = _held;
                if (item == null) return;
                _edit._change(() {
                  item.center = _center + _pixel(move.localFocalPoint) - _from;
                  if (move.pointerCount > 1) {
                    item.size = _edit._fit(_size * move.scale);
                    item.angle = _angle + move.rotation;
                  }
                });
              },
        onScaleEnd: drawing ? null : (_) => _held = null,
        child: CustomPaint(
            painter: _MarksPainter(_edit, widget.cover), size: Size.infinite),
      ),
    );
  }
}

extension on PhotoEditorController {
  /// Sizes stay between barely readable and wider than the picture.
  (double, double) get _sizes {
    final side = math.min(image!.width, image!.height).toDouble();
    return (side * 0.03, side * 0.95);
  }

  double _fit(double size) => size.clamp(_sizes.$1, _sizes.$2).toDouble();
}

class _MarksPainter extends CustomPainter {
  final PhotoEditorController edit;
  final double cover;
  _MarksPainter(this.edit, this.cover);

  // Only what was put on the picture takes the finger; the rest of it still
  // zooms and moves the crop. While drawing, all of it does.
  @override
  bool hitTest(Offset position) =>
      edit.tool == PhotoTool.draw || edit.itemAt(position / cover) != null;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.scale(cover);
    edit.paintMarks(canvas);
    final item = edit.selected;
    if (item != null) {
      final box = item.measure();
      final slack = 6 * edit._perPoint;
      canvas.translate(item.center.dx, item.center.dy);
      canvas.rotate(item.angle);
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromCenter(
                  center: Offset.zero,
                  width: box.width + slack * 2,
                  height: box.height + slack * 2),
              Radius.circular(slack)),
          Paint()
            ..color = Colors.white70
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5 * edit._perPoint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarksPainter old) => true;
}

/// The buttons at the top: crop, colour look, drawing, words, stickers.
class PhotoEditorActions extends StatelessWidget {
  final PhotoEditorController controller;
  final bool enabled;
  const PhotoEditorActions(
      {super.key, required this.controller, this.enabled = true});

  Future<void> _write(BuildContext context) async {
    final text = await showDialog<String>(
        context: context, builder: (_) => const _WordsDialog());
    if (text != null) controller.addWords(text);
  }

  Future<void> _stick(BuildContext context) async {
    final picked = await showAppSheet<String>(
        context: context, builder: (_) => const _StickerSheet());
    if (picked == null) return;
    isOwlSticker(picked)
        ? await controller.addSticker(picked)
        : controller.addWords(picked);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final on = enabled && controller.editable;
          Widget button(
                  String name, String tip, IconData icon, VoidCallback press,
                  {bool active = false}) =>
              SizedBox(
                width: 40,
                height: 48,
                child: IconButton(
                    key: ValueKey('photo-$name'),
                    tooltip: tip,
                    padding: EdgeInsets.zero,
                    onPressed: on ? press : null,
                    icon: Icon(icon,
                        size: 23,
                        color: !on
                            ? Colors.white30
                            : active
                                ? AppColors.neonCyanDark
                                : Colors.white)),
              );
          final tool = controller.selected == null ? controller.tool : null;
          return Row(mainAxisSize: MainAxisSize.min, children: [
            button('crop', tr('Тайрах, эргүүлэх'), Icons.crop_rotate_rounded,
                () => controller.use(PhotoTool.crop),
                active: tool == PhotoTool.crop),
            button('filter', 'Filter', Icons.auto_awesome_rounded,
                () => controller.use(PhotoTool.filter),
                active: tool == PhotoTool.filter),
            button('draw', tr('Зурах'), Icons.brush_rounded,
                () => controller.use(PhotoTool.draw),
                active: tool == PhotoTool.draw),
            button('words', tr('Бичвэр нэмэх'), Icons.text_fields_rounded,
                () => _write(context)),
            button('sticker', tr('Sticker нэмэх'), Icons.emoji_emotions_outlined,
                () => _stick(context)),
          ]);
        },
      );
}

/// The row under the picture for the tool in use. Always equally tall: a
/// taller one would resize the picture and start the crop over.
class PhotoEditorTools extends StatelessWidget {
  final PhotoEditorController controller;
  final bool enabled;
  const PhotoEditorTools(
      {super.key, required this.controller, this.enabled = true});

  /// Crop shapes: null keeps the picture's own shape.
  static List<(String, double?)> get shapes => <(String, double?)>[
    (tr('Эх'), null),
    ('1:1', 1),
    ('4:5', 4 / 5),
    ('16:9', 16 / 9),
  ];

  Widget _chip(String key, String label, bool chosen, VoidCallback press) =>
      Padding(
        padding: const EdgeInsets.only(left: AppSpacing.x2),
        child: ChoiceChip(
            key: ValueKey(key),
            label: Text(label),
            selected: chosen,
            showCheckmark: false,
            onSelected: enabled ? (_) => press() : null,
            labelStyle: AppTextStyles.bodyXs.copyWith(
                color: chosen ? Colors.white : Colors.white70,
                fontWeight: FontWeight.w600),
            // The theme's chip colour wins over backgroundColor: in the Day
            // theme the white label stood on a nearly white chip.
            color: WidgetStatePropertyAll(
                chosen ? AppColors.accentPurple : Colors.white12),
            side: BorderSide.none),
      );

  Widget _dot(int index) {
    final chosen = index == controller.ink;
    return Semantics(
      button: true,
      selected: chosen,
      label: tr('Өнгө {0}', [index + 1]),
      child: GestureDetector(
        key: ValueKey('photo-ink-$index'),
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => controller.setInk(index) : null,
        child: SizedBox(
          width: 36,
          height: 48,
          child: Center(
            child: Container(
              width: chosen ? 28 : 22,
              height: chosen ? 28 : 22,
              decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: photoInks[index],
                  border: Border.all(
                      color: chosen ? Colors.white : Colors.white38,
                      width: chosen ? 3 : 1)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _icon(String key, String tip, IconData icon, VoidCallback? press) =>
      IconButton(
          key: ValueKey(key),
          tooltip: tip,
          onPressed: enabled ? press : null,
          icon: Icon(icon, color: Colors.white, size: 22));

  List<Widget> _row() {
    final edit = controller;
    final item = edit.selected;
    if (item != null) {
      final (least, most) = edit._sizes;
      return [
        _icon('photo-item-remove', tr('Хасах'), Icons.delete_outline_rounded,
            () => edit.remove(item)),
        SizedBox(
          width: 150,
          child: Slider(
              key: const ValueKey('photo-item-size'),
              value: edit._fit(item.size),
              min: least,
              max: most,
              activeColor: Colors.white,
              inactiveColor: Colors.white24,
              label: tr('Хэмжээ'),
              onChanged: enabled
                  ? (size) => edit._change(() => item.size = size)
                  : null),
        ),
        if (item.sticker == null)
          for (var i = 0; i < photoInks.length; i++) _dot(i),
      ];
    }
    return switch (edit.tool) {
      PhotoTool.crop => [
          TextButton.icon(
              key: const ValueKey('chat-preview-rotate'),
              onPressed: enabled ? edit.turn : null,
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              icon: const Icon(Icons.rotate_90_degrees_cw_rounded, size: 20),
              label: Text(tr('Эргүүлэх##Rotate'))),
          for (final (label, shape) in shapes)
            _chip('chat-preview-shape-$label', label, edit.shape == shape,
                () => edit.setShape(shape)),
        ],
      PhotoTool.filter => [
          for (var i = 0; i < kPhotoFilters.length; i++)
            _chip('photo-filter-$i', i == 0 ? tr('Эх') : kPhotoFilters[i].name,
                edit.filter == i, () => edit.setFilter(i)),
        ],
      PhotoTool.draw => [
          _icon('photo-undo', tr('Буцаах'), Icons.undo_rounded,
              edit._history.isEmpty ? null : edit.undo),
          for (var i = 0; i < PhotoEditorController.pens.length; i++)
            GestureDetector(
              key: ValueKey('photo-pen-$i'),
              behavior: HitTestBehavior.opaque,
              onTap: enabled ? () => edit.setPen(i) : null,
              child: SizedBox(
                width: 34,
                height: 48,
                child: Center(
                  child: Container(
                      width: PhotoEditorController.pens[i] + 3,
                      height: PhotoEditorController.pens[i] + 3,
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color:
                              i == edit.pen ? Colors.white : Colors.white38)),
                ),
              ),
            ),
          for (var i = 0; i < photoInks.length; i++) _dot(i),
        ],
    };
  }

  String get _hint => controller.selected != null
      ? tr('Чирж зөөнө, хоёр хуруугаар томруулж эргүүлнэ')
      : switch (controller.tool) {
          PhotoTool.crop => tr('Хоёр хуруугаар томруулж, чирж тайрна'),
          PhotoTool.filter => tr('Өнгөний хэв сонгоно уу'),
          PhotoTool.draw => tr('Зураг дээр хуруугаараа зурна'),
        };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) =>
          Column(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(
              height: 48,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x2),
                child: Row(children: _row()),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(_hint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.bodyXs.copyWith(color: Colors.white54)),
            ),
          ]));
}

class _WordsDialog extends StatefulWidget {
  const _WordsDialog();
  @override
  State<_WordsDialog> createState() => _WordsDialogState();
}

class _WordsDialogState extends State<_WordsDialog> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(tr('Бичвэр нэмэх')),
        content: TextField(
            key: const ValueKey('photo-words-field'),
            controller: _text,
            autofocus: true,
            minLines: 1,
            maxLines: 4,
            maxLength: 120,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(hintText: tr('Юу бичих вэ?'))),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(tr('Болих'))),
          TextButton(
              key: const ValueKey('photo-words-add'),
              onPressed: () => Navigator.pop(context, _text.text),
              child: Text(tr('Нэмэх'))),
        ],
      );
}

class _StickerSheet extends StatelessWidget {
  const _StickerSheet();
  static const _emoji = [
    '💖', '🔥', '😂', '😍', '🥳', '😎', '🎉', '🍻', //
    '💜', '✨', '👀', '💯', '🙌', '💋', '📍', '🎵',
  ];

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.5,
          child: GridView.extent(
            maxCrossAxisExtent: 96,
            padding: const EdgeInsets.all(AppSpacing.x4),
            mainAxisSpacing: AppSpacing.x2,
            crossAxisSpacing: AppSpacing.x2,
            children: [
              for (final sticker in kOwlStickers)
                InkWell(
                    key: ValueKey('photo-sticker-$sticker'),
                    onTap: () => Navigator.pop(context, sticker),
                    child: OwlSticker(sticker)),
              for (final emoji in _emoji)
                InkWell(
                    key: ValueKey('photo-sticker-$emoji'),
                    onTap: () => Navigator.pop(context, emoji),
                    child: FittedBox(child: Text(emoji))),
            ],
          ),
        ),
      );
}
