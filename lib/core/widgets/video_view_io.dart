import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:video_player/video_player.dart';

import '../theme/app_colors.dart';
import '../services/media_access.dart';
import '../l10n/tr.dart';

/// Android/iOS дээр video_player (ExoPlayer/AVPlayer) — API нь веб хувилбартай ижил.
class VideoView extends StatefulWidget {
  final String url;
  final bool posterOnly;
  final double? height;
  final bool autoplay;
  final bool showPosterIcon;
  final bool active;
  final ValueNotifier<double>? progress;

  /// true бол бүх талбайг товшиж play/pause хийнэ (веб дээрх native контролын оронд).
  final bool showControls;

  /// Хүрээг дүүргэж тайрах (cover); false бол бүтэн видео (contain).
  /// Nothing else cuts a video, playing by itself least of all.
  final bool cover;

  /// Active but silent (feed autoplay).
  final bool muted;

  /// Round play badge while paused (off in the feed).
  final bool showPlayBadge;

  /// Reports the picture's size once it is known.
  final ValueChanged<Size>? onSize;

  /// Drawn until the video itself can be (the browser draws its own).
  final Widget? placeholder;

  /// Playback speed (1 = normal); a press held on a video sets it to 2.
  final ValueListenable<double>? speed;
  const VideoView({
    super.key,
    required this.url,
    this.posterOnly = false,
    this.height,
    this.autoplay = false,
    this.showPosterIcon = true,
    this.active = true,
    this.progress,
    this.showControls = false,
    this.cover = false,
    this.muted = false,
    this.showPlayBadge = true,
    this.onSize,
    this.placeholder,
    this.speed,
  });

  @override
  State<VideoView> createState() => _VideoViewState();
}

/// Алдааг залгина — plugin байхгүй (VM тест) эсвэл устсан тоглуулагч дээр унахгүй.
Future<void> _run(Future<void> Function() op) async {
  try {
    await op();
  } catch (_) {}
}

VideoPlayerController _controllerFor(String url, VideoPlayerOptions opts) {
  final lower = url.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return VideoPlayerController.networkUrl(Uri.parse(url),
        videoPlayerOptions: opts);
  }
  if (lower.startsWith('content://') && Platform.isAndroid) {
    return VideoPlayerController.contentUri(Uri.parse(url),
        videoPlayerOptions: opts);
  }
  final path = lower.startsWith('file://') ? Uri.parse(url).toFilePath() : url;
  return VideoPlayerController.file(File(path), videoPlayerOptions: opts);
}

/// Our own Storage videos are kept on the device by object path: a video is
/// downloaded once, then replays, scrolls back and URL renewals cost no data.
final _videoCache = CacheManager(Config('nightOwlVideos',
    stalePeriod: const Duration(days: 14), maxNrOfCacheObjects: 150));

/// Downloads in progress, by object: two screens showing the same video
/// (feed and Reels, or a quick scroll back) share one download.
final _downloading = <String, Future<String>>{};

Future<String?> _deviceCopy(String url, String key,
    {required bool download}) async {
  final hit = await _videoCache.getFileFromCache(key);
  if (hit != null) return hit.file.path;
  // A grid poster only needs the first frame: never fetch a whole file for it.
  if (!download) return null;
  // A large old upload on a slow network can take minutes; giving up early
  // would download it again on every view.
  return _downloading[key] ??= _videoCache
      .downloadFile(url, key: key)
      .then((info) => info.file.path)
      .timeout(const Duration(minutes: 6))
      .whenComplete(() => _downloading.remove(key));
}

/// Returns a local copy of a Storage video (downloading it once), or null to
/// stream. Tests replace or clear it; null means always stream.
Future<String?> Function(String url, String key, {required bool download})?
    videoFileCache = _deviceCopy;

const _waitForCopy = Duration(seconds: 4);

class _VideoViewState extends State<VideoView> {
  /// Set while the player reads a cached local copy (no network needed).
  bool _fromCache = false;
  VideoPlayerController? _ctrl;
  int _gen = 0; // url солигдсоны дараа хуучин initialize-ийн хариуг үл тоох
  bool _ready = false;
  bool _failed = false;
  bool _playing = false; // товшилтын overlay (play badge) харуулах эсэх
  bool _onstage = true;
  bool _restoringPosition = false;

  // Reel: зөвхөн идэвхтэй нь дуутай. Poster (grid) controller-гүй.
  bool get _startMuted =>
      widget.posterOnly || widget.muted || (widget.autoplay && !widget.active);

