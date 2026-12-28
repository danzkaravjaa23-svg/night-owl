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

class _PhotoViewer extends StatelessWidget {
  final String url;
  final String? actionLabel;
  final VoidCallback? onAction, onSave;
  const _PhotoViewer(
      {required this.url, this.actionLabel, this.onAction, this.onSave});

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
            onVerticalDragEnd: (d) {
              if ((d.primaryVelocity ?? 0) > 300) Navigator.of(context).pop();
            },
            child: InteractiveViewer(
              minScale: 1,
              maxScale: 4,
              child: Center(
                child: AuthorizedImage(
                    imageUrl: url,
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
        if (onSave != null) ViewerSaveButton(onSave: onSave!),
        if (actionLabel != null && onAction != null)
          Positioned(
            left: 24,
            right: 24,
            bottom: MediaQuery.paddingOf(context).bottom + 24,
            child: FilledButton.tonal(
              onPressed: () {
                Navigator.of(context).pop();
                onAction!();
              },
              child: Text(actionLabel!),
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
