import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('night_owl/video');

/// Whether [compressVideoForUpload] can make a video smaller here, so one
/// over the upload limit may still fit.
bool get canCompressVideo =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

/// Re-encodes a picked video to 720p MP4 on iOS before it is uploaded.
///
/// Returns the path of the smaller file, or null to upload the original
/// (other platforms, an export failure, or no size gain). Every viewer
/// downloads what is uploaded, so this is the largest bandwidth saving.
Future<String?> compressVideoForUpload(String path) async {
  if (!canCompressVideo) return null;
  try {
    return await _channel.invokeMethod<String>(
        'compress', {'path': path}).timeout(const Duration(minutes: 3));
  } catch (error) {
    debugPrint('compressVideoForUpload failed: $error');
    return null;
  }
}

/// A small JPEG of an early frame of the video at [path] (iOS), used as the
/// grid thumbnail. Null when the platform or the file cannot provide one.
Future<Uint8List?> videoPosterJpeg(String path) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return null;
  try {
    return await _channel.invokeMethod<Uint8List>(
        'poster', {'path': path}).timeout(const Duration(seconds: 20));
  } catch (error) {
    debugPrint('videoPosterJpeg failed: $error');
    return null;
  }
}