  /// Grid posters keep a paused player on the first frame. Only this many at
  /// once, so a long grid cannot exhaust the device's video decoders; the
  /// rest show the plain backdrop until a slot frees up on scroll.
  static const _maxPosterPlayers = 18;
  static int _posterPlayers = 0;
  bool _holdsPosterSlot = false;

  void _createPoster() {
    if (!_holdsPosterSlot) {
      if (_posterPlayers >= _maxPosterPlayers) return;
      _posterPlayers++;
      _holdsPosterSlot = true;
    }
    _create();
  }

  double get _activeVolume => widget.muted ? 0 : 1;

  @override
  void initState() {
    super.initState();
    widget.speed?.addListener(_applySpeed);
    if (widget.posterOnly) {
      _createPoster();
    } else {
      _create();
    }
  }

  /// video_player applies it once the video plays (never starts it).
  void _applySpeed() {
    final c = _ctrl;
    if (c == null || !_ready || _failed) return;
    final speed = widget.speed?.value ?? 1.0;
    if (c.value.playbackSpeed != speed) _run(() => c.setPlaybackSpeed(speed));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Дээрээс opaque route нээгдэхэд веб DOM-оос салгаж зогсоодогтой адил
    final onstage = TickerMode.valuesOf(context).enabled;
    if (onstage == _onstage) return;
    _onstage = onstage;
    final c = _ctrl;
    if (c == null) return;
    if (!onstage) {
      _run(c.pause);
    } else if (widget.autoplay && widget.active) {
      _run(c.play);
    }
  }

  @override
  void didUpdateWidget(covariant VideoView old) {
    super.didUpdateWidget(old);
    if (!identical(widget.speed, old.speed)) {
      old.speed?.removeListener(_applySpeed);
      widget.speed?.addListener(_applySpeed);
      _applySpeed();
    }
    // Жагсаалт recycle хийгдэж өөр пост энэ слотод орж ирвэл — ШИНЭ url ачаална
    if (widget.url != old.url || widget.posterOnly != old.posterOnly) {
      final renewal = widget.posterOnly == old.posterOnly &&
          sameProtectedMediaObject(old.url, widget.url);
      // A renewed signature for a file already on the device changes nothing.
      if (renewal && _fromCache && _ctrl != null) return;
      final position = renewal ? _ctrl?.value.position : null;
      final playing = renewal ? _ctrl?.value.isPlaying : null;
      _release();
      if (!renewal && widget.url != old.url) widget.progress?.value = 0;
      if (!widget.posterOnly) {
        _create(resumePosition: position, resumePlaying: playing);
      } else {
        _createPoster();
      }
      return;
    }
    final c = _ctrl;
    if (c == null) return;
    if (widget.autoplay != old.autoplay) {
      _run(() => c.setLooping(widget.autoplay));
    }
    if (widget.muted != old.muted && widget.active) {
      _run(() => c.setVolume(_activeVolume));
    }
    if (!widget.autoplay) return;
    if (widget.active != old.active || widget.autoplay != old.autoplay) {
      if (widget.active) {
        _run(() async {
          await c.setVolume(_activeVolume);
          if (_onstage && identical(_ctrl, c)) await c.play();
        });
      } else {
        _run(() async {
          await c.pause();
          await c.setVolume(0);
        });
      }
    }
  }

  void _create({Duration? resumePosition, bool? resumePlaying}) {
    final gen = ++_gen;
    _ready = false;
    _failed = false;
    _playing = false;
    _fromCache = false;
    _restoringPosition = resumePosition != null;
    final object = protectedStorageObject(widget.url);
    if (object == null || videoFileCache == null) {
      _start(widget.url, gen, resumePosition, resumePlaying);
      return;
    }
    _resolveCached(
        '${object.bucket}/${object.path}', gen, resumePosition, resumePlaying);
  }

  Future<void> _resolveCached(String key, int gen, Duration? resumePosition,
      bool? resumePlaying) async {
    final url = widget.url;
    String? local;
    try {
      // A quick download plays from the device. A slow one (a large old
      // upload) streams now while the copy finishes for next time.
      local = await videoFileCache!(url, key, download: !widget.posterOnly)
          .timeout(_waitForCopy);
    } catch (_) {
      // No cache (tests, full disk, slow network): stream it as before.
    }
    if (!mounted || gen != _gen) return;
    if (widget.posterOnly && local == null) {
      // Not on the device yet: a grid shows the plain backdrop rather than
      // streaming the whole video for one frame (that cost gigabytes).
      _release();
      setState(() {});
      return;
    }
    _fromCache = local != null;
    _start(local ?? url, gen, resumePosition, resumePlaying, later: true);
  }

