import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/push_service.dart';
import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../live/screens/live_host_screen.dart' show GoLiveScreen;
import '../../live/services/media_service.dart';
import '../screens/call_screen.dart';
import '../services/call_kit.dart';
import '../../../core/l10n/tr.dart';

/// Who may be rung on this phone. Only a real session listens (tests and
/// signed-out screens do not); tests replace it.
final incomingCallUserProvider =
    Provider<String? Function()>((_) => () => SupabaseService.currentUser?.id);

/// Auth events; a refreshed token means joining the call channel again.
final incomingCallAuthEventsProvider = Provider<Stream<AuthChangeEvent>>(
    (_) => SupabaseService.authStream.map((state) => state.event));

/// Shows the incoming-call screen when someone rings me: live while the app
/// is open (Realtime), on a call push that arrives while it is open, and on
/// opening the app from the call's push.
///
/// A Realtime channel can go quiet without telling (back from the background
/// with an expired token), so it is joined again on every return to the app
/// and token refresh, joined again after an error, and while it is not
/// joined the ringing call is looked up every few seconds instead.
class IncomingCallWatcher extends ConsumerStatefulWidget {
  final Widget child;
  const IncomingCallWatcher({super.key, required this.child});

  /// How often to look for a ringing call while the channel is not joined.
  static const pollEvery = Duration(seconds: 5);

  /// Waits before joining again after an error, then the last one repeats.
  static const retryDelays = [
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 15),
    Duration(seconds: 30),
  ];

  @override
  ConsumerState<IncomingCallWatcher> createState() =>
      _IncomingCallWatcherState();
}

