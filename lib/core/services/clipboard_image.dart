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
