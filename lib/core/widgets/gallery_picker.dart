import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/device_gallery.dart';
import '../theme/app_colors.dart';
import '../theme/app_icons.dart';
import '../theme/app_radii.dart';
import '../theme/app_spacing.dart';
import '../theme/app_text_styles.dart';
import '../theme/app_theme.dart';
import 'app_sheet.dart';
import 'gradient_button.dart';

/// The phone's photos and videos inside the app, newest first: the first step
/// of a new post, story or reel. It asks for the permission by itself as soon
/// as it opens; then a tap chooses.
///
/// Without the permission it says why it is needed and offers
/// [withoutPermission] (the phone's own picker needs none). Where the app has
/// no gallery of its own it calls [onUnavailable], and the screen shows its
/// buttons for the phone's picker instead.
class GalleryPicker extends StatefulWidget {
  final DeviceGallery gallery;
  final GalleryKind kind;

  /// How many can be chosen, and how many of those may be videos. With
  /// several, taps number the tiles and "Дараах" hands them over; with one,
  /// a tap does.
  final int maxItems;
  final int maxVideos;

  /// Why an item cannot be chosen, or null. Its tile is dimmed and a tap on
  /// it tells the reason.
  final String? Function(GalleryItem item)? problem;

  /// Takes the chosen items in the order they were tapped. The picker shows
  /// progress until it completes.
  final Future<void> Function(List<GalleryItem> items) onPicked;

  /// Opens the phone's own picker, which also has the pictures that are only
  /// in the cloud.
  final VoidCallback onSystemPicker;
  final VoidCallback onUnavailable;

  /// Puts a camera before the first photo.
  final VoidCallback? onCamera;

  /// At the end of the top row, beside the album's name.
  final Widget? trailing;

  /// How to go on without the permission; by default [onSystemPicker].
  final Widget? withoutPermission;

  /// Width / height of a tile.
  final double tileRatio;

  /// For the always-dark screens, in the Day theme too.
  final bool dark;

  const GalleryPicker({
    super.key,
    this.gallery = const DeviceGallery(),
    this.kind = GalleryKind.all,
    this.maxItems = 1,
    int? maxVideos,
    this.problem,
    required this.onPicked,
    required this.onSystemPicker,
    required this.onUnavailable,
    this.onCamera,
    this.trailing,
    this.withoutPermission,
    this.tileRatio = 1,
    this.dark = false,
  }) : maxVideos = maxVideos ?? maxItems;

  static const pageSize = 120;

  @override
  State<GalleryPicker> createState() => _GalleryPickerState();
}

