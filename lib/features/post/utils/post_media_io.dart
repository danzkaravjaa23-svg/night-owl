// Native (Android/iOS) хэрэгжилт — image_picker + dart:io HttpClient.
import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/painting.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/services/video_compress.dart';
import '../../../core/utils/image_compress.dart';
import '../../../core/l10n/tr.dart';

const _videoExts = {
  'mp4', 'mov', 'm4v', 'webm', 'mkv', 'avi', '3gp', '3gpp', '3g2', 'qt' //
};

const _mimeByExt = {
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'webp': 'image/webp',
  'heic': 'image/heic',
  'heif': 'image/heic',
  'gif': 'image/gif',
  'mp4': 'video/mp4',
  'm4v': 'video/mp4',
  'mov': 'video/quicktime',
  'webm': 'video/webm',
  'qt': 'video/quicktime',
  '3gp': 'video/3gpp',
  '3gpp': 'video/3gpp',
  '3g2': 'video/3gpp2',
  'mkv': 'video/x-matroska',
  'avi': 'video/x-msvideo',
};

const _chunkSize = 64 * 1024;

String _basename(String path) => path.split(RegExp(r'[/\\]')).last;

String _ext(String path) {
  final name = _basename(path);
  final i = name.lastIndexOf('.');
  return i < 0 ? '' : name.substring(i + 1).toLowerCase();
}

/// Сонгосон медиа файл — XFile + local file path (preview)
class PickedMediaFile {
  final XFile? file;
  final String previewUrl;
  final bool isVideo;
  const PickedMediaFile(this.file, this.previewUrl, this.isVideo);

  String get _path => file?.path ?? previewUrl;

  String get name => _basename(_path);
  int get size {
    try {
      return File(_path).lengthSync();
    } catch (_) {
      return 0;
    }
  }

  String get mimeType => _mimeByExt[_ext(_path)] ?? 'application/octet-stream';
}

/// Gallery-с зураг/видео сонгох — cancel бол хоосон list.
/// [limit]: галерей хамгийн ихдээ хэдийг сонгуулах ("up to N").
/// [imagesOnly]: зөвхөн зураг (зурагтай постонд нэмэх үед).
Future<List<PickedMediaFile>> pickPostMedia(
    {bool multiple = true, int? limit, bool imagesOnly = false}) async {
  try {
    final picker = ImagePicker();
    // image_picker multi-select needs limit >= 2; one free slot = one pick.
    final many = multiple && (limit == null || limit >= 2);
    final List<XFile> files;
    if (many) {
      files = imagesOnly
          ? await picker.pickMultiImage(
              maxWidth: 1440, maxHeight: 1440, imageQuality: 82, limit: limit)
          : await picker.pickMultipleMedia(
              maxWidth: 1440, maxHeight: 1440, imageQuality: 82, limit: limit);
    } else {
      final f = imagesOnly
          ? await picker.pickImage(
              source: ImageSource.gallery,
              maxWidth: 1440,
              maxHeight: 1440,
              imageQuality: 82)
          : await picker.pickMedia(
              maxWidth: 1440, maxHeight: 1440, imageQuality: 82);
      files = f == null ? const <XFile>[] : <XFile>[f];
    }
    return [
      for (final f in files)
        PickedMediaFile(f, f.path, _videoExts.contains(_ext(f.path))),
    ];
  } catch (e) {
    debugPrint('pickPostMedia failed: $e');
    throw Exception(tr('Медиа сонгож чадсангүй. Дахин оролдоно уу.'));
  }
}

/// Reels use the gallery's single-video picker rather than mixed media.
Future<List<PickedMediaFile>> pickPostVideo({bool multiple = false}) async {
  final file = await ImagePicker().pickVideo(source: ImageSource.gallery);
  return file == null ? const [] : [PickedMediaFile(file, file.path, true)];
}

/// The bytes of a chosen photo, to edit it.
Future<Uint8List> readPostPhoto(PickedMediaFile media) =>
    File(media.previewUrl).readAsBytes();

/// [jpeg] as a photo of the post, in place of the one it was made from.
Future<PickedMediaFile> editedPostPhoto(Uint8List jpeg) async {
  final path = '${Directory.systemTemp.path}/night_owl_edit_'
      '${DateTime.now().microsecondsSinceEpoch}.jpg';
  await File(path).writeAsBytes(jpeg, flush: true);
  return PickedMediaFile(XFile(path), path, false);
}

