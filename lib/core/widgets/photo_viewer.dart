import 'package:flutter/material.dart';

import 'authorized_media.dart';
import 'dark_system_ui.dart';
import '../l10n/tr.dart';

/// Full-screen photo with pinch-zoom; an optional action under it
/// (for example "Профайл харах").
Future<void> showPhotoViewer(BuildContext context, String url,
        {String? actionLabel, VoidCallback? onAction, VoidCallback? onSave}) =>
    Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.black,
      pageBuilder: (_, __, ___) => DarkSystemUi(
          child: _PhotoViewer(
              url: url,
              actionLabel: actionLabel,
              onAction: onAction,
              onSave: onSave)),
      transitionsBuilder: (_, a, __, child) =>
          FadeTransition(opacity: a, child: child),
    ));

/// A photo that two fingers zoom, and one finger moves while it is zoomed. What
/// turns the pages around it, or closes them, takes a finger sooner than it
/// can: [onZoomed] says when that has to let go.
class ZoomPhoto extends StatefulWidget {
  final ValueChanged<bool> onZoomed;
  final Widget child;
  const ZoomPhoto({super.key, required this.onZoomed, required this.child});

  @override
  State<ZoomPhoto> createState() => _ZoomPhotoState();
}

class _ZoomPhotoState extends State<ZoomPhoto> {
  late final _view = TransformationController()..addListener(_look);
  bool _zoomed = false;

  void _look() {
    final zoomed = _view.value.getMaxScaleOnAxis() > 1.01;
    if (zoomed == _zoomed) return;
    _zoomed = zoomed;
    widget.onZoomed(zoomed);
  }

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => InteractiveViewer(
      transformationController: _view,
      minScale: 1,
      maxScale: 4,
      child: widget.child);
}

class _PhotoViewer extends StatefulWidget {
  final String url;
  final String? actionLabel;
  final VoidCallback? onAction, onSave;
  const _PhotoViewer(
      {required this.url, this.actionLabel, this.onAction, this.onSave});

  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  bool _zoomed = false;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      resizeToAvoidBottomInset: false,
      body: Stack(children: [
        Positioned.fill(
          child: GestureDetector(
            onTap: () => Navigator.of(context).pop(),
            // Swipe down closes, like Instagram.
            onVerticalDragEnd: _zoomed
                ? null
                : (d) {
                    if ((d.primaryVelocity ?? 0) > 300) {
                      Navigator.of(context).pop();
                    }
                  },
            child: ZoomPhoto(
              onZoomed: (zoomed) => setState(() => _zoomed = zoomed),
              child: Center(
                child: AuthorizedImage(
                    imageUrl: widget.url,
                    width: double.infinity,
                    fit: BoxFit.contain,
                    memCacheWidth: 1440),
              ),
            ),
          ),
        ),
        Positioned(
          top: MediaQuery.paddingOf(context).top + 8,
          left: 8,
          child: IconButton(
            tooltip: tr('Хаах'),
            onPressed: () => Navigator.of(context).pop(),
            icon:
                const Icon(Icons.close_rounded, color: Colors.white, size: 28),
          ),
        ),
        if (widget.onSave != null) ViewerSaveButton(onSave: widget.onSave!),
        if (widget.actionLabel != null && widget.onAction != null)
          Positioned(
            left: 24,
            right: 24,
            bottom: MediaQuery.paddingOf(context).bottom + 24,
            child: FilledButton.tonal(
              onPressed: () {
                Navigator.of(context).pop();
                widget.onAction!();
              },
              child: Text(widget.actionLabel!),
            ),
          ),
      ]),
    );
  }
}

/// Keeps the shown photo or video on the phone. A child of the viewer's
/// [Stack], in the corner across from the cross.
class ViewerSaveButton extends StatelessWidget {
  final VoidCallback onSave;
  const ViewerSaveButton({super.key, required this.onSave});

  @override
  Widget build(BuildContext context) => Positioned(
        top: MediaQuery.paddingOf(context).top + 8,
        right: 8,
        child: IconButton(
            key: const ValueKey('viewer-save'),
            tooltip: tr('Утсанд хадгалах'),
            onPressed: onSave,
            icon: const Icon(Icons.download_rounded,
                color: Colors.white, size: 28)),
      );
}
