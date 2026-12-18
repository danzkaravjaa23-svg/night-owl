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
import '../../auth/providers/auth_provider.dart';
import '../../calls/services/camera_switch.dart';
import '../services/media_service.dart';
import '../widgets/live_comments.dart';

/// Opens the phone's camera for the preview. Replaced in tests.
typedef CameraOpener = Future<lk.LocalVideoTrack> Function(
    {required bool front});

Future<lk.LocalVideoTrack> openCamera({required bool front}) =>
    lk.LocalVideoTrack.createCameraTrack(lk.CameraCaptureOptions(
        cameraPosition:
            front ? lk.CameraPosition.front : lk.CameraPosition.back));

final cameraOpenerProvider = Provider<CameraOpener>((_) => openCamera);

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
  @override
  ConsumerState<GoLiveScreen> createState() => _GoLiveScreenState();
}

class _GoLiveScreenState extends ConsumerState<GoLiveScreen> {
  _Stage _stage = _Stage.checking;
  int _followers = 0, _viewers = 0, _peak = 0;
  String? _error, _liveId;
  bool _front = true;
  lk.LocalVideoTrack? _camera;
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _events;
  Timer? _beat;

  /// Read once: they are also needed while the screen is being disposed,
  /// when `ref` no longer answers.
  late final MediaService _media = ref.read(mediaServiceProvider);
  late final ScreenAwake _awake = ref.read(screenAwakeProvider);

  @override
  void initState() {
    super.initState();
    // The host's screen must not lock: that would stop the camera.
    _awake.hold();
    _media;
    _check();
  }

  Future<void> _check() async {
    final me = ref.read(sessionUserIdProvider);
    if (me == null) {
      setState(() {
        _stage = _Stage.notAllowed;
        _error = 'Нэвтэрнэ үү.';
      });
      return;
    }
    try {
      if (!await _media.canGoLive()) {
        final followers = await _media.followerCount(me);
        if (!mounted) return;
        setState(() {
          _followers = followers;
          _stage = _Stage.notAllowed;
        });
        return;
      }
      await _openCamera();
      if (mounted) setState(() => _stage = _Stage.preview);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.notAllowed;
        _error = error is MediaFailure ? error.message : 'Шалгаж чадсангүй.';
      });
    }
  }

  Future<void> _openCamera() async {
    try {
      final old = _camera;
      final opened = await ref.read(cameraOpenerProvider)(front: _front);
      if (!mounted) {
        // Left while the camera was opening: nobody would close it, and it
        // would stay on behind the app.
        await opened.stop();
        return;
      }
      _camera = opened;
      await old?.stop();
      _error = null;
    } catch (_) {
      _error = 'Камер нээж чадсангүй. Тохиргоонд камер, микрофоны '
          'зөвшөөрлийг шалгана уу.';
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
    if (camera == null || _stage != _Stage.preview) return;
    setState(() {
      _stage = _Stage.starting;
      _error = null;
    });
    lk.Room? room;
    try {
      final id = await _media.startLive();
      _liveId = id;
      // Left meanwhile: nobody would end this live any more.
      if (!mounted) return _abandon(room);
      final grant = await _media.grant('live_host', id);
      if (!mounted) return _abandon(room);
      room = await ref.read(liveRoomOpenerProvider)(grant, camera);
      if (!mounted) return _abandon(room);
      _room = room;
      room.addListener(_onRoom);
      // The connection was lost for good, or the live was closed elsewhere.
      _events = room.createListener()
        ..on<lk.RoomDisconnectedEvent>((_) => _end());
      _beat = Timer.periodic(const Duration(seconds: 15), (_) => _heartbeat());
      setState(() => _stage = _Stage.live);
    } catch (error) {
      _abandon(room);
      if (!mounted) return;
      setState(() {
        _stage = _Stage.preview;
        _error = error is MediaFailure
            ? error.message
            : 'Live эхлүүлж чадсангүй. Дахин оролдоно уу.';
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
                title: const Text('Live-аа дуусгах уу?'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('Үргэлжлүүлэх')),
                  // Буцаалтгүй үйлдлийн баталгаажуулалт — dangerFill дээр
                  // цагаан (DS-03).
                  FilledButton(
                      key: const ValueKey('live-end-confirm'),
                      onPressed: () => Navigator.pop(dialog, true),
                      style: FilledButton.styleFrom(
                          backgroundColor: AppColors.dangerFill,
                          foregroundColor: Colors.white),
                      child: const Text('Дуусгах')),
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
    _beat?.cancel();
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
    final camera = _camera;
    final body = switch (_stage) {
      // White on the black page, as on the viewer's side: the theme's accent
      // is the dark one in the light theme.
      _Stage.checking =>
        const Center(child: CircularProgressIndicator(color: Colors.white)),
      _Stage.notAllowed => _message(
          Icons.videocam_off_outlined,
          _error ?? 'Live хийхэд 100 дагагч хэрэгтэй',
          _error != null
              ? ''
              : 'Танд одоо $_followers дагагч байна. 100 хүрмэгц live хийх '
                  'боломжтой болно.'),
      _Stage.ended => _message(Icons.check_circle_outline, 'Live дууслаа',
          'Хамгийн олондоо $_peak хүн зэрэг үзсэн.',
          action: FilledButton(onPressed: _close, child: const Text('Хаах'))),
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
                  : _message(Icons.no_photography_outlined, 'Камер алга',
                      _error ?? '')),
          if (_stage == _Stage.live)
            Positioned(
                left: 14,
                right: 80,
                bottom: MediaQuery.paddingOf(context).bottom + 12,
                child: LiveComments(liveId: _liveIdOrEmpty)),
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
                const Text(
                    'Таныг дагадаг хүмүүсийн story мөрөнд LIVE гэж харагдана.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white70)),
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
                          ? 'Эхлүүлж байна…'
                          : 'Live эхлүүлэх')),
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
                        tooltip: 'Хаах',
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
                          tooltip: 'Камер эргүүлэх',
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