/// The file at [path] again, which was chosen before Android closed the app.
PickedMediaFile postMediaAt(String path) =>
    PickedMediaFile(XFile(path), path, _videoExts.contains(_ext(path)));

/// What the pickers and cameras leave on an Android phone for good, by name:
/// the copy of each chosen file (a folder named by a UUID), what the phone's
/// camera took (a file named so), photos made smaller, the shots of a story
/// camera that was left, and the photos edited for a post.
final _leftBehind = RegExp(r'^([0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}'
    r'|scaled_|night_owl_edit_|REC.*\.mp4$|CAP.*\.jpg$)');

/// Deletes what of it is older than a day; a film that was too long for a
/// story can be 2 GB. Android does it only once the phone is nearly full.
/// Tests give their own [folders] and age.
Future<void> sweepPickedMedia(
    {List<String>? folders,
    Duration olderThan = const Duration(days: 1)}) async {
  if (folders == null && !Platform.isAndroid) return;
  final before = DateTime.now().subtract(olderThan);
  try {
    // Dart writes the edited photos in another folder than the pickers.
    for (final folder in folders ??
        [(await getTemporaryDirectory()).path, Directory.systemTemp.path]) {
      for (final entry in await Directory(folder).list().toList()) {
        if (!_leftBehind.hasMatch(_basename(entry.path))) continue;
        try {
          if ((await entry.stat()).modified.isBefore(before)) {
            await entry.delete(recursive: true);
          }
        } catch (_) {
          // It stays; the others go all the same.
        }
      }
    }
  } catch (error) {
    debugPrint('sweepPickedMedia failed: $error');
  }
}

/// Whether this phone can take a photo or a video for a post.
bool get canOpenPostCamera => Platform.isIOS || Platform.isAndroid;

/// The longest video the camera records for a post or a reel.
const postCameraLength = Duration(seconds: 60);

/// Opens the phone's camera for one photo or one video; empty when the
/// person backs out.
Future<List<PickedMediaFile>> openPostCamera({required bool video}) async {
  final picker = ImagePicker();
  final file = video
      ? await picker.pickVideo(
          source: ImageSource.camera, maxDuration: postCameraLength)
      : await picker.pickImage(
          source: ImageSource.camera,
          maxWidth: 1440,
          maxHeight: 1440,
          imageQuality: 82);
  return file == null ? const [] : [PickedMediaFile(file, file.path, video)];
}

void revokePreviewUrl(String url) {
  // image_picker scaled_* файлыг ижил замд дахин бичдэг тул cache-ээс хасна
  try {
    PaintingBinding.instance.imageCache.evict(FileImage(File(url)));
  } catch (_) {}
}

/// The uploaded bytes must match the advertised JPEG content type/extension.
Future<Object> resizeImageForUpload(PickedMediaFile media,
    {int maxDim = 1440, num quality = 0.82}) async {
  final path = media.file?.path ?? media.previewUrl;
  final bytes = await File(path).readAsBytes();
  return compressToJpeg(bytes, maxDim: maxDim, quality: quality.toDouble());
}

/// Blob хэмжээ (byte)
int blobSize(Object blob) {
  try {
    if (blob is List<int>) return blob.length;
    if (blob is File) return blob.lengthSync();
    if (blob is XFile) return File(blob.path).lengthSync();
  } catch (_) {}
  return 0;
}

Stream<List<int>> _chunks(List<int> bytes) async* {
  for (var off = 0; off < bytes.length; off += _chunkSize) {
    final end =
        off + _chunkSize < bytes.length ? off + _chunkSize : bytes.length;
    yield bytes is Uint8List
        ? Uint8List.sublistView(bytes, off, end)
        : bytes.sublist(off, end);
  }
}

