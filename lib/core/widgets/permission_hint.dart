import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' show Geolocator;

// An iPhone asks for a permission once and Android twice; after that only the
// phone's settings for this app can change the answer. A browser has no such
// page to open.
void _openSettings() => unawaited(Geolocator.openAppSettings());

/// Says that a permission is missing, with the way to the settings.
SnackBar permissionHint(String message) => SnackBar(
      content: Text(message),
      duration: const Duration(seconds: 6),
      persist: false,
      action: kIsWeb
          ? null
          : const SnackBarAction(label: 'Тохиргоо', onPressed: _openSettings),
    );

/// The same way out under a message that stays on the page.
class PhoneSettingsButton extends StatelessWidget {
  const PhoneSettingsButton({super.key});

  @override
  Widget build(BuildContext context) => kIsWeb
      ? const SizedBox.shrink()
      : const TextButton(
          style: ButtonStyle(
              foregroundColor: WidgetStatePropertyAll(Colors.white),
              minimumSize: WidgetStatePropertyAll(Size(64, 44))),
          onPressed: _openSettings,
          child: Text('Тохиргоо нээх'));
}
