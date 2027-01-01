import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

import '../theme/app_colors.dart';
import '../services/media_access.dart';
import '../services/screen_awake.dart';
import '../services/sound_focus.dart';
import '../l10n/tr.dart';
import 'video_view_files.dart';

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

  /// It fills the screen: the seek line stands clear of Android's buttons, and
  /// a tap stops the video or goes on.
  final bool fullPage;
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
    this.fullPage = false,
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

final _files = VideoFiles();

/// Returns a local copy of a Storage video, or null to stream it. Tests
/// replace or clear it; null means always stream.
Future<String?> Function(String url, String key, {required bool download})?
    videoFileCache = _files.copy;

/// Fetches the copy of a video that was streamed and seen through.
void Function(String url, String key) videoFileKeep = _files.keep;

/// Watched to its end, or as good as: worth a copy on the phone.
bool seenThrough(VideoPlayerValue video) =>
    video.duration > Duration.zero && video.position >= video.duration * .9;

class _VideoViewState extends State<VideoView> with WidgetsBindingObserver {
  /// Set while the player reads a cached local copy (no network needed).
  bool _fromCache = false;

  /// The Storage video that is streamed and has no copy yet.
  String? _streamed;
  final _awake = VideoAwake();
  VideoPlayerController? _ctrl;
  int _gen = 0; // url солигдсоны дараа хуучин initialize-ийн хариуг үл тоох
  bool _ready = false;
  bool _failed = false;
  bool _playing = false; // товшилтын overlay (play badge) харуулах эсэх
  bool _onstage = true;
  bool _restoringPosition = false;

  /// Whether it is meant to play: by itself, or since a press on the button.
  late bool _wanted = widget.autoplay;
  bool _ended = false;

  /// Decides for everybody who starts the player. The plugin does so at each
  /// return to the app when the video played as the app was last left, and it
  /// does not stop one that gets ready only after that.
  bool get _mayPlay =>
      _wanted &&
      widget.active &&
      _onstage &&
      !const {AppLifecycleState.hidden, AppLifecycleState.paused}
          .contains(WidgetsBinding.instance.lifecycleState);

  // Reel: зөвхөн идэвхтэй нь дуутай. Poster (grid) controller-гүй.
  bool get _startMuted =>
      widget.posterOnly || widget.muted || (widget.autoplay && !widget.active);

  /// Grid posters keep a paused player on the first frame. Only this many at
  /// once, so a long grid cannot exhaust the device's video decoders; the
  /// rest show the plain backdrop until a slot frees up on scroll.
  static const _maxPosterPlayers = 4;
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

  double get _activeVolume =>
      widget.muted || SoundFocus.silenced.value ? 0 : 1;

