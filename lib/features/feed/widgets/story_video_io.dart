import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import '../../../core/services/media_access.dart';
import '../../../core/services/screen_awake.dart';
import '../../../core/services/sound_focus.dart';
import '../../../core/widgets/video_view_io.dart'
    show seenThrough, videoFileCache, videoFileKeep;
import 'story_video_status.dart';

const _kTmpPrefix = 'nightowl_story_';
int _tmpCounter = 0;
bool _tmpSwept = false;

void _quiet(Future<void> f) {
  f.then<void>((_) {}, onError: (Object _) {});
}

String _tmpDirPath() {
  final p = Directory.systemTemp.path;
  return p.endsWith(Platform.pathSeparator) ? p.substring(0, p.length - 1) : p;
}

String _extFor(String mime) =>
    switch (mime.split(';').first.trim().toLowerCase()) {
      'video/quicktime' => '.mov',
      'video/webm' => '.webm',
      'video/x-matroska' => '.mkv',
      _ => '.mp4',
    };

bool _isOurTmp(String path) =>
    !path.contains('..') &&
    path.startsWith('${_tmpDirPath()}${Platform.pathSeparator}$_kTmpPrefix');

// Апп хаагдаж revoke хийгдээгүй үлдсэн түр файлуудыг нэг удаа цэвэрлэнэ
void _sweepStaleTmp(Directory dir) {
  if (_tmpSwept) return;
  _tmpSwept = true;
  try {
    final cutoff = DateTime.now().subtract(const Duration(days: 1));
    for (final e in dir.listSync(followLinks: false)) {
      if (e is File &&
          e.path.split(Platform.pathSeparator).last.startsWith(_kTmpPrefix) &&
          e.lastModifiedSync().isBefore(cutoff)) {
        e.deleteSync();
      }
    }
  } catch (_) {}
}

String _newTmpPath(String mime) {
  final dir = Directory(_tmpDirPath());
  if (!dir.existsSync()) dir.createSync(recursive: true);
  _sweepStaleTmp(dir);
  return '${dir.path}${Platform.pathSeparator}$_kTmpPrefix'
      '${_tmpCounter++}_${DateTime.now().microsecondsSinceEpoch}${_extFor(mime)}';
}

/// Bytes-ийг түр файлд бичиж замыг нь буцаана (веб blob URL-ын оронд)
String? createBlobUrl(Uint8List bytes, String mime) {
  try {
    final path = _newTmpPath(mime);
    File(path).writeAsBytesSync(bytes, flush: true);
    return path;
  } catch (_) {
    return null;
  }
}

/// createBlobUrl-ын түр файлыг устгана
void revokeBlobUrl(String url) {
  try {
    if (!_isOurTmp(url)) return;
    final f = File(url);
    if (f.existsSync()) f.deleteSync();
  } catch (_) {}
}

/// Видеоны үргэлжлэх хугацааг (сек) player-ээр хэмжинэ
Future<double?> videoDurationOf(Uint8List bytes, String mime) async {
  String? path;
  try {
    path = _newTmpPath(mime);
    await File(path).writeAsBytes(bytes, flush: true);
    return await videoFileDuration(path);
  } catch (_) {
    return null;
  } finally {
    if (path != null) revokeBlobUrl(path);
  }
}

/// The length in seconds of the video file at [path], or null when the phone
/// cannot tell.
Future<double?> videoFileDuration(String path) async {
  final c = VideoPlayerController.file(File(path),
      videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true));
  try {
    await c.initialize().timeout(const Duration(seconds: 8));
    final d = c.value.duration;
    return d > Duration.zero
        ? d.inMicroseconds / Duration.microsecondsPerSecond
        : null;
  } catch (_) {
    return null;
  } finally {
    _quiet(c.dispose());
  }
}

/// Story/Reel видео — веб хувилбартай ижил семантиктай native (video_player) хувилбар.
class StoryVideoView extends StatefulWidget {
  final String url;
  final double? height;
  final bool loop;
  final bool active;
  final ValueNotifier<bool>? paused;
  final ValueNotifier<bool>? muted;
  final ValueNotifier<double>? progress;
  final ValueNotifier<double?>? seek;
  final ValueChanged<double>? onDuration;
  final VoidCallback? onEnded;
  final VoidCallback? onFailed;
  final VoidCallback? onRetry;

  /// Drawn while the video is loading, instead of black.
  final Widget? placeholder;

  /// Playback speed (1 = normal); a press held on a reel sets it to 2.
  final ValueNotifier<double>? speed;
  const StoryVideoView({
    super.key,
    required this.url,
    this.height,
    this.loop = false,
    this.active = true,
    this.paused,
    this.muted,
    this.progress,
    this.seek,
    this.onDuration,
    this.onEnded,
    this.onFailed,
    this.onRetry,
    this.placeholder,
    this.speed,
  });

  @override
  State<StoryVideoView> createState() => _StoryVideoViewState();
}

