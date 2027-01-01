// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
// Веб хэрэгжилт — dart:html энд л амьдарна (conditional import загвар).
import 'dart:typed_data';
import 'dart:async';
import 'dart:html' as html;

import 'package:flutter/painting.dart';
import 'package:video_player/video_player.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/l10n/tr.dart';

/// Сонгосон медиа файл — html.File + preview object URL
class PickedMediaFile {
  final html.File file;
  final String previewUrl;
  final bool isVideo;
  const PickedMediaFile(this.file, this.previewUrl, this.isVideo);

  String get name => file.name;
  int get size => file.size;
  String get mimeType => file.type;
}

/// Файл сонгох диалог. Cancel хийвэл хоосон list буцаана —
/// window focus + delay guard тул dangling await үлдэхгүй.
/// Браузерын сонгогч тоог хязгаарлаж чаддаггүй; [limit]-ээс илүүг composer
/// хасна. [imagesOnly] бол зөвхөн зураг.
Future<List<PickedMediaFile>> pickPostMedia(
    {bool multiple = true, int? limit, bool imagesOnly = false}) async {
  return _pickMedia(
    accept: imagesOnly ? 'image/*' : 'image/*,video/*',
    multiple: multiple && (limit == null || limit >= 2),
  );
}

Future<List<PickedMediaFile>> pickPostVideo({bool multiple = false}) async {
  return _pickMedia(accept: 'video/*', multiple: false);
}

Future<List<PickedMediaFile>> _pickMedia({
  required String accept,
  required bool multiple,
}) async {
  final input = html.FileUploadInputElement()
    ..accept = accept
    ..multiple = multiple;

  final c = Completer<List<PickedMediaFile>>();

  input.onChange.first.then((_) {
    if (c.isCompleted) return;
    final files = input.files ?? const <html.File>[];
    c.complete([
      for (final f in files)
        PickedMediaFile(
            f, html.Url.createObjectUrl(f), f.type.startsWith('video/')),
    ]);
  });

  // Cancel guard: диалог хаагдаж focus эргэж ирснээс хойш 1.2с дотор
  // onChange ирээгүй бол цуцалсан гэж үзнэ
  final focusSub = html.window.onFocus.listen((_) {
    Future.delayed(const Duration(milliseconds: 1200), () {
      if (!c.isCompleted) c.complete(const []);
    });
  });

  input.click();
  final result = await c.future;
  await focusSub.cancel();
  return result;
}

/// The bytes of a chosen photo, to edit it.
Future<Uint8List> readPostPhoto(PickedMediaFile media) async {
  final reader = html.FileReader()..readAsArrayBuffer(media.file);
  await reader.onLoadEnd.first;
  final bytes = reader.result;
  if (bytes is! Uint8List) throw StateError('The photo could not be read');
  return bytes;
}

/// [jpeg] as a photo of the post, in place of the one it was made from.
Future<PickedMediaFile> editedPostPhoto(Uint8List jpeg) async {
  final file = html.File([jpeg], 'night_owl_edit.jpg', {'type': 'image/jpeg'});
  return PickedMediaFile(file, html.Url.createObjectUrl(file), false);
}

/// Only Android closes the app behind its picker.
PickedMediaFile postMediaAt(String path) => throw UnsupportedError(path);

Future<void> sweepPickedMedia(
    {List<String>? folders,
    Duration olderThan = const Duration(days: 1)}) async {}

/// Only phones have a camera the app can open.
bool get canOpenPostCamera => false;

Future<List<PickedMediaFile>> openPostCamera({required bool video}) async =>
    const [];

/// Preview object URL чөлөөлөх
void revokePreviewUrl(String url) => html.Url.revokeObjectUrl(url);

