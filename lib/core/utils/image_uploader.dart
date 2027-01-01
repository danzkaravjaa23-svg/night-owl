import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/supabase_service.dart';
import '../services/video_compress.dart';
import '../constants/app_constants.dart';
import 'photo_info.dart';

/// Сонгосон видео 'posts'/'stories' bucket-ийн file_size_limit-ээс (50 MB) том
class VideoTooLargeException implements Exception {
  static const maxMb = 50;
  static const maxBytes = maxMb * 1024 * 1024;
  final int limitMb;
  const VideoTooLargeException([this.limitMb = maxMb]);
  @override
  String toString() => 'VideoTooLargeException: limit $limitMb MB';
}

/// Зураг сонгох + Supabase Storage-д upload хийх (web-compatible)
class ImageUploader {
  static final _picker = ImagePicker();

  /// Gallery-с зураг сонгоод bytes буцаана
  static Future<Uint8List?> pickBytesFromGallery(
      {double maxWidth = 1080}) async {
    final xFile = await _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: AppConstants.imageQuality,
      maxWidth: maxWidth,
    );
    if (xFile == null) return null;
    return withoutCameraInfo(await xFile.readAsBytes());
  }

  /// Camera-с зураг авч bytes буцаана
  static Future<Uint8List?> pickBytesFromCamera() async {
    final xFile = await _picker.pickImage(
      source: ImageSource.camera,
      imageQuality: AppConstants.imageQuality,
      maxWidth: AppConstants.imageMaxWidth.toDouble(),
      maxHeight: 1920,
    );
    if (xFile == null) return null;
    return withoutCameraInfo(await xFile.readAsBytes());
  }

  /// Gallery-с видео сонгоод (bytes, ext) буцаана
  static Future<({Uint8List bytes, String ext})?> pickVideo() async {
    final picked = await _picker.pickVideo(source: ImageSource.gallery);
    return picked == null ? null : readVideo(picked);
  }

  /// Records up to a minute with the phone's camera. A story may be 60
  /// seconds; cameras write a little more than they are asked for.
  static Future<({Uint8List bytes, String ext})?> recordVideo() async {
    final recorded = await _picker.pickVideo(
        source: ImageSource.camera, maxDuration: const Duration(seconds: 59));
    return recorded == null ? null : readVideo(recorded);
  }

  /// One photo or video from the phone's own picker. 1920 is the long side of
  /// a 9:16 story, 1080 wide.
  static Future<({XFile file, bool isVideo})?> pickPhotoOrVideo(
      {double maxSide = 1920}) async {
    final file = await _picker.pickMedia(
        imageQuality: AppConstants.imageQuality,
        maxWidth: maxSide,
        maxHeight: maxSide);
    if (file == null) return null;
    const videos = {
      'mp4', 'mov', 'm4v', 'webm', 'mkv', 'avi', '3gp', '3gpp', '3g2', 'qt' //
    };
    final ext = file.name.split('.').last.toLowerCase();
    return (file: file, isVideo: videos.contains(ext));
  }

  /// [picked] as (bytes, ext), made smaller where the phone can.
  static Future<({Uint8List bytes, String ext})> readVideo(XFile picked) async {
    // 720p MP4 on iOS: far smaller for the uploader and every viewer.
    final compressed = await compressVideoForUpload(picked.path);
    final xFile = compressed == null ? picked : XFile(compressed);
    // 4K/8K клипийг санах ойд бүтэн уншихаас өмнө хэмжээг нь шалгана
    if (await xFile.length() > VideoTooLargeException.maxBytes) {
      throw const VideoTooLargeException();
    }
    final bytes = await xFile.readAsBytes();
    final name = xFile.name;
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : 'mp4';
    return (bytes: bytes, ext: ext);
  }

  /// Supabase Storage-д bytes upload хийж public URL буцаана
  static Future<String?> uploadBytes({
    required Uint8List bytes,
    required String bucket,
    required String path,
    String contentType = 'image/jpeg',
  }) async {
    try {
      await SupabaseService.client.storage.from(bucket).uploadBinary(
            path,
            bytes,
            fileOptions: FileOptions(contentType: contentType, upsert: false),
          );

      return SupabaseService.client.storage.from(bucket).getPublicUrl(path);
    } catch (e) {
      // Алдааг залгиж null буцаадаг гэрээ хэвээр — гэхдээ dev дээр шалтгаан
      // (RLS, буруу bucket, хэт том payload, сүлжээ) харагдана
      if (kDebugMode) debugPrint('uploadBytes [$bucket/$path] failed: $e');
      return null;
    }
  }

  /// Post зураг upload — bucket: posts
  static Future<String?> uploadPost(Uint8List bytes) async {
    final user = SupabaseService.currentUser;
    if (user == null) return null;
    final ts = DateTime.now().millisecondsSinceEpoch;
    return uploadBytes(
      bytes: bytes,
      bucket: 'posts',
      path: '${user.id}/$ts.jpg',
    );
  }

  /// Avatar upload — timestamp-тай зам: URL солигдсоноор browser/CDN/
  /// CachedNetworkImage кэш хуучин аватараа үзүүлсээр байх багаас сэргийлнэ
  static Future<String?> uploadAvatar(Uint8List bytes) async {
    final user = SupabaseService.currentUser;
    if (user == null) return null;
    final ts = DateTime.now().millisecondsSinceEpoch;
    return uploadBytes(
      bytes: bytes,
      bucket: 'avatars',
      path: '${user.id}/avatar_$ts.jpg',
    );
  }

  /// Story media upload — bucket: stories (зураг эсвэл видео)
  static Future<String?> uploadStory(
    Uint8List bytes, {
    String ext = 'jpg',
    String contentType = 'image/jpeg',
  }) async {
    final user = SupabaseService.currentUser;
    if (user == null) return null;
    final ts = DateTime.now().millisecondsSinceEpoch;
    return uploadBytes(
      bytes: bytes,
      bucket: 'stories',
      path: '${user.id}/$ts.$ext',
      contentType: contentType,
    );
  }
}