  void _start(
      String source, int gen, Duration? resumePosition, bool? resumePlaying,
      {bool later = false}) {
    VideoPlayerController? c;
    try {
      c = _controllerFor(
          source, VideoPlayerOptions(mixWithOthers: _startMuted));
    } catch (_) {}
    if (c == null) {
      // After an await the frame is already built, so it must be told.
      if (later) {
        setState(() => _failed = true);
      } else {
        _failed = true;
      }
      return;
    }
    _ctrl = c;
    c.addListener(_onTick);
    _init(c, gen, resumePosition, resumePlaying);
  }

  Future<void> _init(VideoPlayerController c, int gen, Duration? resumePosition,
      bool? resumePlaying) async {
    try {
      // initialize-аас өмнө тавибал initialized эвент дээр хэрэгжинэ
      await c.setLooping(widget.autoplay);
      await c.setVolume(_startMuted ? 0 : 1);
      // Энэ зайд dispose болсон бол native тоглуулагч үүсгэхгүй (leak)
      if (gen != _gen) return;
      await c.initialize();
      if (!mounted || gen != _gen) return;
      if (resumePosition != null) {
        await c.seekTo(resumePosition > c.value.duration
            ? c.value.duration
            : resumePosition);
      }
    } catch (_) {
      if (mounted && gen == _gen) setState(() => _failed = true);
      return;
    }
    if (!mounted || gen != _gen) return;
    _restoringPosition = false;
    setState(() => _ready = true);
    if (!c.value.size.isEmpty) widget.onSize?.call(c.value.size);
    _applySpeed();
    if ((resumePlaying ?? widget.autoplay) && widget.active && _onstage) {
      _run(() async {
        await c.setVolume(_activeVolume);
        if (mounted && gen == _gen && _onstage && widget.active) await c.play();
      });
    }
  }

  void _onTick() {
    final c = _ctrl;
    if (c == null || !mounted) return;
    final v = c.value;
    // widget.progress-ийг динамикаар уншина (recycle дээр notifier солигдож болно)
    final prog = widget.progress;
    final d = v.duration.inMilliseconds;
    if (!_restoringPosition && prog != null && v.isInitialized && d > 0) {
      prog.value = (v.position.inMilliseconds / d).clamp(0.0, 1.0).toDouble();
    }
    if (v.hasError && !_failed) {
      setState(() => _failed = true);
    } else if (v.isPlaying != _playing) {
      setState(() => _playing = v.isPlaying);
    }
  }

  void _release() {
    _gen++;
    if (_holdsPosterSlot) {
      _holdsPosterSlot = false;
      _posterPlayers--;
    }
    final c = _ctrl;
    _ctrl = null;
    _ready = false;
    _failed = false;
    _playing = false;
    if (c == null) return;
    c.removeListener(_onTick);
    _run(c.dispose);
  }

  /// Товшилтоор тоглуулах/зогсоох (Instagram маяг)
  void _toggle() {
    final c = _ctrl;
    if (c == null || _failed) return;
    if (c.value.isPlaying) {
      _run(c.pause);
    } else {
      _run(() async {
        await c.setVolume(_activeVolume);
        await c.play();
      });
    }
  }

  @override
  void dispose() {
    widget.speed?.removeListener(_applySpeed);
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Grid олон нүдтэй — нүд бүрт ExoPlayer үүсгэвэл hardware decoder дуусна
    if (widget.posterOnly) {
      final c = _ctrl;
      final frame = c != null && _ready && !_failed && c.value.isInitialized;
      return Stack(fit: StackFit.expand, children: [
        if (frame)
          // First frame as the cover, cropped to fill (Instagram grid).
          ClipRect(
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox(
                  width: c.value.size.width > 0 ? c.value.size.width : 1,
                  height: c.value.size.height > 0 ? c.value.size.height : 1,
                  child: VideoPlayer(c)),
            ),
          )
        else
          const _Backdrop(),
        if (widget.showPosterIcon) ...[
          const IgnorePointer(
              child: Center(
                  child: Icon(Icons.play_circle_fill_rounded,
                      color: Colors.white, size: 34))),
          const Positioned(
              top: 6,
              right: 6,
              child: IgnorePointer(
                  child: Icon(Icons.videocam_rounded,
                      color: Colors.white70, size: 16))),
        ] else if (!frame)
          const IgnorePointer(
              child: Center(
                  child: Icon(Icons.play_arrow_rounded,
                      color: Colors.white38, size: 30))),
      ]);
    }

