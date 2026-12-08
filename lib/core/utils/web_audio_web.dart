// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:html' as html;

/// Веб дээр HTML5 <audio> элементээр дуу тоглуулна — plugin шаардахгүй тул
/// MissingPluginException гарахгүй, autoplay бодлогод нийцнэ.
class WebAudio {
  html.AudioElement? _el;
  // Kept across tracks, so one started while muted is silent too.
  bool _muted = false;

  void play(String url, {bool loop = true, double volume = 1.0}) {
    stop();
    // Flutter web serves bundled asset "<path>" at "assets/<path>".
    final src = url.startsWith('asset:')
        ? 'assets/${url.substring('asset:'.length)}'
        : url;
    final el = html.AudioElement()
      ..src = src
      ..loop = loop
      ..volume = volume
      ..muted = _muted
      ..autoplay = true
      ..setAttribute('playsinline', '')
      ..setAttribute('preload', 'auto');
    _el = el;
    // play() нь Promise буцаадаг — autoplay блоклосон бол алдаа залгина
    try {
      el.play().catchError((_) {});
    } catch (_) {}
  }

  void pause() {
    try { _el?.pause(); } catch (_) {}
  }

  void resume() {
    try { _el?.play().catchError((_) {}); } catch (_) {}
  }

  /// Silences or restores the sound without pausing the track.
  void setMuted(bool muted) {
    _muted = muted;
    try {
      _el?.muted = muted;
    } catch (_) {}
  }

  void stop() {
    try {
      _el?.pause();
      _el?.src = '';
    } catch (_) {}
    _el = null;
  }

  void dispose() => stop();
}
