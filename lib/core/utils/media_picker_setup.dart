import 'package:flutter/services.dart';
import 'package:image_picker_android/image_picker_android.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

/// Makes gallery picks on Android (post, story, reel, avatar, cover) open the
/// system photo picker: a grid of the phone's photos and videos with albums,
/// and no storage permission needed. Without this, image_picker opens the
/// document browser (ACTION_GET_CONTENT), which looks like a file manager.
/// Other platforms are unchanged. Call once at startup.
void useSystemPhotoPicker() {
  if (ImagePickerPlatform.instance is ImagePickerAndroid) {
    ImagePickerPlatform.instance = SharpImagePicker()
      ..useAndroidPhotoPicker = true;
  }
}

/// Android's picker, but the photos are made smaller by PictureChannel.kt: the
/// plugin skips pixels, which leaves hair and letters jagged, and opens every
/// photo at its full size. Whoever picks a photo asks as before, with
/// maxWidth, maxHeight and imageQuality.
class SharpImagePicker extends ImagePickerAndroid {
  static const channel = MethodChannel('night_owl/picture');

  Future<XFile> _smaller(XFile picked, ImageOptions wanted) async {
    if (wanted.maxWidth == null &&
        wanted.maxHeight == null &&
        wanted.imageQuality == null) {
      return picked;
    }
    try {
      final path = await channel.invokeMethod<String>('smaller', {
        'path': picked.path,
        'maxWidth': wanted.maxWidth,
        'maxHeight': wanted.maxHeight,
        'quality': wanted.imageQuality,
      });
      if (path != null) return XFile(path);
    } catch (_) {
      // Below, as if the phone could not read it.
    }
    return picked; // a video, or a kind of picture only the app itself knows
  }

  Future<List<XFile>> _all(List<XFile> picked, ImageOptions wanted) async =>
      [for (final file in picked) await _smaller(file, wanted)];

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    final picked = await super.getImageFromSource(
        source: source,
        options: ImagePickerOptions(
            preferredCameraDevice: options.preferredCameraDevice,
            requestFullMetadata: options.requestFullMetadata));
    return picked == null ? null : _smaller(picked, options);
  }

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async =>
      _all(
          await super.getMultiImageWithOptions(
              options: MultiImagePickerOptions(limit: options.limit)),
          options.imageOptions);

  @override
  Future<List<XFile>> getMedia({required MediaOptions options}) async => _all(
      await super.getMedia(
          options: MediaOptions(
              allowMultiple: options.allowMultiple, limit: options.limit)),
      options.imageOptions);

  /// What was lost was asked for without a size (above), so it gets one here.
  @override
  Future<LostDataResponse> getLostData() async {
    final lost = await super.getLostData();
    final files = lost.files;
    if (files == null) return lost;
    final smaller = await _all(files,
        const ImageOptions(maxWidth: 1920, maxHeight: 1920, imageQuality: 90));
    return LostDataResponse(
        file: smaller.lastOrNull,
        files: smaller,
        exception: lost.exception,
        type: lost.type);
  }
}