class _GalleryPickerState extends State<GalleryPicker>
    with WidgetsBindingObserver {
  late final ThemeData? _theme = widget.dark ? AppTheme.dark : null;

  /// Null until the phone has answered.
  GalleryAccess? _access;
  bool _asking = false;

  /// Null: everything, whatever folder it is in.
  GalleryAlbum? _album;

  /// Null until the first page came.
  List<GalleryItem>? _items;
  bool _more = true;
  bool _loading = false;
  bool _failed = false;

  /// Counts reloads, so a late page of another album is dropped.
  int _query = 0;

  final _chosen = <GalleryItem>[];
  bool _handingOver = false;

  bool get _several => widget.maxItems > 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _open();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _open() async {
    final access = await widget.gallery.access();
    if (!mounted) return;
    access == GalleryAccess.denied ? await _ask() : _use(access);
  }

  /// Shows the phone's permission dialog.
  Future<GalleryAccess?> _ask() async {
    if (_asking) return null;
    _asking = true;
    try {
      final access = await widget.gallery.request();
      if (mounted) _use(access);
      return access;
    } finally {
      _asking = false;
    }
  }

  /// The button: when the phone no longer shows its dialog, the settings are
  /// the only place left to allow it.
  Future<void> _allow() async {
    if (await _ask() == GalleryAccess.blocked) _openSettings();
  }

  Future<void> _openSettings() async {
    try {
      await widget.gallery.openSettings();
    } catch (_) {
      // The phone's own picker is still there.
    }
  }

  void _use(GalleryAccess access) {
    if (access == GalleryAccess.unavailable) {
      widget.onUnavailable();
      return;
    }
    setState(() => _access = access);
    if (access.open) _reload();
  }

  /// Back from the settings, the camera or another app: the permission or the
  /// photos may be different now.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state != AppLifecycleState.resumed || _asking || _access == null) {
      return;
    }
    final access = await widget.gallery.access();
    if (!mounted || _asking) return;
    // Only asking can tell "blocked" from "denied": keep what is known.
    if (access == GalleryAccess.denied && _access == GalleryAccess.blocked) {
      return;
    }
    _use(access);
  }

  /// Loads again from the newest. What is on screen stays until it came.
  Future<void> _reload() async {
    final query = ++_query;
    final limit = math.max(GalleryPicker.pageSize, _items?.length ?? 0);
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final items = await widget.gallery
          .items(widget.kind, album: _album?.id, limit: limit);
      if (!mounted || query != _query) return;
      setState(() {
        _items = items;
        _more = items.length >= limit;
        _loading = false;
        if (_access == GalleryAccess.limited && _album == null && !_more) {
          // The person may have taken a chosen photo away from the app.
          _chosen.removeWhere((item) => !items.contains(item));
        }
      });
    } catch (_) {
      if (!mounted || query != _query) return;
      setState(() {
        _loading = false;
        _failed = _items == null;
      });
    }
  }

  Future<void> _loadMore() async {
    final items = _items;
    if (_loading || !_more || items == null) return;
    final query = _query;
    _loading = true;
    try {
      final page = await widget.gallery.items(widget.kind,
          album: _album?.id,
          offset: items.length,
          limit: GalleryPicker.pageSize);
      if (!mounted || query != _query) return;
      setState(() {
        _loading = false;
        _more = page.length >= GalleryPicker.pageSize;
        // A photo added meanwhile moves the pages, so one can come twice.
        final known = items.toSet();
        _items = [...items, ...page.where((item) => !known.contains(item))];
      });
    } catch (_) {
      // Scrolling on tries again.
      if (query == _query) _loading = false;
    }
  }

  void _say(String message) {
    // Above the "Дараах" button: it is what the person needs next.
    final button = _several && _chosen.isNotEmpty;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(message),
          duration: const Duration(seconds: 3),
          behavior: SnackBarBehavior.floating,
          margin: EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page,
              button ? 84 : AppSpacing.page)));
  }

  void _tap(GalleryItem item) {
    if (_handingOver) return;
    final problem = widget.problem?.call(item);
    if (problem != null) return _say(problem);
    if (!_several) {
      _chosen
        ..clear()
        ..add(item);
      _handOver();
      return;
    }
    final at = _chosen.indexOf(item);
    if (at < 0 && _chosen.length >= widget.maxItems) {
      return _say('${widget.maxItems} хүртэл файл сонгоно.');
    }
    if (at < 0 &&
        item.isVideo &&
        _chosen.where((other) => other.isVideo).length >= widget.maxVideos) {
      return _say('${widget.maxVideos} хүртэл видео сонгоно.');
    }
    HapticFeedback.selectionClick();
    setState(() => at < 0 ? _chosen.add(item) : _chosen.removeAt(at));
  }

  Future<void> _handOver() async {
    if (_handingOver || _chosen.isEmpty) return;
    setState(() => _handingOver = true);
    try {
      await widget.onPicked(List.unmodifiable(_chosen));
    } finally {
      if (mounted) {
        setState(() {
          _handingOver = false;
          if (!_several) _chosen.clear();
        });
      }
    }
  }

  Future<void> _chooseAlbum() async {
    final choice = await showAppSheet<_AlbumChoice>(
      context: context,
      dark: widget.dark,
      builder: (_) => _AlbumSheet(
          gallery: widget.gallery,
          kind: widget.kind,
          newest: _album == null ? _items?.firstOrNull : null,
          selected: _album?.id),
    );
    if (choice == null || !mounted) return;
    if (choice.system) return widget.onSystemPicker();
    if (choice.album?.id == _album?.id) return;
    setState(() {
      _album = choice.album;
      _items = null;
      _more = true;
    });
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final theme = _theme;
    final body = Builder(builder: _body);
    return theme == null ? body : Theme(data: theme, child: body);
  }

  Widget _body(BuildContext context) {
    final access = _access;
    if (access != null && !access.open) return _noPermission(context, access);
    return Column(children: [
      _topRow(context),
      if (access == GalleryAccess.limited) _limitedNote(context),
      Expanded(child: _grid(context)),
      if (_several && _chosen.isNotEmpty)
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.page, AppSpacing.x2, AppSpacing.page, AppSpacing.x3),
            child: GradientButton(
                key: const ValueKey('gallery-next'),
                label: 'Дараах (${_chosen.length})',
                busy: _handingOver,
                onPressed: _handOver),
          ),
        ),
    ]);
  }

  Widget _topRow(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x2),
        child: Row(children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const ValueKey('gallery-album'),
                onPressed: _access == null || _handingOver ? null : _chooseAlbum,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Flexible(
                    child: Text(_album?.title ?? _everything,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.title
                            .copyWith(color: _primary(context))),
                  ),
                  const SizedBox(width: AppSpacing.x1),
                  Icon(Icons.keyboard_arrow_down_rounded,
                      color: _primary(context), size: 22),
                ]),
              ),
            ),
          ),
          if (widget.trailing != null) widget.trailing!,
        ]),
      );

  Widget _limitedNote(BuildContext context) => Container(
        width: double.infinity,
        color: _surface(context),
        padding: const EdgeInsets.fromLTRB(
            AppSpacing.page, AppSpacing.x2, AppSpacing.x2, AppSpacing.x1),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Зөвхөн таны зөвшөөрсөн зураг, бичлэг харагдаж байна.',
              style:
                  AppTextStyles.bodySm.copyWith(color: _secondary(context))),
          Wrap(children: [
            for (final (label, action) in [
              ('Нэмж сонгох', _allow),
              ('Бүгдийг харуулах', _openSettings),
            ])
              TextButton(
                  onPressed: action,
                  style: TextButton.styleFrom(
                      padding: const EdgeInsets.only(right: AppSpacing.x4),
                      textStyle: AppTextStyles.btnSm),
                  child: Text(label)),
          ]),
        ]),
      );

  Widget _grid(BuildContext context) {
    final items = _items;
    if (items == null && _failed) {
      return _Note(
          icon: Icons.cloud_off_outlined,
          title: 'Зургийн санг уншиж чадсангүй',
          action: TextButton(
              onPressed: _reload, child: const Text('Дахин оролдох')));
    }
    final camera = widget.onCamera == null ? 0 : 1;
    if (items != null && items.isEmpty && camera == 0) {
      return _Note(
          icon: widget.kind == GalleryKind.videos
              ? Icons.videocam_outlined
              : Icons.photo_library_outlined,
          title: widget.kind == GalleryKind.videos
              ? 'Видео алга байна'
              : 'Зураг, бичлэг алга байна',
          action: TextButton(
              onPressed: widget.onSystemPicker,
              child: const Text(_systemPicker)));
    }
    return LayoutBuilder(builder: (context, box) {
      final columns = (box.maxWidth / 140).floor().clamp(3, 6);
      final width = box.maxWidth / columns;
      // Finer than this cannot be seen on so small a picture.
      final scale = math.min(MediaQuery.devicePixelRatioOf(context), 2.5);
      final pixels = (
        width: (width * scale).round(),
        height: (width / widget.tileRatio * scale).round()
      );
      return NotificationListener<ScrollNotification>(
        onNotification: (scroll) {
          if (scroll.metrics.extentAfter < 1600) _loadMore();
          return false;
        },
        child: GridView.builder(
          // A new album starts at its newest photo.
          key: ValueKey('gallery-grid-${_album?.id}'),
          padding:
              EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
          physics: items == null ? const NeverScrollableScrollPhysics() : null,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: 1.5,
              mainAxisSpacing: 1.5,
              childAspectRatio: widget.tileRatio),
          itemCount: items == null ? columns * 8 : items.length + camera,
          itemBuilder: (context, i) {
            if (i < camera) return _cameraTile(context);
            if (items == null) return ColoredBox(color: _surface(context));
            final item = items[i - camera];
            final order = _chosen.indexOf(item);
            return _Tile(
              key: ValueKey('gallery-${item.id}'),
              item: item,
              image: GalleryThumbnail(widget.gallery, item,
                  width: pixels.width, height: pixels.height),
              order: _several && order >= 0 ? order + 1 : null,
              numbered: _several,
              refused: widget.problem?.call(item) != null,
              busy: !_several && _handingOver && order >= 0,
              onTap: () => _tap(item),
            );
          },
        ),
      );
    });
  }

  Widget _cameraTile(BuildContext context) => Semantics(
        button: true,
        label: 'Камер',
        excludeSemantics: true,
        child: GestureDetector(
          key: const ValueKey('gallery-camera'),
          onTap: _handingOver ? null : widget.onCamera,
          child: ColoredBox(
            color: _surface(context),
            child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.camera_alt_outlined,
                      color: _primary(context), size: 30),
                  const SizedBox(height: AppSpacing.x1),
                  Text('Камер',
                      style: AppTextStyles.labelMd
                          .copyWith(color: _primary(context))),
                ]),
          ),
        ),
      );

  Widget _noPermission(BuildContext context, GalleryAccess access) {
    final blocked = access == GalleryAccess.blocked;
    return _Note(
      icon: Icons.photo_library_outlined,
      title: 'Зураг, бичлэгээ эндээс шууд сонгоорой',
      text: blocked
          ? 'Утасны тохиргоонд энэ аппад зураг, видео харах зөвшөөрөл өгнө үү: '
              'Зөвшөөрөл → Зураг, видео → Зөвшөөрөх.'
          : 'Утасныхаа зураг, бичлэгийг харах зөвшөөрөл өгнө үү. '
              'Зөвхөн таны сонгосон нь аппад орно.',
      action: Column(children: [
        GradientButton(
            label: blocked ? 'Тохиргоо нээх' : 'Зөвшөөрөх',
            onPressed: blocked ? _openSettings : _allow),
        const SizedBox(height: AppSpacing.x4),
        widget.withoutPermission ??
            TextButton(
                onPressed: widget.onSystemPicker,
                child: const Text(_systemPicker)),
      ]),
    );
  }
}

