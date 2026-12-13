import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import '../../../core/services/screen_awake.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../live/services/media_service.dart';
import '../services/call_kit.dart';
import '../services/call_sounds.dart';

/// Who is on the other end of a call, and which way it rings.
class CallArgs {
  final String callId, partnerId, partnerName;
  final String? partnerAvatar;
  final bool video, outgoing;

  /// Already answered on the system call screen (CallKit): join at once.
  final bool answered;
  const CallArgs(
      {required this.callId,
      required this.partnerId,
      required this.partnerName,
      this.partnerAvatar,
      required this.video,
      required this.outgoing,
      this.answered = false});
}

/// Connects to a LiveKit room. Replaced in tests, which have no WebRTC.
typedef RoomConnector = Future<lk.Room> Function(MediaGrant grant,
    {required bool camera, bool microphone});

Future<lk.Room> connectLiveKitRoom(MediaGrant grant,
    {required bool camera, bool microphone = true}) async {
  final room = lk.Room(
      roomOptions: const lk.RoomOptions(adaptiveStream: true, dynacast: true));
  await room.connect(grant.url, grant.token);
  // A call answered on the lock screen cannot use the camera (and may not
  // be allowed the microphone yet): it still connects, and they can be
  // turned on from the call screen.
  if (microphone) {
    try {
      await room.localParticipant?.setMicrophoneEnabled(true);
    } catch (_) {}
  }
  if (camera) {
    try {
      await room.localParticipant?.setCameraEnabled(true);
    } catch (_) {}
  }
  return room;
}

final roomConnectorProvider =
    Provider<RoomConnector>((_) => connectLiveKitRoom);

enum _Stage { ringingOut, ringingIn, connecting, connected, ended }

enum _Sound { ring, ringback }

/// Voice or video call, Instagram style: ringing, answer, talk, hang up.
class CallScreen extends ConsumerStatefulWidget {
  final CallArgs args;
  const CallScreen({super.key, required this.args});

  /// How many call screens are open; a second call does not ring over one.
  static int open = 0;

  /// Calls that have a call screen open now.
  static final openIds = <String>{};

