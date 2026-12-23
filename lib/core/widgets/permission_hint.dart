import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' show Geolocator;
import '../l10n/tr.dart';

// An iPhone asks for a permission once and Android twice; after that only the
// phone's settings for this app can change the answer. A browser has no such
// page to open.
void _openSettings() => unawaited(Geolocator.openAppSettings());

/// Says that a permission is missing, with the way to the settings. [lift]
/// raises it above a button that stands at the foot of the page.
SnackBar permissionHint(String message, {double lift = 0}) => SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      margin: EdgeInsets.fromLTRB(20, 0, 20, 20 + lift),
      duration: const Duration(seconds: 6),
      persist: false,
      action: kIsWeb
          ? null
          : SnackBarAction(label: tr('Тохиргоо'), onPressed: _openSettings),
    );

/// The same way out under a message that stays on the page. White for the
/// black pages of the camera; null takes the colour of the theme.
class PhoneSettingsButton extends StatelessWidget {
  final Color? color;
  const PhoneSettingsButton({super.key, this.color = Colors.white});

  @override
  Widget build(BuildContext context) => kIsWeb
      ? const SizedBox.shrink()
      : TextButton(
          style: TextButton.styleFrom(
              foregroundColor: color, minimumSize: const Size(64, 44)),
          onPressed: _openSettings,
          child: Text(tr('Тохиргоо нээх')));
}