  /// Somebody else on the phone takes the sound, or gives it back.
  void _applyVolume() {
    final c = _ctrl;
    if (c != null && widget.active && _onstage) {
      _run(() => c.setVolume(_activeVolume));
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SoundFocus.silenced.addListener(_applyVolume);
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
    onstage ? _goOn() : _halt();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _goOn();
  }

  /// In sight again. One that failed is opened anew: the connection, or the
  /// decoder another app had taken, may be there by now.
  void _goOn() {
    final c = _ctrl;
    if (_failed) {
      if (widget.active && _onstage && !widget.posterOnly) _retry();
    } else if (c != null && _ready && _mayPlay) {
      _play(c);
    }
  }

  /// Out of sight. One that was started by a press waits for the next one.
  void _halt() {
    if (!widget.autoplay) _wanted = false;
    final c = _ctrl;
    if (c == null) return;
    _run(() async {
      await c.pause();
      await c.setVolume(0);
    });
  }

  void _play(VideoPlayerController c) => _run(() async {
        await c.setVolume(_activeVolume);
        if (identical(_ctrl, c) && _mayPlay) await c.play();
      });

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
      if (!renewal) _wanted = widget.autoplay;
      _release();
      if (!renewal && widget.url != old.url) widget.progress?.value = 0;
      if (!widget.posterOnly) {
        _create(resumePosition: position);
      } else {
        _createPoster();
      }
      return;
    }
    final c = _ctrl;
    if (c != null && widget.autoplay != old.autoplay) {
      _run(() => c.setLooping(widget.autoplay));
    }
    if (c != null && widget.muted != old.muted && widget.active) {
      _run(() => c.setVolume(_activeVolume));
    }
    if (widget.autoplay && !old.autoplay) _wanted = true;
    if (widget.active != old.active || widget.autoplay != old.autoplay) {
      widget.active ? _goOn() : _halt();
    }
  }

  void _create({Duration? resumePosition}) {
    final gen = ++_gen;
    _ready = false;
    _failed = false;
    _playing = false;
    _fromCache = false;
    _streamed = null;
    _restoringPosition = resumePosition != null;
    final object = protectedStorageObject(widget.url);
    if (object == null || videoFileCache == null) {
      _start(widget.url, gen, resumePosition);
      return;
    }
    _resolveCached('${object.bucket}/${object.path}', gen, resumePosition);
  }

  Future<void> _resolveCached(
      String key, int gen, Duration? resumePosition) async {
    final url = widget.url;
    String? local;
    try {
      // On a quick line it plays from the device. On a slow one the answer
      // comes soon and is null: it is streamed, and copied once seen through.
      local = await videoFileCache!(url, key, download: !widget.posterOnly);
    } catch (_) {
      // No cache (tests, full disk): stream it as before.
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
    if (local == null) _streamed = key;
    _start(local ?? url, gen, resumePosition, later: true);
  }

  void _start(String source, int gen, Duration? resumePosition,
      {bool later = false}) {
    VideoPlayerController? c;
    try {
      c = _controllerFor(
          source, VideoPlayerOptions(mixWithOthers: SoundFocus.mix(_startMuted)));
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
    _init(c, gen, resumePosition);
  }

  Future<void> _init(
      VideoPlayerController c, int gen, Duration? resumePosition) async {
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
      if (mounted && gen == _gen) _fail();
      return;
    }
    if (!mounted || gen != _gen) return;
    _restoringPosition = false;
    setState(() => _ready = true);
    if (!c.value.size.isEmpty) widget.onSize?.call(c.value.size);
    _applySpeed();
    _goOn();
  }

  /// An errored player never plays again, but would keep its decoder.
  void _fail() {
    _release();
    setState(() => _failed = true);
  }

  void _retry() => setState(_create);

  void _onTick() {
    final c = _ctrl;
    if (c == null || !mounted) return;
    final v = c.value;
    if (v.isPlaying && !_mayPlay) {
      _run(c.pause);
      return;
    }
    // The silent videos of the feed play for nobody in particular.
    _awake.playing(v.isPlaying && (widget.fullPage || !widget.muted));
    SoundFocus.heard(this, v.isPlaying && !widget.muted);
    final streamed = _streamed;
    if (streamed != null && seenThrough(v)) {
      _streamed = null;
      videoFileKeep(widget.url, streamed);
    }
    // widget.progress-ийг динамикаар уншина (recycle дээр notifier солигдож болно)
    final prog = widget.progress;
    final d = v.duration.inMilliseconds;
    if (!_restoringPosition && prog != null && v.isInitialized && d > 0) {
      prog.value = (v.position.inMilliseconds / d).clamp(0.0, 1.0).toDouble();
    }
    // At its end: only a press starts it again.
    if (v.isCompleted && !_ended && d > 0 && !widget.autoplay) _wanted = false;
    _ended = v.isCompleted;
    if (v.hasError) {
      _fail();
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
    _awake.playing(false);
    SoundFocus.heard(this, false);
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
    // What the person sees decides: the button follows the player, the full
    // page shows only that the video was stopped.
    setState(() => _wanted = !(widget.fullPage ? _wanted : c.value.isPlaying));
    _wanted ? _play(c) : _run(c.pause);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SoundFocus.silenced.removeListener(_applyVolume);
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
          if (widget.fullPage && !_failed) _pageOverlay(),
          if (widget.showControls)
            _controlsOverlay()
          else if (widget.showPlayBadge)
            _playOverlay(),
          if (_failed)
            Center(
                child: IconButton(
                    tooltip: tr('Медиа дахин ачаалах'),
                    onPressed: _retry,
                    icon: const Icon(Icons.refresh_rounded,
                        color: Colors.white70, size: 32))),
          if (_ready && !_failed && _ctrl != null) _scrubber(_ctrl!),
        ]),
      );
    });
  }

  Widget _surface() {
    if (_failed) return const _Backdrop();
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

  Widget _pageOverlay() => Semantics(
        button: true,
        label: _wanted ? tr('Түр зогсоох') : tr('Тоглуулах'),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          child: _wanted ? null : Center(child: _playBadge()),
        ),
      );

  /// A thin seek bar along the bottom edge: drag or tap to move through
  /// the video. The padding only enlarges the touch area.
  Widget _scrubber(VideoPlayerController c) => Positioned(
        left: 0,
        right: 0,
        bottom: widget.fullPage ? MediaQuery.paddingOf(context).bottom : 0,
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
  const _Backdrop();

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
      ]),
    );
  }
}
