import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import '../../../core/router/app_router.dart';
import '../../../core/services/screen_awake.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../auth/providers/auth_provider.dart';
import '../../calls/screens/call_screen.dart' show callLayerProvider;
import '../../calls/services/camera_switch.dart';
import '../services/media_service.dart';
import '../widgets/live_comments.dart';
import '../../../core/l10n/tr.dart';

/// Opens the phone's camera for the preview. Replaced in tests.
typedef CameraOpener = Future<lk.LocalVideoTrack> Function(
    {required bool front});

Future<lk.LocalVideoTrack> openCamera({required bool front}) =>
    lk.LocalVideoTrack.createCameraTrack(lk.CameraCaptureOptions(
        cameraPosition:
            front ? lk.CameraPosition.front : lk.CameraPosition.back));

final cameraOpenerProvider = Provider<CameraOpener>((_) => openCamera);

/// Asks for the microphone and lets it go again; throws when it is refused.
Future<void> askMicrophone() async {
  final track = await lk.LocalAudioTrack.create();
  await track.stop();
}

/// Replaced in tests, which have no WebRTC.
final microphoneAskerProvider =
    Provider<Future<void> Function()>((_) => askMicrophone);

/// Connects the host and sends [camera] and the microphone. Replaced in tests.
typedef LiveRoomOpener = Future<lk.Room> Function(
    MediaGrant grant, lk.LocalVideoTrack camera);

Future<lk.Room> openLiveRoom(
    MediaGrant grant, lk.LocalVideoTrack camera) async {
  final room = lk.Room(
      roomOptions: const lk.RoomOptions(adaptiveStream: true, dynacast: true));
  try {
    await room.connect(grant.url, grant.token);
    await room.localParticipant?.publishVideoTrack(camera);
    await room.localParticipant?.setMicrophoneEnabled(true);
    return room;
  } catch (_) {
    unawaited(room.disconnect().then((_) => room.dispose()));
    rethrow;
  }
}

final liveRoomOpenerProvider = Provider<LiveRoomOpener>((_) => openLiveRoom);

/// Draws what the camera sees. Replaced in tests, which have no camera.
typedef CameraView = Widget Function(lk.VideoTrack camera,
    {required bool mirror});

final cameraViewProvider = Provider<CameraView>((_) =>
    (camera, {required mirror}) => lk.VideoTrackRenderer(camera,
        fit: lk.VideoViewFit.cover,
        mirrorMode: mirror
            ? lk.VideoViewMirrorMode.mirror
            : lk.VideoViewMirrorMode.off));

enum _Stage { checking, notAllowed, preview, starting, live, ended }

/// Going live (accounts with 100+ followers; the server checks too).
class GoLiveScreen extends ConsumerStatefulWidget {
  const GoLiveScreen({super.key});

  /// The screens whose live is on: no call rings in the app then.
  static final onAir = <Object>{};
  @override
  ConsumerState<GoLiveScreen> createState() => _GoLiveScreenState();
}