    // Эцэг хатуу хүрээ өгвөл дүүргэнэ; үгүй бол height, эс бөгөөс 360
    return LayoutBuilder(builder: (ctx, box) {
      return Container(
        height: box.hasBoundedHeight ? null : (widget.height ?? 360),
        width: double.infinity,
        color: Colors.black,
        child: Stack(fit: StackFit.expand, children: [
          _surface(),
          if (_playing && !_ready && !_failed)
            const Center(
                child: SizedBox(
                    width: 28,
                    height: 28,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white70))),
          if (widget.showControls)
            _controlsOverlay()
          else if (widget.showPlayBadge)
            _playOverlay(),
          if (_ready && !_failed && _ctrl != null) _scrubber(_ctrl!),
        ]),
      );
    });
  }

  Widget _surface() {
    if (_failed) return const _Backdrop(icon: Icons.videocam_off_rounded);
    final c = _ctrl;
    if (c == null || !_ready || !c.value.isInitialized) {
      return widget.placeholder ??
          (widget.cover ? const _Backdrop() : const SizedBox.shrink());
    }
    final v = c.value;
    if (widget.cover) {
      final w = v.size.width > 0 ? v.size.width : 1.0;
      final h = v.size.height > 0 ? v.size.height : 1.0;
      return ClipRect(
        child: SizedBox.expand(
          child: FittedBox(
            fit: BoxFit.cover,
            child: SizedBox(width: w, height: h, child: VideoPlayer(c)),
          ),
        ),
      );
    }
    return Center(
      child: AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(c)),
    );
  }

  Widget _playBadge() => Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Colors.black.withValues(alpha: 0.45),
        ),
        child:
            const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 32),
      );

  // Зөвхөн төвийн товч товшилт авна — картын onTap/onDoubleTap хэвээр ажиллана
  Widget _playOverlay() {
    final hidden = _playing || _failed;
    return IgnorePointer(
      ignoring: hidden,
      child: AnimatedOpacity(
        opacity: hidden ? 0 : 1,
        duration: const Duration(milliseconds: 180),
        child: Center(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _toggle,
            child: _playBadge(),
          ),
        ),
      ),
    );
  }

  /// A thin seek bar along the bottom edge: drag or tap to move through
  /// the video. The padding only enlarges the touch area.
  Widget _scrubber(VideoPlayerController c) => Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: VideoProgressIndicator(c,
            key: const ValueKey('video-scrubber'),
            allowScrubbing: true,
            padding: const EdgeInsets.only(top: 22),
            colors: const VideoProgressColors(
                playedColor: Colors.white,
                bufferedColor: Colors.white38,
                backgroundColor: Colors.white24)),
      );

  Widget _controlsOverlay() => Align(
        alignment: Alignment.bottomLeft,
        child: Padding(
          // Sits above the seek strip so a tap on it never seeks.
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 30),
          child: IconButton.filled(
            tooltip: _playing ? tr('Түр зогсоох') : tr('Тоглуулах'),
            onPressed: _failed ? null : _toggle,
            style: IconButton.styleFrom(
              minimumSize: const Size(48, 48),
              backgroundColor: Colors.black54,
              foregroundColor: Colors.white,
            ),
            icon:
                Icon(_playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
          ),
        ),
      );
}

/// video_view_stub.dart-ийн харанхуй gradient — poster / ачаалж буй / алдаа.
class _Backdrop extends StatelessWidget {
  final IconData? icon;
  const _Backdrop({this.icon});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.bgElevatedDark, AppColors.bgSurfaceDark],
        ),
      ),
      child: Stack(fit: StackFit.expand, children: [
        const DecoratedBox(
          decoration: BoxDecoration(gradient: AppColors.accentGradientSoft),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [
                Colors.black.withValues(alpha: 0.58),
                Colors.black.withValues(alpha: 0.12),
                Colors.transparent,
              ],
            ),
          ),
        ),
        if (icon != null)
          Center(child: Icon(icon, color: Colors.white54, size: 32)),
      ]),
    );
  }
}
