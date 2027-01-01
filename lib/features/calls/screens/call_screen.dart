import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import '../../../core/services/screen_awake.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/keyboard_dismiss_area.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../live/services/media_service.dart';
import '../services/call_kit.dart';
import '../services/call_notice.dart';
import '../services/call_sounds.dart';
import '../services/call_video_filters.dart';
import '../services/camera_switch.dart';
import '../../../core/l10n/tr.dart';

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

/// The call on screen now, and whether it is the small window in a corner.
class ActiveCall {
  final CallArgs args;
  final bool small;

  /// Rings here and is not answered yet: it cannot be made small.
  final bool ringingIn;
  const ActiveCall(this.args, {this.small = false, this.ringingIn = false});
}

/// A call is shown above the whole app, not as a page (CallLayer): it can be
/// made a small window while the app is used under it, and changing tabs or
/// pages never ends it.
class CallLayerController extends StateNotifier<ActiveCall?> {
  CallLayerController() : super(null);

  /// A call is being placed: the server has not answered yet.
  bool starting = false;

  /// Shows [args] full screen. False when a call is on screen already: that
  /// one stays.
  bool open(CallArgs args) {
    if (state != null) return false;
    state = ActiveCall(args, ringingIn: !args.outgoing && !args.answered);
    return true;
  }

  /// The call that rang in was answered here.
  void answered(String callId) {
    final call = state;
    if (call != null && call.ringingIn && call.args.callId == callId) {
      state = ActiveCall(call.args);
    }
  }

  /// Makes the call the small window, or full screen again.
  void setSmall(String callId, bool small) {
    final call = state;
    if (call != null && call.args.callId == callId && call.small != small) {
      state = ActiveCall(call.args, small: small, ringingIn: call.ringingIn);
    }
  }

  /// The call is over: its screen goes away.
  void close(String callId) {
    if (state?.args.callId == callId) state = null;
  }
}

final callLayerProvider =
    StateNotifierProvider<CallLayerController, ActiveCall?>(
        (_) => CallLayerController());

/// On Android LiveKit has one sound session for the whole app and ends it with
/// every room that closes, whoever is in another one by then: the next live, or
/// a call, went on almost without sound. The app keeps it itself, from the
/// first room to the last.
class RoomSound {
  final Future<void> Function() start, stop;
  RoomSound({required this.start, required this.stop});
  final _rooms = <lk.Room>{};

  Future<void> hold(lk.Room room) {
    _rooms.add(room);
    room.onDispose(() async {
      _rooms.remove(room);
      if (_rooms.isEmpty) await stop();
    });
    return start();
  }
}

final _sound = RoomSound(start: () {
  final phone = lk.AudioManager.instance;
  // ignore: experimental_member_use
  return phone.setAudioSessionOptions(phone.options);
}, stop: () {
  // ignore: experimental_member_use
  return lk.AudioManager.instance.deactivateAudioSession();
});

/// Joins a room. Whoever gets it has to dispose of it.
Future<lk.Room> openRoom(MediaGrant grant) async {
  final room = lk.Room(
      roomOptions: const lk.RoomOptions(adaptiveStream: true, dynacast: true));
  try {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      await _sound.hold(room);
    }
    // Longer than anything LiveKit waits for itself; without it a server that
    // says nothing would keep the room, and the phone's sound, for ever.
    await room
        .connect(grant.url, grant.token)
        .timeout(const Duration(seconds: 60));
    return room;
  } catch (_) {
    unawaited(room.dispose());
    rethrow;
  }
}

/// Connects to a LiveKit room. Replaced in tests, which have no WebRTC.
typedef RoomConnector = Future<lk.Room> Function(MediaGrant grant,
    {required bool camera, bool microphone});

/// The grant of a call, which can be hung up while its room is still joined.
class CallGrant extends MediaGrant {
  final bool Function() wanted;
  CallGrant(MediaGrant grant, {required this.wanted})
      : super(url: grant.url, token: grant.token);
}

