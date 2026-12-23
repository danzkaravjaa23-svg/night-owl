import 'dart:typed_data';

import 'package:image/image.dart' show ExifData, decodeJpgExif, injectJpgExif;

/// A JPEG without what the phone wrote into it: where and when it was taken and
/// with which phone. Only the way up and the colour profile stay, the picture
/// is not touched. Other formats come back as they are.
Uint8List withoutCameraInfo(Uint8List photo) {
  if (photo.length < 4 || photo[0] != 0xFF || photo[1] != 0xD8) return photo;
  final kept = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
  var at = 2;
  // The blocks before the picture itself (0xDA). APP1 to APP15 hold EXIF, XMP
  // and the maker's notes; of these only "ICC_PROFILE" and "Adobe" are colours.
  while (at + 5 <= photo.length && photo[at] == 0xFF && photo[at + 1] != 0xDA) {
    final kind = photo[at + 1];
    if (kind == 0xFF) {
      at++;
      continue;
    }
    final end = at + 2 + (photo[at + 2] << 8 | photo[at + 3]);
    if (end > photo.length) break;
    final info = kind > 0xE0 && kind <= 0xEF;
    final colours = kind == 0xEE || (kind == 0xE2 && photo[at + 4] == 0x49);
    if (!info || colours) kept.add(Uint8List.sublistView(photo, at, end));
    at = end;
  }
  kept.add(Uint8List.sublistView(photo, at));
  final clean = kept.takeBytes();
  int? way;
  try {
    way = decodeJpgExif(photo)?.imageIfd.orientation;
  } catch (_) {
    // Broken information: it is gone now either way.
  }
  if (way == null || way == 1) return clean;
  return injectJpgExif(clean, ExifData()..imageIfd.orientation = way) ?? clean;
}