const _everything = 'Сүүлийн үеийнх';
const _systemPicker = 'Утасны сонгогчоор сонгох';

// A dark picker has its own Theme, so the colours follow that and not the
// app's mode.
bool _isDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;
Color _primary(BuildContext context) =>
    _isDark(context) ? AppColors.textPrimaryDark : AppColors.textPrimaryLight;
Color _secondary(BuildContext context) => _isDark(context)
    ? AppColors.textSecondaryDark
    : AppColors.textSecondaryLight;
Color _surface(BuildContext context) =>
    _isDark(context) ? AppColors.bgSurfaceDark : AppColors.bgSurfaceLight;

/// 0:07, 12:30, 1:02:03
String galleryDuration(Duration duration) {
  // A clip of 400 ms is not 0:00.
  final seconds = math.max(1, (duration.inMilliseconds / 1000).round());
  String two(int n) => n.toString().padLeft(2, '0');
  final minutes = seconds ~/ 60;
  return minutes < 60
      ? '$minutes:${two(seconds % 60)}'
      : '${minutes ~/ 60}:${two(minutes % 60)}:${two(seconds % 60)}';
}

class _Tile extends StatelessWidget {
  final GalleryItem item;
  final ImageProvider image;

  /// Its place among the chosen ones, from 1; null when it is not chosen.
  final int? order;
  final bool numbered;
  final bool refused;
  final bool busy;
  final VoidCallback onTap;
  const _Tile(
      {super.key,
      required this.item,
      required this.image,
      required this.order,
      required this.numbered,
      required this.refused,
      required this.busy,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    final length =
        item.duration > Duration.zero ? galleryDuration(item.duration) : null;
    return Semantics(
      button: true,
      selected: numbered ? order != null : null,
      label: [
        item.isVideo ? 'Видео' : 'Зураг',
        if (item.isVideo && length != null) length,
        if (refused) 'сонгох боломжгүй',
      ].join(', '),
      excludeSemantics: true,
      onTap: onTap,
      child: GestureDetector(
        onTap: onTap,
        child: Stack(fit: StackFit.expand, children: [
          ColoredBox(color: _surface(context)),
          Image(
            image: image,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (context, _, __) => Center(
                child: Icon(
                    item.isVideo
                        ? Icons.videocam_outlined
                        : AppIcons.imageBroken,
                    color: _secondary(context),
                    size: 26)),
          ),
          if (order != null)
            ColoredBox(color: Colors.white.withValues(alpha: .28)),
          if (refused) const ColoredBox(color: Colors.black54),
          if (item.isVideo)
            Positioned(
              right: 6,
              bottom: 5,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.videocam_rounded,
                    color: Colors.white, size: 14, shadows: _shadow),
                if (length != null) ...[
                  const SizedBox(width: 3),
                  Text(length,
                      textScaler: TextScaler.noScaling,
                      style: AppTextStyles.labelMd
                          .copyWith(color: Colors.white, shadows: _shadow)),
                ],
              ]),
            ),
          if (numbered && !refused)
            Positioned(top: 6, right: 6, child: _Badge(order: order)),
          if (busy)
            const ColoredBox(
                color: Colors.black45,
                child: Center(
                    child: SizedBox.square(
                        dimension: 26,
                        child: CircularProgressIndicator(
                            color: Colors.white, strokeWidth: 2.5)))),
        ]),
      ),
    );
  }

  static const _shadow = [Shadow(color: Colors.black87, blurRadius: 4)];
}

