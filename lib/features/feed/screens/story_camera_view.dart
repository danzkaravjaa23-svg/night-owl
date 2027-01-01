import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/services/screen_awake.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../../core/widgets/video_filter_strip.dart';
import '../../../core/l10n/tr.dart';

/// The first step of a story on a phone: the camera, at once. A tap takes a
/// photo, a hold (or the "Бичлэг" mode) records up to a minute, and the
/// filters are seen before the shot. The phone's own gallery, a story of
/// words, a live and the drafts start from here too.
///
/// Without a camera, or without the permission for it, [fallback] is shown.
class StoryCameraView extends StatefulWidget {
  /// Takes the shot and the filter it was seen with. The camera waits.
  final Future<void> Function(XFile file,
      {required bool video, required int filter}) onShot;
  final VoidCallback onClose, onGallery, onText;

  /// Something chosen elsewhere is being made ready; the camera says so.
  final bool preparing;

  /// Opens another page that needs the camera; done when that page is closed.
  final Future<void> Function() onLive;

  /// Null while there are no drafts.
  final VoidCallback? onDrafts;
  final ScreenAwake awake;

  /// [why] says what is wrong with the camera, null when there is none.
  final Widget Function(String? why, bool refused) fallback;
  const StoryCameraView(
      {super.key,
      required this.onShot,
      required this.onClose,
      required this.onGallery,
      required this.onText,
      required this.onLive,
      required this.fallback,
      required this.awake,
      this.preparing = false,
      this.onDrafts});

  /// A story video may be 60 seconds; the last one is left for the encoder.
  static const longest = Duration(seconds: 59);

  @override
  State<StoryCameraView> createState() => _StoryCameraViewState();
}