class _GoLiveScreenState extends ConsumerState<GoLiveScreen>
    with WidgetsBindingObserver {
  /// How long a live waits for a host who left the app.
  static const awayFor = Duration(minutes: 1);
  _Stage _stage = _Stage.checking;
  int _followers = 0, _viewers = 0, _peak = 0;
  String? _error, _liveId;

  /// The microphone was refused: the way to the settings stands under the words.
  bool _micRefused = false;
  bool _front = true;
  lk.LocalVideoTrack? _camera;
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _events;
  Timer? _beat, _awayTimer;

  /// Since when the host is in another app, or the screen is dark.
  DateTime? _awaySince;

  /// Read once: they are also needed while the screen is being disposed,
  /// when `ref` no longer answers.
  late final MediaService _media = ref.read(mediaServiceProvider);
  late final ScreenAwake _awake = ref.read(screenAwakeProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // The host's screen must not lock: that would stop the camera.
    _awake.hold();
    _media;
    _check();
  }

  /// Still at it: the screen was not left, and no call came in between.
  bool _still(_Stage stage) => mounted && _stage == stage;

  /// A call and a live never run together: both want the camera and the
  /// microphone, and the viewers must not hear the call.
  void _giveWay() {
    if (GoLiveScreen.onAir.contains(this)) {
      _end();
    } else if (_stage != _Stage.ended) {
      unawaited(_camera?.stop());
      _camera = null;
      _check();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final since = _awaySince;
    if (state == AppLifecycleState.paused && since == null) {
      _awaySince = DateTime.now();
      if (_stage == _Stage.live) _leftApp();
    } else if (state == AppLifecycleState.resumed && since != null) {
      final away = DateTime.now().difference(since);
      _awaySince = null;
      _awayTimer?.cancel();
      if (_stage != _Stage.live) return;
      // The phone may have stopped the app, and the timer with it.
      if (away < awayFor) {
        unawaited(_send(true));
      } else {
        _end();
      }
    }
  }

  /// The host is not seen or heard from another app, and does not stay live
  /// there.
  void _leftApp() {
    _awayTimer = Timer(awayFor, _end);
    unawaited(_send(false));
  }

  /// Sends the sound and the picture, or neither.
  Future<void> _send(bool on) async {
    final me = _room?.localParticipant;
    try {
      await me?.setMicrophoneEnabled(on);
    } catch (_) {}
    try {
      await me?.setCameraEnabled(on);
    } catch (_) {}
  }

  Future<void> _check() async {
    final calling = ref.read(callLayerProvider) != null;
    setState(() {
      _stage = calling ? _Stage.notAllowed : _Stage.checking;
      _error = calling ? tr('Дуудлагын үеэр live хийх боломжгүй.') : null;
    });
    if (calling) return; // Checked again once the call is over.
    final me = ref.read(sessionUserIdProvider);
    if (me == null) {
      setState(() {
        _stage = _Stage.notAllowed;
        _error = tr('Нэвтэрнэ үү.');
      });
      return;
    }
    try {
      if (!await _media.canGoLive()) {
        final followers = await _media.followerCount(me);
        if (!_still(_Stage.checking)) return;
        setState(() {
          _followers = followers;
          _stage = _Stage.notAllowed;
        });
        return;
      }
      await _openCamera();
      if (_still(_Stage.checking)) setState(() => _stage = _Stage.preview);
    } catch (error) {
      if (!_still(_Stage.checking)) return;
      setState(() {
        _stage = _Stage.notAllowed;
        _error = error is MediaFailure ? error.message : tr('Шалгаж чадсангүй.');
      });
    }
  }

  Future<void> _openCamera() async {
    try {
      final opened = await ref.read(cameraOpenerProvider)(front: _front);
      if (!mounted || ref.read(callLayerProvider) != null) {
        // Left, or a call came in, while the camera was opening: nobody would
        // close it, and it would stay on behind the app.
        await opened.stop();
        return;
      }
      final old = _camera;
      _camera = opened;
      await old?.stop();
      _error = null;
    } catch (_) {
      _error = tr('Камер нээж чадсангүй. Тохиргоонд камер, микрофоны '
          'зөвшөөрлийг шалгана уу.');
    }
  }

  // One turn at a time. A second tap while the camera was still turning
  // opened another camera on top of it, and the first was never closed.
  bool _flipping = false;

  Future<void> _flip() async {
    if (_flipping) return;
    _flipping = true;
    try {
      final camera = _camera;
      if (camera != null && _stage == _Stage.live) {
        // Mirrored only once the front camera delivers, not before.
        final front = !_front;
        await switchCameraTo(camera, front: front);
        _front = front;
      } else {
        _front = !_front;
        await _openCamera();
      }
    } finally {
      _flipping = false;
    }
    if (mounted) setState(() {});
  }

  Future<void> _start() async {
    final camera = _camera;
    // A camera that is just being turned is stopped a moment later.
    if (camera == null || _flipping || _stage != _Stage.preview) return;
    setState(() {
      _stage = _Stage.starting;
      _error = null;
      _micRefused = false;
    });
    try {
      // First of all: there is no live without it, and the server tells the
      // followers as soon as one starts.
      await ref.read(microphoneAskerProvider)();
    } catch (_) {
      if (!_still(_Stage.starting)) return;
      setState(() {
        _stage = _Stage.preview;
        _error = tr('Микрофон асаж чадсангүй. Тохиргоонд микрофоны '
            'зөвшөөрлийг шалгана уу.');
        _micRefused = true;
      });
      return;
    }
    if (!_still(_Stage.starting)) return;
    GoLiveScreen.onAir.add(this);
    lk.Room? room;
    try {
      final id = await _media.startLive();
      _liveId = id;
      // Left meanwhile: nobody would end this live any more.
      if (!_still(_Stage.starting)) return _abandon(room);
      final grant = await _media.grant('live_host', id);
      if (!_still(_Stage.starting)) return _abandon(room);
      room = await ref.read(liveRoomOpenerProvider)(grant, camera);
      if (!_still(_Stage.starting)) return _abandon(room);
      _room = room;
      room.addListener(_onRoom);
      // The connection was lost for good, or the live was closed elsewhere.
      _events = room.createListener()
        ..on<lk.RoomDisconnectedEvent>((_) => _end());
      _beat = Timer.periodic(const Duration(seconds: 15), (_) => _heartbeat());
      setState(() => _stage = _Stage.live);
      if (_awaySince != null) _leftApp();
    } catch (error) {
      _abandon(room);
      if (!_still(_Stage.starting)) return;
      GoLiveScreen.onAir.remove(this);
      // A room that fails stops the camera it was given.
      await _openCamera();
      if (!_still(_Stage.starting)) return;
      setState(() {
        _stage = _Stage.preview;
        _error ??= error is MediaFailure
            ? error.message
            : tr('Live эхлүүлж чадсангүй. Дахин оролдоно уу.');
      });
    }
  }

  /// Ends a live that did not get going, for everyone.
  void _abandon(lk.Room? room) {
    final id = _liveId;
    _liveId = null;
    if (id != null) unawaited(_media.endLive(id).catchError((Object _) {}));
    if (room != null) unawaited(_closeRoom(room));
  }

  static Future<void> _closeRoom(lk.Room room) async {
    try {
      await room.disconnect();
      await room.dispose();
    } catch (_) {} // it is gone either way
  }

  void _onRoom() {
    final room = _room;
    if (room == null || !mounted) return;
    setState(() {
      _viewers = room.remoteParticipants.length;
      _peak = math.max(_peak, _viewers);
    });
  }

  Future<void> _heartbeat() async {
    final id = _liveId;
    if (id == null) return;
    try {
      // false: the live was ended elsewhere (or the 100 followers rule).
      if (!await _media.heartbeat(id, _viewers)) _end();
    } catch (_) {}
  }

  Future<bool> _confirmEnd() async =>
      await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
                title: Text(tr('Live-аа дуусгах уу?')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: Text(tr('Үргэлжлүүлэх##Keep going'))),
                  // Буцаалтгүй үйлдлийн баталгаажуулалт — dangerFill дээр
                  // цагаан (DS-03).
                  FilledButton(
                      key: const ValueKey('live-end-confirm'),
                      onPressed: () => Navigator.pop(dialog, true),
                      style: FilledButton.styleFrom(
                          backgroundColor: AppColors.dangerFill,
                          foregroundColor: Colors.white),
                      child: Text(tr('Дуусгах'))),
                ],
              )) ==
      true;

  Future<void> _end() async {
    if (_stage == _Stage.ended) return;
    if (mounted) setState(() => _stage = _Stage.ended);
    await _tearDown();
  }

  /// Closes the live, the connection and the camera.
  Future<void> _tearDown() async {
    GoLiveScreen.onAir.remove(this);
    _beat?.cancel();
    _awayTimer?.cancel();
    final events = _events, room = _room, camera = _camera;
    _events = null;
    _room = null;
    _camera = null;
    room?.removeListener(_onRoom);
    unawaited(events?.dispose());
    _abandon(room);
    await camera?.stop();
  }

  void _close() =>
      context.canPop() ? context.pop() : context.go(AppRoutes.feed);

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _awake.release();
    unawaited(_tearDown());
    super.dispose();
  }

  Widget _message(IconData icon, String title, String text, {Widget? action}) =>
      Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, color: Colors.white70, size: 64),
            const SizedBox(height: 16),
            Text(title,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Text(text,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 15)),
            if (action != null) ...[const SizedBox(height: 20), action],
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    ref.listen(callLayerProvider, (before, call) {
      if (call == null) {
        if (_stage == _Stage.notAllowed) _check();
      } else if (before == null) {
        _giveWay();
      }
    });
    final camera = _camera;
    final body = switch (_stage) {
      // White on the black page, as on the viewer's side: the theme's accent
      // is the dark one in the light theme.
      _Stage.checking =>
        const Center(child: CircularProgressIndicator(color: Colors.white)),
      _Stage.notAllowed => _message(
          Icons.videocam_off_outlined,
          _error ?? tr('Live хийхэд 100 дагагч хэрэгтэй'),
          _error != null
              ? ''
              : tr('Танд одоо {0} дагагч байна. 100 хүрмэгц live хийх '
                  'боломжтой болно.', [_followers])),
      _Stage.ended => _message(Icons.check_circle_outline, tr('Live дууслаа'),
          tr('Хамгийн олондоо {0} хүн зэрэг үзсэн.', [_peak]),
          action: FilledButton(onPressed: _close, child: Text(tr('Хаах')))),
      _ => Stack(fit: StackFit.expand, children: [
          // The picture keeps the whole screen when the keyboard comes up,
          // and the keyboard covers its foot. Laid out in what the keyboard
          // leaves, it jumped up each time a comment was begun.
          Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: MediaQuery.sizeOf(context).height,
              child: camera != null
                  ? ref.watch(cameraViewProvider)(camera, mirror: _front)
                  : _message(Icons.no_photography_outlined, tr('Камер алга'),
                      _error ?? '',
                      action:
                          _error == null ? null : const PhoneSettingsButton())),
          if (_stage == _Stage.live)
            Positioned(
                left: 14,
                right: 14,
                bottom: MediaQuery.paddingOf(context).bottom + 12,
                child: LiveComments(liveId: _liveIdOrEmpty, mine: true)),
          if (_stage != _Stage.live)
            Positioned(
              left: 24,
              right: 24,
              bottom: MediaQuery.paddingOf(context).bottom + 28,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (_error != null && camera != null)
                  Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(_error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white))),
                if (_micRefused) const PhoneSettingsButton(),
                Text(
                    tr('Таныг дагадаг хүмүүсийн story мөрөнд LIVE гэж харагдана.'),
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70)),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: FilledButton.icon(
                      key: const ValueKey('live-start'),
                      style: FilledButton.styleFrom(
                          backgroundColor: AppColors.dangerFill,
                          foregroundColor: Colors.white),
                      onPressed: camera == null || _stage == _Stage.starting
                          ? null
                          : _start,
                      icon: _stage == _Stage.starting
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.sensors_rounded),
                      label: Text(_stage == _Stage.starting
                          ? tr('Эхлүүлж байна…')
                          : tr('Live эхлүүлэх'))),
                ),
              ]),
            ),
        ]),
    };
    return PopScope(
      canPop: _stage != _Stage.live,
      onPopInvokedWithResult: (popped, _) async {
        if (!popped && _stage == _Stage.live && await _confirmEnd()) {
          await _end();
        }
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(fit: StackFit.expand, children: [
          body,
          Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: Row(children: [
                    IconButton(
                        tooltip: tr('Хаах'),
                        onPressed: () async {
                          if (_stage == _Stage.live) {
                            if (await _confirmEnd()) await _end();
                          } else {
                            _close();
                          }
                        },
                        icon: const Icon(AppIcons.close,
                            color: Colors.white, size: 30)),
                    const Spacer(),
                    if (_stage == _Stage.live) ...[
                      Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                              color: AppColors.dangerFill,
                              borderRadius: BorderRadius.circular(6)),
                          child: const Text('LIVE',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w800))),
                      const SizedBox(width: 8),
                      Container(
                          key: const ValueKey('live-viewers'),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                              color: Colors.black45,
                              borderRadius: BorderRadius.circular(6)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            const Icon(Icons.visibility_outlined,
                                color: Colors.white, size: 16),
                            const SizedBox(width: 4),
                            Text('$_viewers',
                                style: const TextStyle(color: Colors.white)),
                          ])),
                      const SizedBox(width: 8),
                    ],
                    if (_stage == _Stage.preview || _stage == _Stage.live)
                      IconButton(
                          tooltip: tr('Камер эргүүлэх'),
                          onPressed: _flip,
                          icon: const Icon(Icons.cameraswitch_rounded,
                              color: Colors.white)),
                  ]),
                ),
              )),
        ]),
      ),
    );
  }

  String get _liveIdOrEmpty => _liveId ?? '';
}