Future<lk.Room> connectLiveKitRoom(MediaGrant grant,
    {required bool camera, bool microphone = true}) async {
  // Hung up meanwhile, a call opens neither microphone nor camera, and the
  // phone does not ask for them.
  bool wanted() => grant is! CallGrant || grant.wanted();
  // Somebody who only listens hears it loud: LiveKit keeps the last choice for
  // the whole app, and a voice call leaves the earpiece.
  if (!microphone) await lk.Hardware.instance.setSpeakerphoneOn(true);
  final room = await openRoom(grant);
  // A call answered on the lock screen cannot use the camera (and may not
  // be allowed the microphone yet): it still connects, and they can be
  // turned on from the call screen.
  if (microphone && wanted()) {
    try {
      await room.localParticipant?.setMicrophoneEnabled(true);
    } catch (_) {}
  }
  if (camera && wanted()) {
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

  /// How long an answered call waits for the other person to join it.
  static const aloneFor = Duration(seconds: 20);
  late _Stage _stage =
      widget.args.outgoing ? _Stage.ringingOut : _Stage.ringingIn;
  String _endText = '';
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _events;
  StreamSubscription<CallInfo>? _watch;
  StreamSubscription<CallKitEvent>? _callKitEvents;

  /// A video call, or a voice call in which somebody turned a camera on. It
  /// stays one until the end, so the layout does not jump.
  late bool _video = widget.args.video;

  /// The camera was turned off by hand (not because the app was away).
  bool _cameraOffByHand = false;

  /// The camera was asked for and did not come on.
  bool _cameraRefused = false;

  /// The microphone was turned off by hand (not because it was refused).
  bool _micOffByHand = false;

  /// The app was in the background (not only covered) since it was in front.
  bool _away = false;

  /// [_ringTimer] ends the ringing, and then a call that nobody joins;
  /// [_asking] runs while it rings out behind another app.
  Timer? _ringTimer, _clock, _asking;
  DateTime? _connectedAt;

  /// LiveKit has lost the connection and looks for it.
  bool _restoring = false;
  bool _micOn = true, _cameraOn = true, _speaker = false, _front = true;

  /// Set while the other camera starts.
  bool _flipping = false;
  bool _closing = false, _busy = false;

  late final MediaService _media = ref.read(mediaServiceProvider);

  /// Read once: it is also needed while the screen is being disposed.
  late final CallKitChannel _callKit = ref.read(callKitProvider);
  late final CallSounds _sounds = ref.read(callSoundsProvider);
  late final ScreenAwake _awake = ref.read(screenAwakeProvider);
  late final CallLayerController _layer = ref.read(callLayerProvider.notifier);

  late final CallVideoFilters _filters = ref.read(callVideoFiltersProvider);

  /// Where the small window was dragged to (its top left corner).
  Offset? _smallAt;

  /// The camera filter chosen ('' is none) and the camera track it is on.
  String _filter = '';
  String? _filterTrack;
  bool _showFilters = false;

  /// The call sound playing now.
  _Sound? _sound;

  /// The screen is kept on.
  bool _held = false;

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
    _awake;
    _layer;
    // A call covers the app: a keyboard left open would sit on top of it.
    closeKeyboard();
    _speaker = widget.args.video;
    _cameraOn = widget.args.video;
    _watch = _media
        .watchCall(widget.args.callId)
        .listen((call) => _onStatus(call.status), onError: (Object _) {});
    _callKitEvents = _callKit.events
        .where((event) => event.callId == widget.args.callId)
        .listen(_onCallKit);
    if (widget.args.answered) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _accept(viaCallKit: true));
    } else if (widget.args.outgoing) {
      _ringTimer = Timer(ringFor, () {
        if (_stage == _Stage.ringingOut) {
          _finish(tr('Хариу өгсөнгүй'), missed: true);
        }
      });
      _join();
    } else {
      HapticFeedback.heavyImpact();
      _ringTimer = Timer(ringFor, () {
        if (_stage == _Stage.ringingIn) _close(tr('Дуудлага дууссан'));
      });
    }
    _syncSound();
    _syncAwake();
  }

  /// Nobody touches the screen during a video call, nor while the phone rings:
  /// it must not lock. Going dark would also silence the ringing.
  void _syncAwake() {
    final want = _video || _stage == _Stage.ringingIn;
    if (want == _held) return;
    _held = want;
    want ? _awake.hold() : _awake.release();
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
      case CallKitEnded(:final answered):
        if (_stage == _Stage.ringingIn) {
          _decline();
        } else if (answered) {
          _finish(tr('Дуудлага дууслаа'));
        }
        // Otherwise a late system ring for the call taken here was
        // declined: the call goes on.
      case CallKitMuted(:final muted):
        if (_micOn == muted) _toggleMic();
      case CallKitIncoming():
        // This screen has the call (ringing, or answered here before a late
        // push rang): the system one goes away.
        unawaited(
            _callKit.end(widget.args.callId, reason: 'answeredElsewhere'));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // The power button and Home silence a ringing phone. It stays quiet on
      // return, and can still be answered.
      if (!_away && _stage == _Stage.ringingIn) unawaited(_sounds.stop());
      _away = true;
    }
    // The phone takes the camera from an app that is not seen: switched off,
    // or the other person would be left with the last picture.
    if (state == AppLifecycleState.paused && _cameraOn && _room != null) {
      unawaited(_setCamera(false));
    }
    // The live channel sleeps with the app: it is asked instead, or the tone
    // would go on long after the other person declined.
    if (state == AppLifecycleState.paused && _stage == _Stage.ringingOut) {
      _asking ??= Timer.periodic(const Duration(seconds: 3), (timer) async {
        if (_stage != _Stage.ringingOut) return timer.cancel();
        final status = await _media.callStatus(widget.args.callId);
        if (status != null) _onStatus(status);
      });
    }
    if (state != AppLifecycleState.resumed) return;
    _asking?.cancel();
    _asking = null;
    final wasAway = _away;
    _away = false;
    // Back on once the app is seen, also when it was answered on the lock
    // screen. A refused one waits for a real return, like the microphone below.
    if (_video &&
        !_cameraOn &&
        !_cameraOffByHand &&
        (wasAway || !_cameraRefused)) {
      unawaited(_setCamera(true));
    }
    // Refused before, maybe allowed in the settings since: tried again once
    // the app was away. Android's permission request only covers the app
    // (inactive, then resumed): a retry after it would ask again and again.
    // shortcut: a microphone refused while the app was only covered waits
    // for a tap, retry then too if iPhone testers see it after the call screen.
    if (wasAway && !_micOn && !_micOffByHand && _room != null) {
      unawaited(_setMic(true));
    }
    // Android refuses the call's service to an app that is not seen (say, the
    // power button pressed while the call joined): asked again from the front.
    // Nothing changes when it already runs.
    if (_micOn && _room != null) _awake.inCall(true);
  }

  void _onStatus(String status) {
    if (!mounted || _stage == _Stage.ended) return;
    switch (status) {
      case 'accepted':
        if (!widget.args.outgoing && _stage == _Stage.ringingIn && !_busy) {
          // On another phone of mine. Not _finish: that would end it there.
          _close(tr('Өөр утсан дээр хариулсан'));
        } else {
          _answered();
        }
      case 'declined':
        _close(widget.args.outgoing
            ? tr('Дуудлагаас татгалзлаа')
            : tr('Дуудлага дууссан'));
      case 'cancelled':
        _close(tr('Дуудлага цуцлагдлаа'));
      case 'missed':
        _close(tr('Хариу өгсөнгүй'));
      case 'ended':
        _close(tr('Дуудлага дууслаа'));
    }
  }

  /// The other person answered: the server says so, or the call room shows
  /// them (when the server's update does not arrive).
  void _answered() {
    if (!mounted || !widget.args.outgoing || _stage != _Stage.ringingOut) {
      return;
    }
    _ringTimer?.cancel();
    _markConnected();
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
    // The other app was closed while it rang, or died on its way in.
    if (_partner == null) {
      _ringTimer = Timer(aloneFor, () {
        if (_partner == null) _finish(tr('Дуудлага дууссан'));
      });
    }
    _syncSound();
    if (_room != null) unawaited(_askNotice());
  }

  /// Once both talk, and never over a ringing call: whether Android may show
  /// the notice that leads back here from another app. A yes puts it up.
  Future<void> _askNotice() async {
    if (await askForCallNotice() && _micOn && _room != null) {
      _awake.inCall(true);
    }
  }

  Future<void> _join() async {
    try {
      final grant = await _media.grant('call', widget.args.callId);
      if (!mounted || _stage == _Stage.ended) return;
      final camera = _cameraOn && _appActive;
      if (!camera && _cameraOn) setState(() => _cameraOn = false);
      // Before the first words are heard: LiveKit begins with the last choice
      // of the whole app, and with the loudspeaker.
      await lk.Hardware.instance.setSpeakerphoneOn(_speaker);
      final room = await ref.read(roomConnectorProvider)(
          CallGrant(grant, wanted: () => mounted && _stage != _Stage.ended),
          camera: camera);
      if (!mounted || _stage == _Stage.ended) {
        await room.disconnect();
        await room.dispose();
        return;
      }
      _room = room;
      room.addListener(_onRoom);
      _events = room.createListener()
        ..on<lk.ParticipantConnectedEvent>((event) {
          if (event.participant.identity == widget.args.partnerId) _answered();
        })
        ..on<lk.TrackSubscribedEvent>((event) {
          if (event.participant.identity == widget.args.partnerId) _answered();
        })
        ..on<lk.ParticipantDisconnectedEvent>((event) {
          if (event.participant.identity == widget.args.partnerId &&
              _stage == _Stage.connected) {
            _finish(tr('Дуудлага дууслаа'));
          }
        })
        ..on<lk.ReconnectingEvent>((_) {
          if (mounted) setState(() => _restoring = true);
        })
        ..on<lk.RoomReconnectedEvent>((_) {
          if (mounted) setState(() => _restoring = false);
        })
        ..on<lk.RoomDisconnectedEvent>((_) {
          if (_stage != _Stage.ended) _close(tr('Холболт тасарлаа'));
        });
      // The screen goes dark at the ear while a voice call is on the earpiece.
      if (!_video) _awake.proximity(!_speaker);
      if (!widget.args.outgoing) {
        _markConnected();
      } else if (_stage == _Stage.connected) {
        unawaited(_askNotice()); // answered before the room was joined
      }
      // Already in the room before its events were listened to.
      if (_partner != null) _answered();
      // The buttons were pressed, or the app left, while the room was joined.
      _micOffByHand ? unawaited(_setMic(false)) : _readMic(tell: true);
      final wanted = _cameraOn && !_away;
      if (wanted != camera) {
        unawaited(_setCamera(wanted));
      } else if (camera) {
        _readCamera();
      }
      _syncSound();
      if (mounted) setState(() {});
    } catch (error) {
      if (!mounted) return;
      _finish(error is MediaFailure ? error.message : tr('Холбогдож чадсангүй'));
    }
  }

  void _onRoom() {
    if (!mounted) return;
    if (_partner != null) _ringTimer?.cancel();
    if (_pictureOf(_partner) != null) _becomeVideo();
    _syncFilter();
    setState(() {});
  }

  /// A camera came on in a voice call: from here on it is held in front, not
  /// at the ear, so it is loud and the screen stays on.
  void _becomeVideo() {
    if (_video) return;
    _video = true;
    // Mine stays off until I turn it on myself.
    _cameraOffByHand = !_cameraOn;
    _syncAwake();
    _awake.proximity(false);
    if (!_speaker) {
      _speaker = true;
      unawaited(lk.Hardware.instance.setSpeakerphoneOn(true));
    }
  }

  String? get _cameraTrackId =>
      _pictureOf(_room?.localParticipant)?.mediaStreamTrack.id;

  /// Keeps the chosen filter on the camera: turning the camera off and on,
  /// or flipping it, makes a new track, and a new track starts plain.
  void _syncFilter() {
    final track = _cameraTrackId;
    if (track == null) {
      _filterTrack = null;
      return;
    }
    if (_filter.isEmpty || track == _filterTrack) return;
    _filterTrack = track;
    unawaited(_filters.apply(track, _filter));
  }

  void _pickFilter(String id) {
    setState(() => _filter = id);
    final track = _cameraTrackId;
    if (track == null) return; // Camera off: it is put on when it comes on.
    _filterTrack = id.isEmpty ? null : track;
    unawaited(_filters.apply(track, id));
  }

  Future<void> _accept({bool viaCallKit = false}) async {
    if (_busy || _stage == _Stage.ended) return;
    setState(() {
      _busy = true;
      _stage = _Stage.connecting;
    });
    _layer.answered(widget.args.callId);
    _syncSound();
    _syncAwake();
    _ringTimer?.cancel();
    // Answered here: the system call screen (if it also rang) goes away.
    if (!viaCallKit) {
      unawaited(_callKit.end(widget.args.callId, reason: 'answeredElsewhere'));
    }
    try {
      await _media.answerCall(widget.args.callId, accept: true);
      await _join();
    } catch (error) {
      _close(error is MediaFailure ? error.message : tr('Холбогдож чадсангүй'));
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
    _close(tr('Дуудлагаас татгалзлаа'));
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
    _asking?.cancel();
    setState(() {
      _stage = _Stage.ended;
      _endText = text;
    });
    _syncSound();
    _syncAwake();
    _leaveRoom();
    // The last word stays for a moment, then the call leaves the screen.
    Future.delayed(const Duration(milliseconds: 1400),
        () => _layer.close(widget.args.callId));
  }

  void _leaveRoom() {
    final room = _room;
    _room = null;
    _events?.dispose();
    _events = null;
    if (room != null) {
      room.removeListener(_onRoom);
      unawaited(room.disconnect().then((_) => room.dispose()));
      _awake.inCall(false);
      _awake.proximity(false);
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
    if (_held) _awake.release();
    _ringTimer?.cancel();
    _clock?.cancel();
    _asking?.cancel();
    _watch?.cancel();
    if (_stage != _Stage.ended) {
      unawaited(_media.endCall(widget.args.callId).catchError((Object _) {}));
    }
    _leaveRoom();
    super.dispose();
  }

  lk.VideoTrack? _pictureOf(lk.Participant? participant) {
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
        _Stage.ringingOut => tr('Дуудаж байна…'),
        _Stage.ringingIn => widget.args.video
            ? tr('Видео дуудлага ирж байна')
            : tr('Дуут дуудлага ирж байна'),
        _Stage.connecting => tr('Холбогдож байна…'),
        _Stage.connected =>
          _restoring ? tr('Холболт сэргэж байна…') : _elapsed(),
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
    _micOffByHand = !on;
    setState(() => _micOn = on);
    await _setMic(on, tell: on);
  }

  Future<void> _setMic(bool on, {bool tell = false}) async {
    try {
      await _room?.localParticipant?.setMicrophoneEnabled(on);
    } catch (_) {}
    // LiveKit tells of the change one step after its answer: read at once, the
    // button would show the opposite.
    await null;
    _readMic(tell: tell);
  }

  /// Shows the microphone as it really is: the error of a refused permission
  /// is swallowed where the microphone is turned on (also when the call
  /// joins), so the state is read back. [tell] says so when it was asked to
  /// come on.
  void _readMic({required bool tell}) {
    final on = _room?.localParticipant?.isMicrophoneEnabled();
    if (!mounted || on == null) return;
    setState(() => _micOn = on);
    // Started once the microphone works: Android 14 refuses the call's
    // service without the microphone permission.
    if (on) _awake.inCall(true);
    if (!on && tell) {
      ScaffoldMessenger.of(context).showSnackBar(permissionHint(
          tr('Микрофон асаж чадсангүй. Тохиргоонд микрофоны '
          'зөвшөөрлийг шалгана уу.')));
    }
  }

  /// Set while the camera is being turned on or off: a second tap would be
  /// answered with the state of the first.
  bool _cameraBusy = false;

  Future<void> _toggleCamera() async {
    if (_cameraBusy) return;
    _cameraOffByHand = _cameraOn;
    await _setCamera(!_cameraOn);
  }

  Future<void> _setCamera(bool on) async {
    _cameraBusy = true;
    setState(() => _cameraOn = on);
    try {
      await _room?.localParticipant?.setCameraEnabled(on);
    } catch (_) {}
    await null; // as for the microphone
    _cameraBusy = false;
    if (!mounted) return;
    // Not when the app was left meanwhile: then it is off on purpose.
    if (on && _cameraOn && _room != null) _readCamera();
    _syncFilter();
  }

  /// Shows the camera as it really is once it was asked to come on, and says
  /// so when it did not: the error is swallowed, as with the microphone.
  void _readCamera() {
    _cameraRefused = _cameraTrackId == null;
    if (_cameraRefused) {
      setState(() => _cameraOn = false);
      ScaffoldMessenger.of(context).showSnackBar(permissionHint(
          tr('Камер асаж чадсангүй. Тохиргоонд камерын '
          'зөвшөөрлийг шалгана уу.')));
    } else if (!_video) {
      // Only once it really runs: a voice call stays one when the camera is
      // refused.
      setState(_becomeVideo);
    }
  }

  /// The own picture is blurred until the other camera's first picture is
  /// there, and only then turns (the front camera is shown like a mirror):
  /// the last picture of the old camera must not be seen the wrong way round.
  Future<void> _flip() async {
    final track = _pictureOf(_room?.localParticipant);
    if (track is! lk.LocalVideoTrack || _flipping) return;
    final front = !_front;
    setState(() => _flipping = true);
    var turned = false;
    try {
      await switchCameraTo(track, front: front);
      turned = true;
    } catch (_) {
      // The call goes on with the camera it has.
    }
    if (!mounted) return;
    _syncFilter();
    final camera = _cameraTrackId;
    if (camera != null) await _filters.nextFrame(camera);
    if (!mounted) return;
    setState(() {
      if (turned) _front = front;
      _flipping = false;
    });
  }

  Future<void> _toggleSpeaker() async {
    final on = !_speaker;
    setState(() => _speaker = on);
    if (!_video && _room != null) _awake.proximity(!on);
    // Pressed, it is loud also while earphones or a car are connected.
    await lk.Hardware.instance
        .setSpeakerphoneOn(on, forceSpeakerOutput: on);
  }

  /// The call as a small window in a corner: the other person's picture (or
  /// their avatar), still live, over whatever the app shows. A tap brings
  /// the call back; it can be dragged and settles on the nearer side.
  Widget _buildSmall(BuildContext context, lk.VideoTrack? remote) {
    const size = Size(112, 158);
    const margin = 10.0;
    final media = MediaQuery.of(context);
    final bottomInset = media.viewInsets.bottom > media.padding.bottom
        ? media.viewInsets.bottom
        : media.padding.bottom;
    final minX = margin, minY = media.padding.top + margin;
    final maxX = (media.size.width - size.width - margin).clamp(minX, 1e9);
    final maxY = (media.size.height - size.height - bottomInset - margin)
        .clamp(minY, 1e9);
    // Starts at the bottom right, clear of the tab bar.
    final at = _smallAt ?? Offset(maxX, maxY - 72);
    final left = at.dx.clamp(minX, maxX).toDouble();
    final top = at.dy.clamp(minY, maxY).toDouble();
    return Stack(children: [
      Positioned(
          left: left,
          top: top,
          width: size.width,
          height: size.height,
          child: Semantics(
            button: true,
            label: tr('Дуудлага руу буцах'),
            child: GestureDetector(
              key: const ValueKey('call-small'),
              onTap: () => _layer.setSmall(widget.args.callId, false),
              // Several moves can arrive within one frame, so the place is
              // kept in the state, not taken from this build.
              onPanStart: (_) => _smallAt = Offset(left, top),
              onPanUpdate: (drag) => setState(() {
                final next = (_smallAt ?? Offset(left, top)) + drag.delta;
                _smallAt = Offset(next.dx.clamp(minX, maxX).toDouble(),
                    next.dy.clamp(minY, maxY).toDouble());
              }),
              onPanEnd: (_) => setState(() {
                final now = _smallAt ?? Offset(left, top);
                final onLeft = now.dx + size.width / 2 < media.size.width / 2;
                _smallAt = Offset(onLeft ? minX : maxX.toDouble(), now.dy);
              }),
              child: Material(
                elevation: 12,
                color: Colors.black,
                borderRadius: BorderRadius.circular(AppRadii.md),
                clipBehavior: Clip.antiAlias,
                child: Stack(fit: StackFit.expand, children: [
                  if (remote != null)
                    lk.VideoTrackRenderer(remote, fit: lk.VideoViewFit.cover)
                  else
                    Center(
                        child: AppAvatar(
                            imageUrl: widget.args.partnerAvatar,
                            initial: widget.args.partnerName.isEmpty
                                ? '?'
                                : widget.args.partnerName[0].toUpperCase(),
                            size: 56)),
                  Align(
                      alignment: Alignment.bottomCenter,
                      child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.fromLTRB(6, 14, 6, 6),
                          decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                Colors.transparent,
                                Colors.black87
                              ])),
                          child: Text(_status,
                              key: const ValueKey('call-small-status'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: AppTextStyles.caption.copyWith(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600)))),
                ]),
              ),
            ),
          )),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    // Only a call shown by CallLayer can be made small.
    final shown = ref.watch(callLayerProvider);
    final inLayer = shown != null && shown.args.callId == widget.args.callId;
    final remote = _pictureOf(_partner);
    final local = _cameraOn ? _pictureOf(_room?.localParticipant) : null;
    final showVideo = remote != null;
    if (inLayer && shown.small) {
      return _buildSmall(context, remote);
    }
    return DarkSystemUi(
      child: Scaffold(
      backgroundColor: Colors.black,
      resizeToAvoidBottomInset: false,
      body: Stack(fit: StackFit.expand, children: [
        if (showVideo)
          lk.VideoTrackRenderer(remote, fit: lk.VideoViewFit.cover)
        else
          const DecoratedBox(
              decoration: BoxDecoration(
                  gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                    AppColors.bgSurfaceDark,
                    AppColors.bgBaseDark
                  ]))),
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
            // A long name keeps off the edges of the screen: two lines
            // at most, both centred.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x6),
              child: Text(widget.args.partnerName,
                  key: const ValueKey('call-partner'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      shadows: [
                        Shadow(blurRadius: 8, color: Colors.black54)
                      ])),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x6),
              child: Text(_status,
                  key: const ValueKey('call-status'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 16,
                      shadows: [
                        Shadow(blurRadius: 8, color: Colors.black54)
                      ])),
            ),
            const Spacer(),
            if (_showFilters &&
                _video &&
                _stage != _Stage.ringingIn &&
                _stage != _Stage.ended) ...[
              // As tall as large text makes them.
              SingleChildScrollView(
                  key: const ValueKey('call-filters'),
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(spacing: AppSpacing.x2, children: [
                    for (final filter in kCallVideoFilters)
                      Material(
                        color: filter.id == _filter
                            ? Colors.white
                            : Colors.white.withValues(alpha: 0.16),
                        shape: const StadiumBorder(),
                        child: InkWell(
                          key: ValueKey('call-filter-${filter.id}'),
                          customBorder: const StadiumBorder(),
                          onTap: () => _pickFilter(filter.id),
                          child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 12),
                              child: Text(tr(filter.label),
                                  style: AppTextStyles.labelMd.copyWith(
                                      color: filter.id == _filter
                                          ? Colors.black
                                          : Colors.white))),
                        ),
                      ),
                  ])),
              const SizedBox(height: AppSpacing.x4),
            ],
            if (_stage == _Stage.ringingIn)
              Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  // The words under one may take two lines.
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _RoundButton(
                        key: const ValueKey('call-decline'),
                        icon: Icons.call_end_rounded,
                        color: AppColors.error,
                        label: tr('Татгалзах'),
                        onTap: _decline),
                    _RoundButton(
                        key: const ValueKey('call-accept'),
                        icon: widget.args.video
                            ? Icons.videocam_rounded
                            : Icons.call_rounded,
                        color: const Color(0xFF2BB673),
                        label: tr('Хүлээн авах'),
                        onTap: _accept),
                  ])
            else if (_stage != _Stage.ended)
              // Three in a row on every phone.
              ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 300),
                  child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: AppSpacing.x2,
                  runSpacing: AppSpacing.x4,
                  children: [
                    _RoundButton(
                        key: const ValueKey('call-mic'),
                        icon: _micOn
                            ? Icons.mic_rounded
                            : Icons.mic_off_rounded,
                        label: _micOn ? tr('Дуу') : tr('Дуугүй'),
                        onTap: _toggleMic),
                    _RoundButton(
                        key: const ValueKey('call-speaker'),
                        icon: Icons.volume_up_rounded,
                        label: tr('Чанга яригч'),
                        on: _speaker,
                        onTap: _toggleSpeaker),
                    // In a voice call once it is answered: nobody is shown
                    // to a phone that is still ringing.
                    if (_video || _stage == _Stage.connected)
                      _RoundButton(
                          key: const ValueKey('call-camera'),
                          icon: _cameraOn
                              ? Icons.videocam_rounded
                              : Icons.videocam_off_rounded,
                          label: tr('Камер'),
                          onTap: _toggleCamera),
                    if (_video) ...[
                      _RoundButton(
                          key: const ValueKey('call-flip'),
                          icon: Icons.cameraswitch_rounded,
                          label: tr('Эргүүлэх'),
                          onTap: _flip),
                      if (_filters.supported)
                        _RoundButton(
                            key: const ValueKey('call-filter'),
                            icon: Icons.auto_awesome_rounded,
                            label: 'Filter',
                            onTap: () =>
                                setState(() => _showFilters = !_showFilters)),
                    ],
                    _RoundButton(
                        key: const ValueKey('call-end'),
                        icon: Icons.call_end_rounded,
                        color: AppColors.error,
                        label: tr('Таслах'),
                        onTap: () => _finish(tr('Дуудлага дууслаа'))),
                  ])),
            const SizedBox(height: 36),
          ]),
        ),
        if (inLayer && _stage != _Stage.ringingIn && _stage != _Stage.ended)
          Positioned(
              top: MediaQuery.paddingOf(context).top + 12,
              left: 14,
              child: Semantics(
                button: true,
                label: tr('Жижигрүүлэх'),
                child: Material(
                  color: Colors.white.withValues(alpha: 0.16),
                  shape: const CircleBorder(),
                  child: InkWell(
                    key: const ValueKey('call-minimize'),
                    customBorder: const CircleBorder(),
                    onTap: () => _layer.setSmall(widget.args.callId, true),
                    child: const SizedBox(
                        width: 44,
                        height: 44,
                        child: Icon(Icons.keyboard_arrow_down_rounded,
                            color: Colors.white, size: 30)),
                  ),
                ),
              )),
        if (local != null && _stage != _Stage.ended)
          Positioned(
              top: MediaQuery.paddingOf(context).top + 12,
              right: 14,
              width: 110,
              height: 160,
              child: ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadii.md),
                  child: ImageFiltered(
                      key: const ValueKey('call-own-picture'),
                      enabled: _flipping,
                      imageFilter: ui.ImageFilter.blur(
                          sigmaX: 22, sigmaY: 22, tileMode: TileMode.clamp),
                      child: lk.VideoTrackRenderer(local,
                          fit: lk.VideoViewFit.cover,
                          mirrorMode: _front
                              ? lk.VideoViewMirrorMode.mirror
                              : lk.VideoViewMirrorMode.off)))),
      ]),
    ));
  }
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? color;

  /// Set for a switch: filled white while it is on.
  final bool? on;
  final VoidCallback onTap;
  const _RoundButton(
      {super.key,
      required this.icon,
      required this.label,
      this.color,
      this.on,
      required this.onTap});

  // One thing for a screen reader: a button named by the word under it
  // (the round button alone had no name).
  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: Semantics(
          button: true,
          toggled: on,
          enabled: true,
          // As wide as the longest word: the buttons stand in columns.
          child: SizedBox(
              width: 84,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
            Material(
              color: color ??
                  (on == true
                      ? Colors.white
                      : Colors.white.withValues(alpha: 0.16)),
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: SizedBox(
                    width: 64,
                    height: 64,
                    child: Icon(icon,
                        color: on == true ? Colors.black : Colors.white,
                        size: 30)),
              ),
            ),
            const SizedBox(height: 6),
            // Two rows of them have to fit on a small phone as well.
            Text(label,
                textAlign: TextAlign.center,
                textScaler:
                    MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3),
                style: const TextStyle(color: Colors.white70, fontSize: 12)),
          ])),
        ),
      );
}
