import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// Browser нь Web Share API (navigator.share + canShare) дэмждэг эсэх.
/// Дэмжихгүй бол (жишээ нь desktop Firefox) share_plus mailto: нээдэг —
/// тиймээс false үед холбоосыг шууд clipboard руу хуулна.
/// The browser's user agent, or '' when it cannot be read.
String webUserAgent() {
  try {
    final nav = globalContext['navigator'] as JSObject?;
    final agent = nav?['userAgent'] as JSString?;
    return agent?.toDart ?? '';
  } catch (_) {
    return '';
  }
}

bool webShareSupported() {
  try {
    final nav = globalContext['navigator'] as JSObject?;
    return nav != null && nav.has('share') && nav.has('canShare');
  } catch (_) {
    return false;
  }
}