class _Badge extends StatelessWidget {
  final int? order;
  const _Badge({required this.order});

  @override
  Widget build(BuildContext context) => Container(
        width: 24,
        height: 24,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: order == null ? Colors.black26 : AppColors.accentStart,
          border: Border.all(color: Colors.white, width: 1.5),
        ),
        child: order == null
            ? null
            : Text('$order',
                textScaler: TextScaler.noScaling,
                style: AppTextStyles.labelMd.copyWith(
                    color: Colors.white,
                    letterSpacing: 0,
                    fontWeight: FontWeight.w700)),
      );
}

/// An icon, a sentence and what to do, in the place of the grid.
class _Note extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? text;
  final Widget action;
  const _Note(
      {required this.icon,
      required this.title,
      this.text,
      required this.action});

  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.x6),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 52, color: _secondary(context)),
              const SizedBox(height: AppSpacing.x4),
              Text(title,
                  textAlign: TextAlign.center,
                  style:
                      AppTextStyles.title.copyWith(color: _primary(context))),
              if (text != null) ...[
                const SizedBox(height: AppSpacing.x2),
                Text(text!,
                    textAlign: TextAlign.center,
                    style: AppTextStyles.bodyMd
                        .copyWith(color: _secondary(context))),
              ],
              const SizedBox(height: AppSpacing.x5),
              action,
            ]),
          ),
        ),
      );
}