class _StoryCameraViewState extends State<StoryCameraView>
    with WidgetsBindingObserver {
  List<CameraDescription> _cameras = const [];
  CameraController? _camera;
  bool _front = false;

  /// The camera should be running now (it takes a moment to start).
  bool _wanted = false, _starting = false;

  /// The last camera being let go; the next one starts after it.
  Future<void>? _closing;

  /// Set while the app is away, not only covered by the question for a
  /// permission; done when it is back.
  Completer<void>? _left;

  /// Another page has the camera.
  bool _away = false;

  /// Set when the camera cannot be used; [_why] tells the reason, and
  /// [_refused] that the phone's settings can change it.
  bool _none = false, _refused = false;
  String? _why;

  bool _videoMode = false, _flash = false, _showFilters = false;
  int _filter = 0;
  double _zoom = 1, _zoomAtStart = 1, _mostZoom = 1;

  /// A shot is being taken or handed over.
  bool _busy = false;

  /// Recording was asked for; [_recordedFrom] is set once it runs.
  bool _recording = false, _stopAsked = false;
  DateTime? _recordedFrom;
  Timer? _clock;

  /// The recording being started, and being stopped. The camera is let go only
  /// after both: on Android a recording outlives it, with the microphone on.
  Future<void>? _begun;
  Future<XFile>? _ended;

  /// That there is no sound was said.
  bool _saidSilent = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock?.cancel();
    _keepAwake(false);
    _wanted = false;
    if (_camera case final camera?) unawaited(_letGo(camera));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _left ??= Completer<void>();
      _stopRecording(); // what there is of it is kept
      _release();
    } else if (state == AppLifecycleState.resumed && _left != null) {
      _left!.complete();
      _left = null;
      // Also after a visit to the settings, where the camera may be allowed.
      if (!_away) _start();
    }
  }

  CameraDescription? _lens(CameraLensDirection side) =>
      _cameras.where((camera) => camera.lensDirection == side).firstOrNull;

  Future<void> _start() async {
    _wanted = true;
    if (_starting || _camera != null) return;
    _starting = true;
    CameraController? camera;
    String? why;
    _refused = false;
    try {
      await _closing;
      if (_cameras.isEmpty) _cameras = await availableCameras();
      final lens = _lens(
              _front ? CameraLensDirection.front : CameraLensDirection.back) ??
          _cameras.firstOrNull;
      if (lens != null) {
        try {
          camera = await _open(lens, sound: true);
        } on CameraException catch (error) {
          // The microphone was refused: photos and silent videos still work.
          if (!error.code.startsWith('Audio')) rethrow;
          camera = await _open(lens, sound: false);
        }
      }
    } on CameraException catch (error) {
      _refused = error.code.startsWith('CameraAccess');
      why = _refused
          ? tr('Камерын зөвшөөрөл хаалттай байна. Утасны Тохиргоо › Night Owl '
              'дотроос камерыг асаагаарай.')
          : tr('Камер нээгдсэнгүй.');
    } catch (_) {
      // No camera on this device.
    }
    _starting = false;
    if (!mounted || !_wanted) {
      unawaited(camera?.dispose());
      return;
    }
    setState(() {
      _camera = camera;
      _none = camera == null;
      _why = why;
      _zoom = 1;
    });
    if (camera == null) return;
    final most = await camera.getMaxZoomLevel().catchError((_) => 1.0);
    if (mounted && _camera == camera) _mostZoom = most.clamp(1.0, 8.0);
  }

  Future<CameraController> _open(CameraDescription lens,
      {required bool sound}) async {
    final camera =
        CameraController(lens, ResolutionPreset.veryHigh, enableAudio: sound);
    try {
      await camera.initialize();
      await camera
          .lockCaptureOrientation(DeviceOrientation.portraitUp)
          .catchError((_) {});
      // Also when it is off: an iPhone starts with the automatic flash, and
      // on Android the package keeps what the last camera was told. A camera
      // that has none says so with an error.
      await camera
          .setFlashMode(
              _flash && lens.lensDirection == CameraLensDirection.back
                  ? FlashMode.always
                  : FlashMode.off)
          .catchError((_) {});
      return camera;
    } catch (_) {
      unawaited(camera.dispose());
      rethrow;
    }
  }

  /// Lets go of the camera.
  void _release() {
    _wanted = false;
    _clock?.cancel();
    _keepAwake(false);
    final camera = _camera;
    if (camera == null) return;
    setState(() {
      _camera = null;
      _recording = false;
      _recordedFrom = null;
    });
    _closing = _letGo(camera);
  }

  /// Closes [camera] once its recording, if there is one, has ended.
  Future<void> _letGo(CameraController camera) async {
    try {
      await _begun;
      if (camera.value.isRecordingVideo) {
        await (_ended ??= camera.stopVideoRecording());
      }
    } catch (_) {
      // It is closed all the same.
    }
    await camera.dispose().catchError((_) {});
  }

  Future<void> _flip() async {
    if (_busy || _recording || _starting) return;
    HapticFeedback.selectionClick();
    _front = !_front;
    _release();
    await _start();
  }

  Future<void> _toggleFlash() async {
    final on = !_flash;
    setState(() => _flash = on);
    await _camera
        ?.setFlashMode(!on
            ? FlashMode.off
            : _recording
                ? FlashMode.torch
                : FlashMode.always)
        .catchError((_) {});
  }

  Future<void> _goLive() async {
    if (_busy || _recording) return;
    _away = true;
    _release();
    await widget.onLive();
    _away = false;
    if (mounted) await _start();
  }

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  void _tapped() {
    if (_recording) {
      _stopRecording();
    } else if (_videoMode) {
      _record();
    } else {
      _takePhoto();
    }
  }

  Future<void> _takePhoto() async {
    final camera = _camera;
    if (camera == null || _busy) return;
    setState(() => _busy = true);
    HapticFeedback.lightImpact();
    try {
      final file = await camera.takePicture();
      if (mounted) await widget.onShot(file, video: false, filter: _filter);
    } on CameraException {
      _say(tr('Зураг авч чадсангүй. Дахин оролдоно уу.'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _record() async {
    final camera = _camera;
    if (camera == null || _busy || _recording) return;
    _stopAsked = false;
    _ended = null;
    setState(() => _recording = true);
    HapticFeedback.mediumImpact();
    // Nobody touches the screen for up to a minute: locking it would lose the
    // video.
    _keepAwake(true);
    try {
      if (_flash && !_front) {
        await camera.setFlashMode(FlashMode.torch).catchError((_) {});
      }
      await (_begun = camera.startVideoRecording());
    } on CameraException {
      _keepAwake(false);
      if (mounted) setState(() => _recording = false);
      _say(tr('Бичлэг эхэлсэнгүй. Дахин оролдоно уу.'));
      return;
    }
    if (!mounted || _camera != camera) return;
    setState(() => _recordedFrom = DateTime.now());
    if (!camera.enableAudio && !_saidSilent) {
      _saidSilent = true;
      // Above the button that stops the recording.
      ScaffoldMessenger.of(context).showSnackBar(permissionHint(
          tr('Микрофоны зөвшөөрөлгүй тул бичлэг дуугүй.'),
          lift: 150));
    }
    if (_stopAsked) return _finish(camera);
    _clock = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (_recorded >= StoryCameraView.longest) {
        _stopRecording();
      } else {
        setState(() {});
      }
    });
  }

  bool _awake = false;
  void _keepAwake(bool on) {
    if (_awake == on) return;
    _awake = on;
    on ? widget.awake.hold() : widget.awake.release();
  }

  Duration get _recorded => _recordedFrom == null
      ? Duration.zero
      : DateTime.now().difference(_recordedFrom!);

  void _stopRecording() {
    final camera = _camera;
    if (!_recording || camera == null) return;
    setState(() => _stopAsked = true);
    // Let go before the camera had begun: it stops as soon as it has.
    if (_recordedFrom != null) _finish(camera);
  }

  /// X and back (also a touch on the edge of the screen) end a recording and
  /// show it, as leaving the app does. Pressed again they close the page, for
  /// a camera that never answers.
  bool get _endsFirst => _recording && !_stopAsked;

  Future<void> _finish(CameraController camera) async {
    if (_busy) return;
    _clock?.cancel();
    setState(() => _busy = true);
    try {
      final file = await (_ended ??= camera.stopVideoRecording());
      if (_flash && !_front) {
        await camera.setFlashMode(FlashMode.always).catchError((_) {});
      }
      if (!mounted) return;
      setState(() {
        _recording = false;
        _recordedFrom = null;
      });
      // An iPhone does not make a video smaller while the app is away.
      await _left?.future;
      if (!mounted) return;
      await widget.onShot(file, video: true, filter: _filter);
    } on CameraException {
      _say(tr('Бичлэг хадгалагдсангүй. Дахин оролдоно уу.'));
    } finally {
      _keepAwake(false);
      if (mounted) {
        setState(() {
          _busy = false;
          _recording = false;
          _recordedFrom = null;
        });
      }
    }
  }

  void _pinched(double scale) {
    final zoom = (_zoomAtStart * scale).clamp(1.0, _mostZoom);
    if ((zoom - _zoom).abs() < 0.02) return;
    _zoom = zoom;
    unawaited(_camera?.setZoomLevel(zoom).catchError((_) {}));
  }

  @override
  Widget build(BuildContext context) {
    if (_none) return widget.fallback(_why, _refused);
    final camera = _camera;
    final size = camera?.value.previewSize;
    return PopScope(
        canPop: !_endsFirst,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _stopRecording();
        },
        child: DarkSystemUi(
            child: Scaffold(
      backgroundColor: Colors.black,
      resizeToAvoidBottomInset: false,
      body: Stack(fit: StackFit.expand, children: [
        if (camera != null && size != null)
          GestureDetector(
            key: const ValueKey('story-camera-preview'),
            onScaleStart: (_) => _zoomAtStart = _zoom,
            onScaleUpdate: (pinch) {
              if (pinch.pointerCount > 1) _pinched(pinch.scale);
            },
            onDoubleTap: _flip,
            // All that is recorded, as the story will show it.
            child: ClipRect(
              child: FittedBox(
                child: SizedBox(
                    // The sensor is measured lying down.
                    width: size.shortestSide,
                    height: size.longestSide,
                    child: FilteredColours(
                        index: _filter, child: CameraPreview(camera))),
              ),
            ),
          )
        else
          const Center(
              child: CircularProgressIndicator(
                  color: Colors.white54, strokeWidth: 2)),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.x2),
            child: Column(children: [
              Row(children: [
                GlassIconButton(
                    icon: AppIcons.close,
                    onMedia: true,
                    tooltip: tr('Хаах'),
                    onTap: _endsFirst ? _stopRecording : widget.onClose),
                const Spacer(),
                if (_recording)
                  _Pill(
                      key: const ValueKey('story-camera-time'),
                      text: '0:${'${_recorded.inSeconds}'.padLeft(2, '0')}',
                      red: true)
                else if (_busy || widget.preparing)
                  _Pill(text: tr('Бэлдэж байна…')),
                const Spacer(),
                if (!_front)
                  GlassIconButton(
                      icon: _flash
                          ? Icons.flash_on_rounded
                          : Icons.flash_off_rounded,
                      onMedia: true,
                      tooltip: _flash ? tr('Флаш унтраах') : tr('Флаш асаах'),
                      onTap: _toggleFlash),
              ]),
              const Spacer(),
              if (_showFilters && !_recording)
                Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.x3),
                    child: VideoFilterStrip(
                        selected: _filter,
                        onDark: true,
                        onSelected: (i) => setState(() => _filter = i))),
              if (!_recording)
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  for (final video in const [false, true])
                    _Mode(
                        key: ValueKey(
                            video ? 'story-mode-video' : 'story-mode-photo'),
                        text: video ? tr('Бичлэг##Video') : tr('Зураг'),
                        chosen: _videoMode == video,
                        onTap: () => setState(() => _videoMode = video)),
                ]),
              const SizedBox(height: AppSpacing.x3),
              Row(children: [
                _Side(
                    key: const ValueKey('story-camera-gallery'),
                    icon: Icons.photo_library_outlined,
                    label: tr('Сан'),
                    onTap: _recording || _busy ? null : widget.onGallery),
                _Side(
                    key: const ValueKey('story-camera-filters'),
                    icon: Icons.auto_awesome_rounded,
                    label: 'Filter',
                    on: _showFilters || _filter != 0,
                    onTap: _recording
                        ? null
                        : () => setState(() => _showFilters = !_showFilters)),
                _shutter(),
                _Side(
                    key: const ValueKey('story-camera-flip'),
                    icon: Icons.cameraswitch_outlined,
                    label: tr('Эргүүлэх'),
                    onTap: _recording || _busy ? null : _flip),
                _Side(
                    key: const ValueKey('story-camera-text'),
                    icon: Icons.text_fields_rounded,
                    label: tr('Текст'),
                    onTap: _recording || _busy ? null : widget.onText),
              ]),
              const SizedBox(height: AppSpacing.x3),
              SizedBox(
                height: 44,
                child: _recording
                    ? null
                    : FittedBox(
                        fit: BoxFit.scaleDown, // large text on a small phone
                        child: Row(children: [
                            _Bottom(
                                key: const ValueKey('story-camera-live'),
                                icon: Icons.sensors_rounded,
                                label: 'Live',
                                onTap: _busy ? null : _goLive),
                            if (widget.onDrafts != null) ...[
                              const SizedBox(width: AppSpacing.x3),
                              _Bottom(
                                  key: const ValueKey('story-camera-drafts'),
                                  icon: Icons.inventory_2_outlined,
                                  label: tr('Ноорог'),
                                  onTap: _busy ? null : widget.onDrafts),
                            ],
                          ])),
              ),
            ]),
          ),
        ),
      ]),
    )));
  }

  Widget _shutter() {
    final video = _videoMode || _recording;
    return Semantics(
      button: true,
      label: _recording
          ? tr('Бичлэг зогсоох')
          : _videoMode
              ? tr('Бичлэг эхлүүлэх')
              : tr('Зураг авах'),
      excludeSemantics: true,
      onTap: _tapped,
      child: GestureDetector(
        key: const ValueKey('story-shutter'),
        onTap: _tapped,
        onLongPressStart: (_) => _record(),
        onLongPressEnd: (_) => _stopRecording(),
        child: SizedBox(
          width: 82,
          height: 82,
          child: Stack(alignment: Alignment.center, children: [
            SizedBox.expand(
                child: CircularProgressIndicator(
                    value: _recording
                        ? _recorded.inMilliseconds /
                            StoryCameraView.longest.inMilliseconds
                        : 0,
                    strokeWidth: 5,
                    color: Colors.redAccent,
                    backgroundColor: Colors.white)),
            AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: _recording ? 30 : 62,
                height: _recording ? 30 : 62,
                decoration: BoxDecoration(
                    color: video ? Colors.redAccent : Colors.white,
                    borderRadius: _recording ? AppRadii.smR : AppRadii.xlR)),
            if (_busy || widget.preparing)
              const CircularProgressIndicator(
                  color: Colors.black54, strokeWidth: 2),
          ]),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String text;
  final bool red;
  const _Pill({super.key, required this.text, this.red = false});
  @override
  Widget build(BuildContext context) => Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.x3, vertical: AppSpacing.x1),
      decoration: BoxDecoration(
          color: red ? Colors.redAccent : Colors.black45,
          borderRadius: AppRadii.pillR),
      child: Text(text,
          style: AppTextStyles.labelMd.copyWith(color: Colors.white)));
}