class _IncomingCallWatcherState extends ConsumerState<IncomingCallWatcher>
    with WidgetsBindingObserver {
  RealtimeChannel? _channel;
  MediaService? _channelMedia;
  String? _me;
  final _shown = <String>{};

  /// Which channel is current; status from an older one is ignored.
  int _generation = 0;
  bool _live = false;
  bool _foreground = true;
  bool _away = false;
  int _failures = 0;
  Timer? _retry, _poll;
  StreamSubscription<PushEvent>? _pushes;
  StreamSubscription<AuthChangeEvent>? _auth;

  // CallKit (iOS): calls ring on the system call screen, also when the app
  // is closed. Events wait here until the account is known.
  StreamSubscription<CallKitEvent>? _callKitEvents;
  StreamSubscription<PushToken>? _voipTokens;
  final _callKitQueue = <CallKitEvent>[];
  ({String user, String token, String? alert})? _voipRegistered,
      _voipRegistering;

  /// The server has this phone's VoIP token: call pushes ring CallKit, so
  /// the in-app ringing screen waits a moment for it instead of doubling.
  bool _voipReady = false;
  final _tracking = <String, Timer>{};

  /// How long a ringing call waits for the system call screen.
  static const callKitWait = Duration(seconds: 3);

  MediaService get _media => ref.read(mediaServiceProvider);
  CallKitChannel get _callKit => ref.read(callKitProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    _pushes = ref.read(pushChannelProvider).events.listen((event) {
      if (event is PushCallEvent) _checkNow();
      // The notification token pairs with the VoIP one on the server.
      if (event is PushTokenEvent) unawaited(_registerVoip());
    });
    final callKit = ref.read(callKitProvider);
    if (callKit.supported) {
      _callKitEvents = callKit.events.listen((event) {
        _callKitQueue.add(event);
        _drainCallKit();
      });
      _voipTokens =
          callKit.voipTokens.listen((_) => unawaited(_registerVoip()));
    }
    try {
      _auth = ref.read(incomingCallAuthEventsProvider).listen((event) {
        if (event == AuthChangeEvent.tokenRefreshed) _refresh(reconnect: true);
      }, onError: (Object _) {});
    } catch (_) {}
  }

  String? get _session {
    try {
      return ref.read(incomingCallUserProvider)();
    } catch (_) {
      return null;
    }
  }

  void _refresh({bool reconnect = false}) {
    if (!mounted) return;
    final me = _session;
    if (me != _me || reconnect || (me != null && _channel == null)) {
      _listen(me);
    }
    _checkNow();
    unawaited(_registerVoip());
    _drainCallKit();
  }

  Future<void> _registerVoip() async {
    final callKit = _callKit;
    final me = _me;
    if (!mounted || !callKit.supported || me == null) return;
    final token = await callKit.voipToken();
    if (token == null || !mounted || _me != me) return;
    final alert = ref.read(pushChannelProvider).lastToken?.token;
    final key = (user: me, token: token.token, alert: alert);
    // Also while the first of several triggers of one start is under way.
    if (_voipRegistered == key || _voipRegistering == key) return;
    _voipRegistering = key;
    try {
      await _media.registerVoipToken(token.token, token.environment,
          alertToken: alert);
      if (mounted && _me == me) {
        _voipRegistered = key;
        _voipReady = true;
      }
    } catch (_) {
      // Tried again on the next return to the app.
    } finally {
      if (_voipRegistering == key) _voipRegistering = null;
    }
  }

  void _drainCallKit() {
    if (!mounted || _me == null) return;
    final events = List.of(_callKitQueue);
    _callKitQueue.clear();
    for (final event in events) {
      unawaited(_onCallKit(event));
    }
  }

  /// The system call screen rang, was answered or was declined. A call that
  /// has a call screen open is handled there (CallScreen).
  Future<void> _onCallKit(CallKitEvent event) async {
    final id = event.callId;
    switch (event) {
      case CallKitIncoming():
        _shown.add(id); // never also the in-app ringing screen
        _trackRinging(id);
      case CallKitAnswered():
        _stopTracking(id);
        if (CallScreen.openIds.contains(id)) return;
        await _openAnswered(id);
      case CallKitEnded(:final answered):
        _stopTracking(id);
        if (CallScreen.openIds.contains(id) || answered) return;
        try {
          await _media.answerCall(id, accept: false);
        } catch (_) {}
      case CallKitMuted():
        break;
    }
  }

  /// While the system screen rings, ends it when the caller gives up.
  void _trackRinging(String id) {
    if (_tracking.containsKey(id)) return;
    var checks = 0;
    _tracking[id] = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (++checks > 20) return _stopTracking(id);
      final status = await _media.callStatus(id);
      if (!mounted || !_tracking.containsKey(id)) return;
      if (status != null && status != 'ringing') {
        _stopTracking(id);
        if (!CallScreen.openIds.contains(id)) {
          await _callKit.end(id,
              reason: status == 'accepted' ? 'answeredElsewhere' : 'remote');
        }
      }
    });
  }

  void _stopTracking(String id) => _tracking.remove(id)?.cancel();

  /// Answered on the system call screen with no call screen open yet.
  Future<void> _openAnswered(String id) async {
    final me = _me;
    if (me == null || !mounted) return;
    CallInfo? call;
    try {
      call = await _media.callById(id);
    } catch (_) {}
    if (!mounted) return;
    if (call == null || call.calleeId != me) {
      await _callKit.end(id, reason: 'failed');
      return;
    }
    final caller = await _media.callerProfile(call.callerId);
    if (!mounted) return;
    ref.read(callLayerProvider.notifier).open(CallArgs(
        callId: call.id,
        partnerId: call.callerId,
        partnerName: caller.name,
        partnerAvatar: caller.avatar,
        video: call.video,
        outgoing: false,
        answered: true));
  }

  /// Leaves the old channel and joins a new one for [me].
  void _listen(String? me) {
    _retry?.cancel();
    final old = _channel;
    final oldMedia = _channelMedia;
    _channel = null;
    _live = false;
    _me = me;
    final generation = ++_generation;
    if (old != null && oldMedia != null) {
      unawaited(oldMedia.stopListening(old).catchError((Object _) {}));
    }
    if (me != null) {
      try {
        _channelMedia = _media;
        _channel = _channelMedia!.listenIncoming(me, _ring,
            onStatus: (status) => _onStatus(generation, status));
      } catch (_) {
        _scheduleRetry();
      }
    }
    _syncPoll();
  }

  void _onStatus(int generation, RealtimeSubscribeStatus status) {
    if (!mounted || generation != _generation) return;
    if (status == RealtimeSubscribeStatus.subscribed) {
      _live = true;
      _failures = 0;
      // A call may have rung while the channel was joining.
      _checkNow();
    } else {
      _live = false;
      _scheduleRetry();
    }
    _syncPoll();
  }

  void _scheduleRetry() {
    // In the background nothing is joined; returning joins again.
    if (!_foreground) return;
    _retry?.cancel();
    const delays = IncomingCallWatcher.retryDelays;
    final delay = delays[_failures.clamp(0, delays.length - 1)];
    _failures++;
    _retry = Timer(delay, () {
      if (mounted && _foreground) _listen(_session);
    });
  }

  /// Looks up the ringing call on a timer only while the channel is down.
  void _syncPoll() {
    if (_foreground && _me != null && !_live) {
      _poll ??=
          Timer.periodic(IncomingCallWatcher.pollEvery, (_) => _checkNow());
    } else {
      _poll?.cancel();
      _poll = null;
    }
  }

  void _checkNow() {
    final me = _me;
    if (mounted && me != null) unawaited(_checkRinging(me));
  }

  Future<void> _checkRinging(String me) async {
    final call = await _media.ringingForMe(me);
    if (call != null) _ring(call);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _foreground = true;
        final wasAway = _away;
        _away = false;
        // Back from the background the old join may be dead or hold an
        // expired token; a dialog over the app (inactive) does not count.
        _refresh(reconnect: wasAway || !_live);
      case AppLifecycleState.paused:
      case AppLifecycleState.hidden:
      case AppLifecycleState.detached:
        _foreground = false;
        _away = true;
        _retry?.cancel();
        _syncPoll();
      case AppLifecycleState.inactive:
        break;
    }
  }

  /// In a call or live: another call rings out and shows as missed.
  bool get _taken => CallScreen.open > 0 || GoLiveScreen.onAir.isNotEmpty;

  Future<void> _ring(CallInfo call) async {
    if (!mounted ||
        _taken ||
        call.status != 'ringing' ||
        call.calleeId != _me ||
        !_shown.add(call.id) ||
        DateTime.now().difference(call.createdAt.toLocal()).inSeconds > 60) {
      return;
    }
    // With a VoIP token on the server the system call screen rings for this
    // call; the in-app one only shows if that does not happen.
    if (_voipReady && await _callKit.waitForReport(call.id, callKitWait)) {
      return;
    }
    if (!mounted || _taken) return;
    final caller = await _media.callerProfile(call.callerId);
    // Another call may have been answered while the name was read.
    if (!mounted || _taken) return;
    ref.read(callLayerProvider.notifier).open(CallArgs(
        callId: call.id,
        partnerId: call.callerId,
        partnerName: caller.name,
        partnerAvatar: caller.avatar,
        video: call.video,
        outgoing: false));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _retry?.cancel();
    _poll?.cancel();
    unawaited(_pushes?.cancel());
    unawaited(_auth?.cancel());
    unawaited(_callKitEvents?.cancel());
    unawaited(_voipTokens?.cancel());
    for (final timer in _tracking.values) {
      timer.cancel();
    }
    _tracking.clear();
    final channel = _channel;
    _channel = null;
    _generation++;
    final media = _channelMedia;
    if (channel != null && media != null) {
      unawaited(media.stopListening(channel).catchError((Object _) {}));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(sessionUserIdProvider, (_, __) => _refresh());
    return widget.child;
  }
}

