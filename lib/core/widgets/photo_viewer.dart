import 'package:flutter/material.dart';

import 'authorized_media.dart';
import '../l10n/tr.dart';

/// Full-screen photo with pinch-zoom; an optional action under it
/// (for example "Профайл харах").
Future<void> showPhotoViewer(BuildContext context, String url,
        {String? actionLabel, VoidCallback? onAction}) =>
    Navigator.of(context, rootNavigator: true).push(PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.black,
      pageBuilder: (_, __, ___) =>
          _PhotoViewer(url: url, actionLabel: actionLabel, onAction: onAction),
      transitionsBuilder: (_, a, __, child) =>
          FadeTransition(opacity: a, child: child),
    ));

class _PhotoViewer extends StatelessWidget {
  final String url;
  final String? actionLabel;
  final VoidCallback? onAction;
  const _PhotoViewer({required this.url, this.actionLabel, this.onAction});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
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