class _StoryVideoViewState extends State<StoryVideoView> {
  VideoPlayerController? _ctrl;
  final _awake = VideoAwake();

  /// The Storage video that is streamed and has no copy yet.
  String? _streamed;
  bool _ready = false;
  bool _failed = false;
  Timer? _loadTimer;
  bool _durationSent = false;
  bool _endedSent = false;

  bool get _isPausedByUser => widget.paused?.value ?? false;
  bool get _isMuted => widget.muted?.value ?? true;

  /// What can be heard of it; nothing while somebody else on the phone has the
  /// sound.
  double get _volume => _isMuted || SoundFocus.silenced.value ? 0 : 1;

  @override
  void initState() {
    super.initState();
    widget.paused?.addListener(_onPausedChanged);
    widget.muted?.addListener(_onMutedChanged);
    SoundFocus.silenced.addListener(_onSilenced);
    widget.seek?.addListener(_onSeek);
    widget.speed?.addListener(_onSpeed);
    _open();
  }

  /// video_player applies the rate once the video plays (never starts it).
  void _onSpeed() {
    final c = _ctrl;
    if (c == null || _failed) return;
    _quiet(c.setPlaybackSpeed(widget.speed?.value ?? 1.0));
  }

  /// Jumps to the requested fraction of the video (reel seek bar).
  void _onSeek() {
    final fraction = widget.seek?.value;
    final c = _ctrl;
    if (fraction == null || c == null || !c.value.isInitialized) return;
    final duration = c.value.duration;
    if (duration <= Duration.zero) return;
    _endedSent = false;
    _quiet(c.seekTo(duration * fraction.clamp(0.0, 1.0)));
  }

  VideoPlayerController? _controllerFor(String url) {
    try {
      final opts = VideoPlayerOptions(mixWithOthers: true);
      final uri = Uri.tryParse(url);
      final scheme = uri?.scheme.toLowerCase() ?? '';
      if (uri != null && (scheme == 'http' || scheme == 'https')) {
        return VideoPlayerController.networkUrl(uri, videoPlayerOptions: opts);
      }
      final path = (uri != null && scheme == 'file') ? uri.toFilePath() : url;
      return VideoPlayerController.file(File(path), videoPlayerOptions: opts);
    } catch (_) {
      return null;
    }
  }

  int _openGeneration = 0;

  /// Reels and stories from our Storage play from a copy kept on the device
  /// (the same cache as post videos), so watching one again, or scrolling
  /// back to it, downloads nothing. On a slow line it is streamed instead, and
  /// copied once it was seen through.
  void _open() {
    final generation = ++_openGeneration;
    _ready = false;
    _failed = false;
    _loadTimer?.cancel();
    _durationSent = false;
    _endedSent = false;
    _streamed = null;
    final url = widget.url;
    final object = protectedStorageObject(url);
    final cache = videoFileCache;
    if (object == null || cache == null) {
      _start(url);
      return;
    }
    final key = '${object.bucket}/${object.path}';
    () async {
      String? local;
      try {
        local = await cache(url, key, download: true);
      } catch (_) {
        // No cache (full disk): stream it as before.
      }
      if (!mounted || generation != _openGeneration) return;
      if (local == null) _streamed = key;
      setState(() => _start(local ?? url));
    }();
  }

  void _start(String source) {
    final c = _controllerFor(source);
    if (c == null) {
      _failed = true;
      return;
    }
    _ctrl = c;
    _loadTimer = Timer(const Duration(seconds: 15), () => _fail(c));
    // Initialize-ээс өмнөх тохиргоог controller хадгалж, бэлэн болмогц хэрэглэнэ
    _quiet(c.setLooping(widget.loop));
    _quiet(c.setVolume(widget.active ? _volume : 0));
    if (widget.active && !_isPausedByUser) _quiet(c.play());
    c.addListener(_onTick);
    c.initialize().then<void>((_) {
      if (mounted && _ctrl == c) {
        if ((widget.speed?.value ?? 1.0) != 1.0) _onSpeed();
        _onTick();
      }
    }, onError: (Object _) => _fail(c));
  }

  void _fail(VideoPlayerController c) {
    if (!mounted || _ctrl != c || _failed) return;
    _loadTimer?.cancel();
    setState(() => _failed = true);
    // An errored controller is no longer initialized, so pause() alone may
    // never reach the platform. Release the decoder before offering retry.
    _close();
    widget.onFailed?.call();
  }

  void _retry() {
    if (widget.onRetry != null) {
      widget.onRetry!();
    } else {
      _close();
      setState(_open);
    }
  }

  void _close() {
    _openGeneration++; // a pending cache lookup must not start a player
    _loadTimer?.cancel();
    _awake.playing(false);
    SoundFocus.heard(this, false);
    final c = _ctrl;
    _ctrl = null;
    if (c == null) return;
    c.removeListener(_onTick);
    _quiet(c.pause());
    _quiet(c.dispose());
  }

