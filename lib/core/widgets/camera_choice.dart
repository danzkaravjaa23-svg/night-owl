import 'package:flutter/material.dart';

import 'app_sheet.dart';
import '../l10n/tr.dart';

/// Asks whether the camera should take a photo or record a video. True for a
/// video, false for a photo, null when the person backs out.
Future<bool?> chooseCameraMode(BuildContext context) => showAppSheet<bool>(
      context: context,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              key: const ValueKey('camera-photo'),
              leading: const Icon(Icons.photo_camera_outlined),
              title: Text(tr('Зураг авах')),
              onTap: () => Navigator.pop(sheet, false)),
          ListTile(
              key: const ValueKey('camera-video'),
              leading: const Icon(Icons.videocam_outlined),
              title: Text(tr('Бичлэг хийх')),
              subtitle: Text(tr('60 секунд хүртэл')),
              onTap: () => Navigator.pop(sheet, true)),
        ]),
      ),
    );