class _Mode extends StatelessWidget {
  final String text;
  final bool chosen;
  final VoidCallback onTap;
  const _Mode(
      {super.key,
      required this.text,
      required this.chosen,
      required this.onTap});
  @override
  Widget build(BuildContext context) => TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          backgroundColor: chosen ? Colors.white24 : Colors.black26,
          shape: const StadiumBorder()),
      child: Text(text,
          style: AppTextStyles.labelMd
              .copyWith(color: chosen ? Colors.white : Colors.white70)));
}

/// One of the round controls beside the shutter, with its name under it.
class _Side extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool on;
  final VoidCallback? onTap;
  const _Side(
      {super.key,
      required this.icon,
      required this.label,
      this.on = false,
      required this.onTap});
  @override
  Widget build(BuildContext context) => Expanded(
          child: Semantics(
        button: true,
        label: label,
        excludeSemantics: true,
        onTap: onTap,
        child: InkWell(
          onTap: onTap,
          borderRadius: AppRadii.mdR,
          child: SizedBox(
            width: double.infinity,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: on ? Colors.white : Colors.black45),
                  child: Icon(icon,
                      size: 22,
                      color: on
                          ? Colors.black
                          : onTap == null
                              ? Colors.white38
                              : Colors.white)),
              const SizedBox(height: AppSpacing.x1),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyles.labelSm.copyWith(color: Colors.white)),
            ]),
          ),
        ),
      ));
}

class _Bottom extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const _Bottom(
      {super.key,
      required this.icon,
      required this.label,
      required this.onTap});
  @override
  Widget build(BuildContext context) => TextButton.icon(
      onPressed: onTap,
      style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          backgroundColor: Colors.black45,
          shape: const StadiumBorder(),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x4)),
      icon: Icon(icon, size: 18),
      label: Text(label));
}