  void _onTick() {
    final c = _ctrl;
    if (c == null || !mounted) return;
    final v = c.value;
    if (v.hasError) {
      _fail(c);
      return;
    }
    if (_failed) {
      if (v.isPlaying) _quiet(c.pause());
      return;
    }
    if (v.isInitialized) _loadTimer?.cancel();
    // Хойшлогдсон play() (seek await) дараа ирсэн pause-ийг дарахаас сэргийлнэ
    if (v.isPlaying && (!widget.active || _isPausedByUser)) _quiet(c.pause());
    _awake.playing(c.value.isPlaying);
    SoundFocus.heard(this, c.value.isPlaying && !_isMuted);
    final streamed = _streamed;
    if (streamed != null && seenThrough(v)) {
      _streamed = null;
      videoFileKeep(widget.url, streamed);
    }
    if (v.isInitialized != _ready) setState(() => _ready = v.isInitialized);
    if (!v.isInitialized) return;
    final d = v.duration;
    if (d > Duration.zero) {
      if (!_durationSent) {
        _durationSent = true;
        widget.onDuration
            ?.call(d.inMicroseconds / Duration.microsecondsPerSecond);
      }
      final prog = widget.progress;
      if (prog != null) {
        prog.value = (v.position.inMicroseconds / d.inMicroseconds)
            .clamp(0.0, 1.0)
            .toDouble();
      }
    }
    // Веб 'ended'-тэй адил: loop үед дуудагдахгүй, төгсгөлд хүрэх бүрт нэг удаа
    if (v.isCompleted) {
      if (!_endedSent && !widget.loop) {
        _endedSent = true;
        widget.onEnded?.call();
      }
    } else if (v.isPlaying) {
      // Дууссаны дараах хоцорсон position update дахин дуудуулахгүй
      _endedSent = false;
    }
  }

  void _onPausedChanged() {
    final c = _ctrl;
    if (c == null || _failed) return;
    if (_isPausedByUser) {
      _quiet(c.pause());
    } else if (widget.active) {
      _quiet(c.play());
    }
  }

  void _onMutedChanged() {
    final c = _ctrl;
    if (c == null || !widget.active || _failed) return;
    _quiet(c.setVolume(_volume));
    if (!_isMuted && !c.value.isPlaying && !_isPausedByUser) _quiet(c.play());
    _onTick();
  }

  void _onSilenced() {
    final c = _ctrl;
    if (c != null && widget.active && !_failed) _quiet(c.setVolume(_volume));
  }

  @override
  void didUpdateWidget(covariant StoryVideoView old) {
    super.didUpdateWidget(old);
    if (old.paused != widget.paused) {
      old.paused?.removeListener(_onPausedChanged);
      widget.paused?.addListener(_onPausedChanged);
    }
    if (old.muted != widget.muted) {
      old.muted?.removeListener(_onMutedChanged);
      widget.muted?.addListener(_onMutedChanged);
    }
    if (old.seek != widget.seek) {
      old.seek?.removeListener(_onSeek);
      widget.seek?.addListener(_onSeek);
    }
    if (old.speed != widget.speed) {
      old.speed?.removeListener(_onSpeed);
      widget.speed?.addListener(_onSpeed);
    }
    if (old.url != widget.url) {
      _close();
      _open();
      return;
    }
    final c = _ctrl;
    if (c == null) return;
    if (old.loop != widget.loop) _quiet(c.setLooping(widget.loop));
    if (widget.active == old.active) return;
    // Идэвхтэй нь дуутай тоглож, идэвхгүй нь чимээгүй зогсоно
    if (widget.active && !_isPausedByUser) {
      _quiet(c.setVolume(_volume));
      _quiet(c.play());
    } else {
      _quiet(c.pause());
      _quiet(c.setVolume(0));
    }
  }

  @override
  void dispose() {
    widget.paused?.removeListener(_onPausedChanged);
    widget.muted?.removeListener(_onMutedChanged);
    SoundFocus.silenced.removeListener(_onSilenced);
    widget.seek?.removeListener(_onSeek);
    widget.speed?.removeListener(_onSpeed);
    _close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _ctrl;
    Widget? video;
    if (c != null && _ready) {
      final s = c.value.size;
      // All of it, never cut: black where its shape is not the screen's.
      video = (s.width > 0 && s.height > 0)
          ? FittedBox(
              child: SizedBox(
                  width: s.width, height: s.height, child: VideoPlayer(c)))
          : VideoPlayer(c);
    }
    return SizedBox(
      height: widget.height,
      width: double.infinity,
      // No ground of its own: the page is black, and a filter in the editor
      // would colour it.
      child: SizedBox.expand(
          child: _failed || !_ready
              ? StoryVideoStatus(
                  failed: _failed,
                  onRetry: _retry,
                  background: widget.placeholder)
              : video),
    );
  }
}
