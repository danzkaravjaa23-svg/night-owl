import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:video_player/video_player.dart';

import '../services/sound_focus.dart';

/// Native дээр video_player (ExoPlayer)-оор дуу тоглуулна — web_audio_web.dart-тай
/// ижил API. Алдааг залгиж debugPrint хийнэ.
class WebAudio {
  VideoPlayerController? _ctrl;
  // stop()/play() бүрт нэмэгдэнэ — хуучирсан initialize-ийн үргэлжлэлийг таслана
  int _gen = 0;
  bool _wantPlaying = false;
  // Kept across tracks, so one started while muted is silent too.
  bool _muted = false;
  double _volume = 1.0;

  void play(String url, {bool loop = true, double volume = 1.0}) {
    stop();
    _volume = volume;
    final gen = _gen;
    final VideoPlayerController c;
    try {
      // "asset:<path>" plays a track bundled with the app (story music).
      c = url.startsWith('asset:')
          ? VideoPlayerController.asset(
              url.substring('asset:'.length),
              videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
            )
          : VideoPlayerController.networkUrl(
              Uri.parse(url),
              videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
            );
    } catch (e) {
      debugPrint('WebAudio.play($url) failed: $e');
      return;
    }
    _ctrl = c;
    _wantPlaying = true;
    SoundFocus.silenced.addListener(_applyVolume);
    unawaited(_start(c, gen, loop, volume));
  }

  double get _heardVolume =>
      _muted || SoundFocus.silenced.value ? 0 : _volume;

  void _applyVolume() {
    final c = _ctrl;
    if (c != null && c.value.isInitialized) {
      unawaited(_guard(() => c.setVolume(_heardVolume)));
    }
  }

  /// Tells the phone whether this can be heard now.
  void _tell() =>
      SoundFocus.heard(this, _ctrl != null && _wantPlaying && !_muted);

  Future<void> _start(
      VideoPlayerController c, int gen, bool loop, double volume) async {
    try {
      await c.initialize();
      if (gen != _gen) return;
      await c.setLooping(loop);
      if (gen != _gen) return;
      await c.setVolume(_heardVolume);
      if (gen != _gen || !_wantPlaying) return;
      _tell();
      await c.play();
    } catch (e) {
      debugPrint('WebAudio.play failed: $e');
      if (gen == _gen && identical(_ctrl, c)) {
        stop();
      }
    }
  }

  void pause() {
    _wantPlaying = false;
    final c = _ctrl;
    if (c != null && c.value.isInitialized) unawaited(_guard(c.pause));
    _tell();
  }

  void resume() {
    final c = _ctrl;
    if (c == null) return;
    _wantPlaying = true;
    if (!c.value.isInitialized) return;
    _tell();
    unawaited(_guard(c.play));
  }

  /// Silences or restores the sound without pausing the track.
  void setMuted(bool muted) {
    _muted = muted;
    _applyVolume();
    if (_ctrl?.value.isInitialized ?? false) _tell();
  }

  void stop() {
    _gen++;
    _wantPlaying = false;
    final c = _ctrl;
    _ctrl = null;
    SoundFocus.silenced.removeListener(_applyVolume);
    _tell();
    if (c != null) unawaited(_release(c));
  }

  void dispose() => stop();

  static Future<void> _release(VideoPlayerController c) =>
      _guard(c.dispose);

  static Future<void> _guard(Future<void> Function() op) async {
    try {
      await op();
    } catch (e) {
      debugPrint('WebAudio: $e');
    }
  }
}