/// Streaming upload (веб XHR-тэй ижил POST + header) — progress callback-тай
Future<void> uploadBlobWithProgress({
  required Object blob,
  required String url,
  required String token,
  required String mime,
  void Function(double progress)? onProgress,
}) async {
  final List<int>? bytes = blob is List<int> ? blob : null;
  final String? path = blob is File
      ? blob.path
      : blob is XFile
          ? blob.path
          : null;
  if (bytes == null && path == null) {
    throw Exception(tr('Файл уншиж чадсангүй'));
  }

  var total = bytes?.length ?? 0;
  if (bytes == null) {
    try {
      total = await File(path!).length();
    } catch (_) {
      throw Exception(tr('Файл уншиж чадсангүй'));
    }
  }

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  // The same time by size as a story (content_publication.dart).
  final deadline = Timer(Duration(seconds: 120 + total ~/ 64000),
      () => client.close(force: true));
  var status = 0;
  var body = '';
  try {
    final req = await client.postUrl(Uri.parse(url));
    req.headers
      ..set(HttpHeaders.authorizationHeader, 'Bearer $token')
      ..set('apikey', AppConstants.supabaseAnonKey)
      ..set(HttpHeaders.contentTypeHeader, mime)
      ..set('x-upsert', 'true')
      // Object names never repeat, so caches may keep them for a year.
      ..set(HttpHeaders.cacheControlHeader, 'max-age=31536000');
    req.contentLength = total;

    final source = bytes != null ? _chunks(bytes) : File(path!).openRead();
    var sent = 0;
    var reported = 0.0;
    await for (final chunk in source) {
      req.add(chunk);
      await req.flush();
      sent += chunk.length;
      final p = total > 0 ? sent / total : 1.0;
      if (onProgress != null && (p - reported >= 0.005 || sent >= total)) {
        reported = p;
        onProgress(p);
      }
    }

    final res = await req.close();
    status = res.statusCode;
    body = await res.transform(const Utf8Decoder(allowMalformed: true)).join();
  } on FileSystemException {
    throw Exception(tr('Файл уншиж чадсангүй'));
  } catch (e) {
    debugPrint('uploadBlobWithProgress failed: $e');
    throw Exception(tr('Сүлжээний алдаа — интернэт холболтоо шалгана уу'));
  } finally {
    deadline.cancel();
    client.close(force: true);
  }

  if (status >= 200 && status < 300) return;
  // Supabase storage хэмжээ хэтрэхэд 400 + body.statusCode "413" буцааж болно
  if (status == 413 || body.contains('"413"')) {
    throw Exception(tr('Файл хэтэрхий том байна — сервер хүлээж авсангүй'));
  }
  var detail = body;
  try {
    final j = jsonDecode(body);
    if (j is Map && j['message'] is String) detail = j['message'] as String;
  } catch (_) {}
  if (detail.length > 200) detail = detail.substring(0, 200);
  throw Exception(
      tr('Илгээхэд алдаа гарлаа ({0}){1}', [status, detail.isEmpty ? '' : ': $detail']));
}

/// Preview зураг — local файлаас
ImageProvider previewImageProvider(PickedMediaFile m) =>
    FileImage(File(m.previewUrl));

/// Preview видео — local файлаас
VideoPlayerController previewVideoController(PickedMediaFile m) =>
    VideoPlayerController.file(File(m.previewUrl));

/// What to upload for a picked video: a 720p MP4 when it could be made
/// smaller on this device, otherwise the original file. With a colour
/// [filter] it is always the new file, or an error.
Future<({Object blob, String ext, String mime})> preparePostVideo(
    PickedMediaFile media,
    {List<double>? filter}) async {
  final original = media.file ?? XFile(media.previewUrl);
  if (filter != null) {
    final path = await filterVideoForUpload(original.path, filter);
    return (blob: File(path), ext: 'mp4', mime: 'video/mp4');
  }
  final compressed = await compressVideoForUpload(original.path);
  if (compressed == null) {
    return (blob: original, ext: _ext(original.path), mime: media.mimeType);
  }
  return (blob: File(compressed), ext: 'mp4', mime: 'video/mp4');
}

/// A small JPEG (about 480px) for profile/search grids, made from the
/// prepared upload. Null when none can be made; the grid then falls back to
/// the full picture, so a failure here never blocks the post.
Future<Uint8List?> postThumbnailJpeg(PickedMediaFile media, Object blob) async {
  try {
    if (media.isVideo) {
      final path = blob is File
          ? blob.path
          : blob is XFile
              ? blob.path
              : media.file?.path ?? media.previewUrl;
      return await videoPosterJpeg(path);
    }
    if (blob is Uint8List) {
      return await compressToJpeg(blob, maxDim: 480, quality: 0.72);
    }
  } catch (error) {
    debugPrint('postThumbnailJpeg failed: $error');
  }
  return null;
}
