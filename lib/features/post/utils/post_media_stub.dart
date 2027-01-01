// Веб бус fallback (энэ апп веб дээр ажилладаг) — юу ч хийхгүй.
import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:video_player/video_player.dart';

/// Сонгосон медиа файл — веб дээр html.File wrap хийнэ
class PickedMediaFile {
  final Object? file;
  final String previewUrl;
  final bool isVideo;
  const PickedMediaFile(this.file, this.previewUrl, this.isVideo);

  String get name => '';
  int get size => 0;
  String get mimeType => '';
}

/// Файл сонгох диалог — cancel бол хоосон list
Future<List<PickedMediaFile>> pickPostMedia(
        {bool multiple = true, int? limit, bool imagesOnly = false}) async =>
    const [];

Future<List<PickedMediaFile>> pickPostVideo({bool multiple = false}) async =>
    const [];

Future<Uint8List> readPostPhoto(PickedMediaFile media) async => Uint8List(0);

Future<PickedMediaFile> editedPostPhoto(Uint8List jpeg) async =>
    const PickedMediaFile(null, '', false);

PickedMediaFile postMediaAt(String path) =>
    const PickedMediaFile(null, '', false);

Future<void> sweepPickedMedia(
    {List<String>? folders,
    Duration olderThan = const Duration(days: 1)}) async {}

/// Only phones have a camera the app can open.
bool get canOpenPostCamera => false;

Future<List<PickedMediaFile>> openPostCamera({required bool video}) async =>
    const [];

/// Preview object URL чөлөөлөх
void revokePreviewUrl(String url) {}

/// Зураг resize + JPEG compress — upload хийх blob буцаана
Future<Object> resizeImageForUpload(PickedMediaFile media,
        {int maxDim = 1440, num quality = 0.82}) async =>
    Object();

/// Blob хэмжээ (byte)
int blobSize(Object blob) => 0;

/// XHR streaming upload — progress callback-тай
Future<void> uploadBlobWithProgress({
  required Object blob,
  required String url,
  required String token,
  required String mime,
  void Function(double progress)? onProgress,
}) async {}

/// Preview зураг
ImageProvider previewImageProvider(PickedMediaFile m) =>
    MemoryImage(Uint8List(0));

/// Preview видео
VideoPlayerController previewVideoController(PickedMediaFile m) =>
    VideoPlayerController.networkUrl(Uri.parse(m.previewUrl));

/// What to upload for a picked video: a 720p MP4 when it could be made
/// smaller on this device, otherwise the original file.
Future<({Object blob, String ext, String mime})> preparePostVideo(
        PickedMediaFile media,
        {List<double>? filter}) async =>
    (blob: Object(), ext: 'mp4', mime: media.mimeType);

Future<Uint8List?> postThumbnailJpeg(
        PickedMediaFile media, Object blob) async =>
    null;