/// Зураг resize + JPEG compress (canvas).
/// 500к scale — түүхий 5–20MB зургийг ~1440px / JPEG q0.82 болгож
/// багасгана (ихэвчлэн 200–600KB). Decode алдаа/гацвал (эвдэрсэн файл,
/// HEIC support-гүй browser) алдаа өгнө; JPEG нэрээр эх файлыг илгээхгүй.
Future<Object> resizeImageForUpload(PickedMediaFile media,
    {int maxDim = 1440, num quality = 0.82}) async {
  final file = media.file;
  final objUrl = html.Url.createObjectUrl(file);
  try {
    final img = html.ImageElement(src: objUrl);
    // onLoad + onError уралдаан + timeout — мөнхөд гацахгүй
    await Future.any([
      img.onLoad.first,
      img.onError.first.then((_) => throw Exception(tr('Зураг уншиж чадсангүй'))),
    ]).timeout(const Duration(seconds: 15));

    final w = img.naturalWidth;
    final h = img.naturalHeight;
    if (w == 0 || h == 0) throw Exception(tr('Зураг уншиж чадсангүй'));

    final longest = w > h ? w : h;
    final scale = longest > maxDim ? maxDim / longest : 1.0;
    final tw = (w * scale).round();
    final th = (h * scale).round();

    final canvas = html.CanvasElement(width: tw, height: th);
    final ctx = canvas.context2D;
    ctx.drawImageScaled(img, 0, 0, tw.toDouble(), th.toDouble());

    final blob = await canvas.toBlob('image/jpeg', quality);
    if (blob.size == 0 || blob.type != 'image/jpeg') {
      throw Exception(tr('Зургийг JPEG болгож чадсангүй'));
    }
    return blob;
  } finally {
    html.Url.revokeObjectUrl(objUrl);
  }
}

/// Blob хэмжээ (byte)
int blobSize(Object blob) => blob is html.Blob ? blob.size : 0;

/// XHR streaming upload — progress callback-тай
Future<void> uploadBlobWithProgress({
  required Object blob,
  required String url,
  required String token,
  required String mime,
  void Function(double progress)? onProgress,
}) async {
  final completer = Completer<void>();
  final xhr = html.HttpRequest()
    ..open('POST', url)
    // 120 s and the same time by size as a story (content_publication.dart).
    ..timeout = 120000 + blobSize(blob) ~/ 64
    ..setRequestHeader('Authorization', 'Bearer $token')
    ..setRequestHeader('apikey', AppConstants.supabaseAnonKey)
    ..setRequestHeader('Content-Type', mime)
    ..setRequestHeader('x-upsert', 'true')
    ..setRequestHeader('cache-control', 'max-age=31536000');

  xhr.upload.onProgress.listen((e) {
    if (e.lengthComputable && onProgress != null) {
      onProgress((e.loaded ?? 0) / (e.total ?? 1));
    }
  });
  xhr.onLoad.listen((_) {
    if (completer.isCompleted) return;
    final s = xhr.status ?? 0;
    if (s >= 200 && s < 300) {
      completer.complete();
    } else if (s == 413) {
      completer
          .completeError(tr('Файл хэтэрхий том байна — сервер хүлээж авсангүй'));
    } else {
      completer.completeError(tr('Илгээхэд алдаа гарлаа ({0})', [s]));
    }
  });
  void fail(String message) {
    if (!completer.isCompleted) completer.completeError(message);
  }

  xhr.onError
      .listen((_) => fail(tr('Сүлжээний алдаа — интернэт холболтоо шалгана уу')));
  xhr.onTimeout.listen((_) =>
      fail(tr('Илгээх хугацаа дууслаа. Холболтоо шалгаад дахин оролдоно уу.')));
  xhr.onAbort.listen((_) => fail(tr('Медиа илгээх үйлдэл цуцлагдлаа.')));
  xhr.send(blob as html.Blob);
  await completer.future;
}

/// Preview зураг — object URL
ImageProvider previewImageProvider(PickedMediaFile m) =>
    NetworkImage(m.previewUrl);

/// Preview видео — object URL
VideoPlayerController previewVideoController(PickedMediaFile m) =>
    VideoPlayerController.networkUrl(Uri.parse(m.previewUrl));

/// What to upload for a picked video: a 720p MP4 when it could be made
/// smaller on this device, otherwise the original file.
Future<({Object blob, String ext, String mime})> preparePostVideo(
        PickedMediaFile media,
        {List<double>? filter}) async =>
    (
      blob: media.file as Object,
      ext: media.name.split('.').last.toLowerCase(),
      mime: media.mimeType
    );

/// Web uploads keep the full picture in grids.
Future<Uint8List?> postThumbnailJpeg(
        PickedMediaFile media, Object blob) async =>
    null;
