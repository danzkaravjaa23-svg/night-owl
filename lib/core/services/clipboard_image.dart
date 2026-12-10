import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Reads a copied picture from the system clipboard (iOS). Flutter's own
/// Clipboard API only handles text, so a small native channel does this.
class ClipboardImage {
  static const _channel = MethodChannel('night_owl/clipboard');

  static Future<bool> hasImage() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return false;
    try {
      return await _channel.invokeMethod<bool>('hasImage') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// The pasteboard's change count while it holds a picture, else null.
  /// Asking does not read the picture, so iOS shows no paste prompt; the
  /// count tells a newly copied picture from one already offered.
  static Future<int?> pendingImage() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return null;
    try {
      return await _channel.invokeMethod<int>('pending');
    } catch (_) {
      return null;
    }
  }

  /// JPEG bytes of the copied picture, or null.
  static Future<Uint8List?> read() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.iOS) return null;
    try {
      return await _channel.invokeMethod<Uint8List>('image');
    } catch (_) {
      return null;
    }
  }
}
