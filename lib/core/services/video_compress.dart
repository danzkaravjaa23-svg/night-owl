import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../utils/phone_app.dart';

/// NightOwlVideo in ios/Runner/AppDelegate.swift, VideoChannel.kt on Android.
const _channel = MethodChannel('night_owl/video');

/// Whether [compressVideoForUpload] can make a video smaller here, so one
/// over the upload limit may still fit.
bool get canCompressVideo => isPhoneApp;

/// Re-encodes a picked video to 720p MP4 on the phone before it is uploaded.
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

/// Whether a colour filter can be put on a video here.
bool get canFilterVideo => canCompressVideo;

/// Puts the 4x5 colour [matrix] of a photo filter on the video at [path] and
/// makes it smaller on the way. Returns the new file. Throws when that fails:
/// the original would not look like what the person chose.
Future<String> filterVideoForUpload(String path, List<double> matrix) async {
  final filtered = await _channel.invokeMethod<String>('compress', {
    'path': path,
    'matrix': matrix,
  }).timeout(const Duration(minutes: 5));
  if (filtered == null) throw StateError('The filter was not applied');
  return filtered;
}

/// A small JPEG of an early frame of the video at [path], used as the grid
/// thumbnail. [path] may also be an https address; only the part of the video
/// that holds the frame is fetched. Null when the platform or the file cannot
/// provide one.
Future<Uint8List?> videoPosterJpeg(String path) async {
  if (!isPhoneApp) return null;
  try {
    return await _channel.invokeMethod<Uint8List>(
        'poster', {'path': path}).timeout(const Duration(seconds: 20));
  } catch (error) {
    debugPrint('videoPosterJpeg failed: $error');
    return null;
  }
}