/// Rings [partnerId] and opens the call screen. Errors become a snackbar.
/// While a call is on (it may be the small window), that call comes back to
/// the screen and nobody else is rung.
Future<void> startCallFlow(BuildContext context,
    {required String partnerId,
    required String partnerName,
    String? partnerAvatar,
    required bool video}) async {
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context, listen: false);
  final media = container.read(mediaServiceProvider);
  final layer = container.read(callLayerProvider.notifier);
  final current = container.read(callLayerProvider);
  if (current != null) {
    layer.setSmall(current.args.callId, false);
    return;
  }
  // Tapped again before the server answered: a second call would end the first.
  if (layer.starting) return;
  layer.starting = true;
  try {
    final id = await media.startCall(partnerId, video: video);
    final shown = layer.open(CallArgs(
        callId: id,
        partnerId: partnerId,
        partnerName: partnerName,
        partnerAvatar: partnerAvatar,
        video: video,
        outgoing: true));
    // A call rang in meanwhile: this one would ring with nobody here.
    if (!shown) unawaited(media.endCall(id).catchError((Object _) {}));
  } catch (error) {
    messenger.showSnackBar(SnackBar(
        content: Text(error is MediaFailure
            ? error.message
            : tr('Залгаж чадсангүй. Дахин оролдоно уу.'))));
  } finally {
    layer.starting = false;
  }
}
