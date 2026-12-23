import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../map/services/location_service.dart';
import '../../map/widgets/location_picker.dart';
import '../services/chat_attachments.dart';
import '../../../core/l10n/tr.dart';

/// What can be added to a chat from its "+" button.
enum ChatAttachment { cameraPhoto, cameraVideo, gallery, file, location, poll }

/// [gallery] is for chats without a photo button of their own, [poll] for
/// groups.
Future<ChatAttachment?> showChatAttachSheet(BuildContext context,
    {bool gallery = false, bool poll = false}) {
  // showAppSheet (DS-02): root navigator; the theme draws the handle.
  return showAppSheet<ChatAttachment>(
    context: context,
    builder: (sheet) {
      Widget row(ChatAttachment what, String key, IconData icon, String title,
              [String? subtitle]) =>
          ListTile(
              key: ValueKey(key),
              leading: Icon(icon),
              title: Text(title),
              subtitle: subtitle == null ? null : Text(subtitle),
              onTap: () => Navigator.pop(sheet, what));
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            row(ChatAttachment.cameraPhoto, 'camera-photo',
                Icons.photo_camera_outlined, tr('Зураг авах')),
            row(ChatAttachment.cameraVideo, 'camera-video',
                Icons.videocam_outlined, tr('Бичлэг хийх'), tr('60 секунд хүртэл')),
            if (gallery)
              row(ChatAttachment.gallery, 'attach-gallery',
                  Icons.photo_library_outlined, tr('Зургийн сангаас')),
            if (ChatFiles.instance.available)
              row(ChatAttachment.file, 'attach-file', Icons.attach_file_rounded,
                  tr('Файл'), tr('PDF, Word, Excel, PowerPoint, текст, zip')),
            row(ChatAttachment.location, 'attach-location',
                Icons.location_on_outlined, tr('Байршил')),
            if (poll)
              row(ChatAttachment.poll, 'attach-poll', Icons.poll_outlined,
                  tr('Санал асуулга')),
            const SizedBox(height: AppSpacing.x2),
          ]),
        ),
      );
    },
  );
}

/// Asks where to send: the map opens where the person is (when they allow
/// it), offers the places around by name, and nothing is sent until they
/// press the button under it.
Future<PickedPlace?> chooseChatLocation(BuildContext context) async {
  LocationFix? here;
  try {
    here = await LocationService.current();
  } on LocationFailure catch (failure) {
    if (!context.mounted) return null;
    // The place can still be pointed at on the map.
    ScaffoldMessenger.of(context).showSnackBar(failure.refused
        // The map opens under it, with its button at the foot.
        ? permissionHint(failure.message, lift: 72)
        : SnackBar(content: Text(failure.message)));
  }
  if (!context.mounted) return null;
  return pickPlace(context,
      here: here == null ? null : LatLng(here.latitude, here.longitude),
      title: tr('Байршил илгээх'),
      hint: here == null
          ? tr('Газрын зургийг хөдөлгөж илгээх газраа улаан цэгт тааруулна уу.')
          : tr('Улаан цэг таны байгаа газар дээр байна. Доороос газрын нэрийг сонгоно уу.'),
      confirm: tr('Энэ байршлыг илгээх'));
}