  /// Ticks when a call screen closes, so chats reload their call history.
  static final history = ValueNotifier<int>(0);
  @override
  ConsumerState<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends ConsumerState<CallScreen>
    with WidgetsBindingObserver {
  static const ringFor = Duration(seconds: 45);
  late _Stage _stage =
      widget.args.outgoing ? _Stage.ringingOut : _Stage.ringingIn;
  String _endText = '';
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _events;
  StreamSubscription<CallInfo>? _watch;
  StreamSubscription<CallKitEvent>? _callKitEvents;

  /// The camera was turned off by hand (not because the app was away).
  bool _cameraOffByHand = false;
  Timer? _ringTimer, _clock;
  DateTime? _connectedAt;
  bool _micOn = true, _cameraOn = true, _speaker = false, _front = true;
  bool _closing = false, _busy = false;

  late final MediaService _media = ref.read(mediaServiceProvider);

  /// Read once: it is also needed while the screen is being disposed.
  late final CallKitChannel _callKit = ref.read(callKitProvider);
  late final CallSounds _sounds = ref.read(callSoundsProvider);
  late final ScreenAwake _awake = ref.read(screenAwakeProvider);

  /// The call sound playing now.
  _Sound? _sound;

  bool get _appActive =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    CallScreen.open++;
    CallScreen.openIds.add(widget.args.callId);
    WidgetsBinding.instance.addObserver(this);
    _media; // all read now, while ref is usable (dispose needs them)
    _callKit;
    _sounds;
    // Nobody touches the screen during a video call: it must not lock.
    if (widget.args.video) _awake.hold();
    _speaker = widget.args.video;
    _cameraOn = widget.args.video;
    _watch = _media
        .watchCall(widget.args.callId)
        .listen(_onCall, onError: (Object _) {});
    _callKitEvents = _callKit.events
        .where((event) => event.callId == widget.args.callId)
        .listen(_onCallKit);
    if (widget.args.answered) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _accept(viaCallKit: true));
    } else if (widget.args.outgoing) {
      _ringTimer = Timer(ringFor, () {
        if (_stage == _Stage.ringingOut) {
          _finish('Хариу өгсөнгүй', missed: true);
        }
      });
      _join();
    } else {
      HapticFeedback.heavyImpact();
      _ringTimer = Timer(ringFor, () {
        if (_stage == _Stage.ringingIn) _close('Дуудлага дууссан');
      });
    }
    _syncSound();
  }

  /// Rings while this screen rings in, and plays the ringing tone to the
  /// caller once the call's own audio is set up (the earpiece or speaker the
  /// call will use, not whatever the app played through before).
  void _syncSound() {
    final want = switch (_stage) {
      // Answered on the system call screen: that one rang, this one joins.
      _Stage.ringingIn when !widget.args.answered => _Sound.ring,
      _Stage.ringingOut when _room != null => _Sound.ringback,
      _ => null,
    };
    if (want == _sound) return;
    _sound = want;
    unawaited(switch (want) {
      _Sound.ring => _sounds.ring(),
      _Sound.ringback => _sounds.ringback(),
      null => _sounds.stop(),
    });
  }

  /// The system call screen answered, declined, hung up or muted this call.
  void _onCallKit(CallKitEvent event) {
    if (!mounted || _stage == _Stage.ended) return;
    switch (event) {
      case CallKitAnswered():
        if (_stage == _Stage.ringingIn) _accept(viaCallKit: true);
      case CallKitEnded():
        if (_stage == _Stage.ringingIn) {
          _decline();
        } else {
          _finish('Дуудлага дууслаа');
        }
      case CallKitMuted(:final muted):
        if (_micOn == muted) _toggleMic();
      case CallKitIncoming():
        // Rang here first: this screen answers, the system one goes away.
        if (_stage == _Stage.ringingIn) {
          unawaited(
              _callKit.end(widget.args.callId, reason: 'answeredElsewhere'));
        }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Answered on the lock screen: the camera comes on once the app is seen.
    if (state == AppLifecycleState.resumed &&
        widget.args.video &&
        !_cameraOn &&
        !_cameraOffByHand &&
        _room != null &&
        _stage == _Stage.connected) {
      _toggleCamera(byHand: false);
    }
  }

  void _onCall(CallInfo call) {
    if (!mounted || _stage == _Stage.ended) return;
    switch (call.status) {
      case 'accepted':
        if (widget.args.outgoing && _stage == _Stage.ringingOut) {
          _ringTimer?.cancel();
          _markConnected();
        }
      case 'declined':
        _close(widget.args.outgoing
            ? 'Дуудлагаас татгалзлаа'
            : 'Дуудлага дууссан');
      case 'cancelled':
        _close('Дуудлага цуцлагдлаа');
      case 'missed':
        _close('Хариу өгсөнгүй');
      case 'ended':
        _close('Дуудлага дууслаа');
    }
  }

  void _markConnected() {
    setState(() {
      _stage = _Stage.connected;
      _connectedAt = DateTime.now();
    });
    _clock?.cancel();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    _syncSound();
  }

  Future<void> _join() async {
    try {
      final grant = await _media.grant('call', widget.args.callId);
      if (!mounted || _stage == _Stage.ended) return;
      final camera = widget.args.video && _appActive;
      if (!camera && _cameraOn) setState(() => _cameraOn = false);
      final room = await ref.read(roomConnectorProvider)(grant, camera: camera);
      if (!mounted || _stage == _Stage.ended) {
        await room.disconnect();
        await room.dispose();
        return;
      }
      _room = room;
      room.addListener(_onRoom);
      _events = room.createListener()
        ..on<lk.ParticipantDisconnectedEvent>((event) {
          if (event.participant.identity == widget.args.partnerId &&
              _stage == _Stage.connected) {
            _finish('Дуудлага дууслаа');
          }
        })
        ..on<lk.RoomDisconnectedEvent>((_) {
          if (_stage != _Stage.ended) _close('Холболт тасарлаа');
        });
      await lk.Hardware.instance.setSpeakerphoneOn(_speaker);
      if (!widget.args.outgoing) _markConnected();
      _syncSound();
      if (mounted) setState(() {});
    } catch (error) {
      if (!mounted) return;
      _finish(error is MediaFailure ? error.message : 'Холбогдож чадсангүй');
    }
  }

  void _onRoom() {
    if (mounted) setState(() {});
  }

  Future<void> _accept({bool viaCallKit = false}) async {
    if (_busy || _stage == _Stage.ended) return;
    setState(() {
      _busy = true;
      _stage = _Stage.connecting;
    });
    _syncSound();
    _ringTimer?.cancel();
    // Answered here: the system call screen (if it also rang) goes away.
    if (!viaCallKit) {
      unawaited(_callKit.end(widget.args.callId, reason: 'answeredElsewhere'));
    }
    try {
      await _media.answerCall(widget.args.callId, accept: true);
      await _join();
    } catch (error) {
      _close(error is MediaFailure ? error.message : 'Холбогдож чадсангүй');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _decline() async {
    if (_busy) return;
    _busy = true;
    // Quiet at once, not when the server has heard.
    if (_sound != null) {
      _sound = null;
      unawaited(_sounds.stop());
    }
    try {
      await _media.answerCall(widget.args.callId, accept: false);
    } catch (_) {}
    _close('Дуудлагаас татгалзлаа');
  }

  /// Ends the call on the server, then closes.
  Future<void> _finish(String text, {bool missed = false}) async {
    if (_stage == _Stage.ended) return;
    unawaited(_media
        .endCall(widget.args.callId, missed: missed)
        .catchError((Object _) {}));
    _close(text);
  }

  void _close(String text) {
    if (!mounted || _closing) return;
    _closing = true;
    unawaited(_callKit.end(widget.args.callId));
    _ringTimer?.cancel();
    _clock?.cancel();
    setState(() {
      _stage = _Stage.ended;
      _endText = text;
    });
    _syncSound();
    _leaveRoom();
    Future.delayed(const Duration(milliseconds: 1400), () {
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
    });
  }

  void _leaveRoom() {
    final room = _room;
    _room = null;
    _events?.dispose();
    _events = null;
    if (room != null) {
      room.removeListener(_onRoom);
      unawaited(room.disconnect().then((_) => room.dispose()));
    }
  }

  @override
  void dispose() {
    CallScreen.open--;
    CallScreen.openIds.remove(widget.args.callId);
    CallScreen.history.value++;
    WidgetsBinding.instance.removeObserver(this);
    _callKitEvents?.cancel();
    unawaited(_callKit.end(widget.args.callId));
    if (_sound != null) unawaited(_sounds.stop());
    if (widget.args.video) _awake.release();
    _ringTimer?.cancel();
    _clock?.cancel();
    _watch?.cancel();
    if (_stage != _Stage.ended) {
      unawaited(_media.endCall(widget.args.callId).catchError((Object _) {}));
    }
    _leaveRoom();
    super.dispose();
  }

  lk.VideoTrack? _video(lk.Participant? participant) {
    if (participant == null) return null;
    for (final publication in participant.videoTrackPublications) {
      final track = publication.track;
      if (track is lk.VideoTrack && !publication.muted) return track;
    }
    return null;
  }

  lk.Participant? get _partner => _room?.remoteParticipants.values
      .where((p) => p.identity == widget.args.partnerId)
      .firstOrNull;

  String get _status => switch (_stage) {
        _Stage.ringingOut => 'Дуудаж байна…',
        _Stage.ringingIn => widget.args.video
            ? 'Видео дуудлага ирж байна'
            : 'Дуут дуудлага ирж байна',
        _Stage.connecting => 'Холбогдож байна…',
        _Stage.connected => _elapsed(),
        _Stage.ended => _endText,
      };

  String _elapsed() {
    final since = _connectedAt;
    if (since == null) return '';
    final d = DateTime.now().difference(since);
    String two(int n) => n.toString().padLeft(2, '0');
    return d.inHours > 0
        ? '${d.inHours}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}'
        : '${two(d.inMinutes)}:${two(d.inSeconds % 60)}';
  }

  Future<void> _toggleMic() async {
    final on = !_micOn;
    setState(() => _micOn = on);
    try {
      await _room?.localParticipant?.setMicrophoneEnabled(on);
    } catch (_) {
      if (mounted) setState(() => _micOn = false);
    }
  }

  Future<void> _toggleCamera({bool byHand = true}) async {
    final on = !_cameraOn;
    if (byHand) _cameraOffByHand = !on;
    setState(() => _cameraOn = on);
    try {
      await _room?.localParticipant?.setCameraEnabled(on);
    } catch (_) {
      if (mounted) setState(() => _cameraOn = false);
    }
  }

  Future<void> _flip() async {
    final track = _video(_room?.localParticipant);
    if (track is! lk.LocalVideoTrack) return;
    _front = !_front;
    await track.setCameraPosition(
        _front ? lk.CameraPosition.front : lk.CameraPosition.back);
    if (mounted) setState(() {});
  }

  Future<void> _toggleSpeaker() async {
    final on = !_speaker;
    setState(() => _speaker = on);
    await lk.Hardware.instance.setSpeakerphoneOn(on);
  }

  @override
  Widget build(BuildContext context) {
    final remote = _video(_partner);
    final local = _cameraOn ? _video(_room?.localParticipant) : null;
    final showVideo = widget.args.video && remote != null;
    return PopScope(
      canPop: _stage == _Stage.ended,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(fit: StackFit.expand, children: [
          if (showVideo)
            lk.VideoTrackRenderer(remote, fit: lk.VideoViewFit.cover)
          else
            const DecoratedBox(
                decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xFF2C1758), Color(0xFF0B0A12)]))),
          SafeArea(
            child: Column(children: [
              const SizedBox(height: 24),
              if (!showVideo) ...[
                AppAvatar(
                    imageUrl: widget.args.partnerAvatar,
                    initial: widget.args.partnerName.isEmpty
                        ? '?'
                        : widget.args.partnerName[0].toUpperCase(),
                    size: 112),
                const SizedBox(height: 18),
              ],
              Text(widget.args.partnerName,
                  key: const ValueKey('call-partner'),
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      shadows: [Shadow(blurRadius: 8, color: Colors.black54)])),
              const SizedBox(height: 6),
              Text(_status,
                  key: const ValueKey('call-status'),
                  style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 16,
                      shadows: [Shadow(blurRadius: 8, color: Colors.black54)])),
              const Spacer(),
              if (_stage == _Stage.ringingIn)
                Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _RoundButton(
                          key: const ValueKey('call-decline'),
                          icon: Icons.call_end_rounded,
                          color: AppColors.error,
                          label: 'Татгалзах',
                          onTap: _decline),
                      _RoundButton(
                          key: const ValueKey('call-accept'),
                          icon: widget.args.video
                              ? Icons.videocam_rounded
                              : Icons.call_rounded,
                          color: const Color(0xFF2BB673),
                          label: 'Хүлээн авах',
                          onTap: _accept),
                    ])
              else if (_stage != _Stage.ended)
                Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 18,
                    runSpacing: 14,
                    children: [
                      _RoundButton(
                          key: const ValueKey('call-mic'),
                          icon: _micOn
                              ? Icons.mic_rounded
                              : Icons.mic_off_rounded,
                          label: _micOn ? 'Дуу' : 'Дуугүй',
                          onTap: _toggleMic),
                      _RoundButton(
                          key: const ValueKey('call-speaker'),
                          icon: _speaker
                              ? Icons.volume_up_rounded
                              : Icons.hearing_rounded,
                          label: _speaker ? 'Чанга' : 'Чихэвч',
                          onTap: _toggleSpeaker),
                      if (widget.args.video) ...[
                        _RoundButton(
                            key: const ValueKey('call-camera'),
                            icon: _cameraOn
                                ? Icons.videocam_rounded
                                : Icons.videocam_off_rounded,
                            label: 'Камер',
                            onTap: _toggleCamera),
                        _RoundButton(
                            key: const ValueKey('call-flip'),
                            icon: Icons.cameraswitch_rounded,
                            label: 'Эргүүлэх',
                            onTap: _flip),
                      ],
                      _RoundButton(
                          key: const ValueKey('call-end'),
                          icon: Icons.call_end_rounded,
                          color: AppColors.error,
                          label: 'Таслах',
                          onTap: () => _finish('Дуудлага дууслаа')),
                    ]),
              const SizedBox(height: 36),
            ]),
          ),
          if (local != null && _stage != _Stage.ended)
            Positioned(
                top: MediaQuery.paddingOf(context).top + 12,
                right: 14,
                width: 110,
                height: 160,
                child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppRadii.md),
                    child: lk.VideoTrackRenderer(local,
                        fit: lk.VideoViewFit.cover))),
        ]),
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? color;
  final VoidCallback onTap;
  const _RoundButton(
      {super.key,
      required this.icon,
      required this.label,
      this.color,
      required this.onTap});

  @override
  Widget build(BuildContext context) =>
      Column(mainAxisSize: MainAxisSize.min, children: [
        Material(
          color: color ?? Colors.white.withValues(alpha: 0.16),
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
                width: 64,
                height: 64,
                child: Icon(icon, color: Colors.white, size: 30)),
          ),
        ),
        const SizedBox(height: 6),
        Text(label,
            style: const TextStyle(color: Colors.white70, fontSize: 12)),
      ]);
}