/// [album] null with [system] false: everything.
typedef _AlbumChoice = ({GalleryAlbum? album, bool system});

class _AlbumSheet extends StatefulWidget {
  final DeviceGallery gallery;
  final GalleryKind kind;

  /// Cover of the first row, when it is known.
  final GalleryItem? newest;
  final String? selected;
  const _AlbumSheet(
      {required this.gallery,
      required this.kind,
      required this.newest,
      required this.selected});

  @override
  State<_AlbumSheet> createState() => _AlbumSheetState();
}

class _AlbumSheetState extends State<_AlbumSheet> {
  List<GalleryAlbum>? _albums;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    var albums = const <GalleryAlbum>[];
    try {
      albums = await widget.gallery.albums(widget.kind);
    } catch (_) {
      // "Everything" and the phone's picker are still offered.
    }
    if (mounted) setState(() => _albums = albums);
  }

  @override
  Widget build(BuildContext context) {
    final albums = _albums;
    return ConstrainedBox(
      constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .7),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const AppSheetHeader(title: 'Цомог', showClose: true),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom + AppSpacing.x3),
            children: [
              _row(
                  cover: widget.newest ?? albums?.firstOrNull?.cover,
                  title: _everything,
                  selected: widget.selected == null,
                  choice: (album: null, system: false)),
              if (albums == null)
                const Padding(
                    padding: EdgeInsets.all(AppSpacing.x4),
                    child: Center(
                        child: SizedBox.square(
                            dimension: 22,
                            child: CircularProgressIndicator(strokeWidth: 2))))
              else
                for (final album in albums)
                  _row(
                      cover: album.cover,
                      title: album.title,
                      subtitle: '${album.count}',
                      selected: widget.selected == album.id,
                      choice: (album: album, system: false)),
              _row(
                  icon: Icons.cloud_outlined,
                  title: 'Өөр газраас сонгох',
                  subtitle: 'Утасны сонгогч, Google Photos',
                  choice: (album: null, system: true)),
            ],
          ),
        ),
      ]),
    );
  }

  Widget _row(
          {GalleryItem? cover,
          IconData? icon,
          required String title,
          String? subtitle,
          bool selected = false,
          required _AlbumChoice choice}) =>
      InkWell(
        onTap: () => Navigator.of(context).pop(choice),
        child: Padding(
          padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.page, vertical: AppSpacing.x2),
          child: Row(children: [
            ClipRRect(
              borderRadius: AppRadii.smR,
              child: Container(
                width: 56,
                height: 56,
                color: _surface(context),
                child: cover == null
                    ? Icon(icon ?? Icons.photo_library_outlined,
                        color: _secondary(context), size: 24)
                    : Image(
                        image: GalleryThumbnail(widget.gallery, cover,
                            width: 168, height: 168),
                        fit: BoxFit.cover,
                        excludeFromSemantics: true,
                        errorBuilder: (context, _, __) => Icon(
                            AppIcons.imageBroken,
                            color: _secondary(context),
                            size: 22)),
              ),
            ),
            const SizedBox(width: AppSpacing.x3),
            Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTextStyles.labelLg
                            .copyWith(color: _primary(context))),
                    if (subtitle != null)
                      Text(subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTextStyles.bodySm
                              .copyWith(color: _secondary(context))),
                  ]),
            ),
            if (selected)
              Icon(AppIcons.selected,
                  semanticLabel: 'Сонгосон',
                  color: _isDark(context)
                      ? AppColors.accentTextDark
                      : AppColors.accentTextLight,
                  size: 22),
          ]),
        ),
      );
}
