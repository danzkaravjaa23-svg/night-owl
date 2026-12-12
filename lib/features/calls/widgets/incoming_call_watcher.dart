import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/router/app_router.dart';
import '../../../core/services/push_service.dart';
import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../live/services/media_service.dart';
import '../screens/call_screen.dart';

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

  MediaService get _media => ref.read(mediaServiceProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    _pushes = ref.read(pushChannelProvider).events.listen((event) {
      if (event is PushCallEvent) _checkNow();
    });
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

  Future<void> _ring(CallInfo call) async {
    if (!mounted ||
        // Already in a call: this one rings out and shows as missed.
        CallScreen.open > 0 ||
        call.status != 'ringing' ||
        call.calleeId != _me ||
        !_shown.add(call.id) ||
        DateTime.now().difference(call.createdAt.toLocal()).inSeconds > 60) {
      return;
    }
    String name = 'Хэрэглэгч';
    String? avatar;
    try {
      final profile = await SupabaseService.client
          .from('profiles')
          .select('username, avatar_url')
          .eq('id', call.callerId)
          .maybeSingle();
      name = (profile?['username'] as String? ?? name).replaceAll('@', '');
      avatar = profile?['avatar_url'] as String?;
    } catch (_) {}
    if (!mounted) return;
    unawaited(GoRouter.of(context).push(AppRoutes.call,
        extra: CallArgs(
            callId: call.id,
            partnerId: call.callerId,
            partnerName: name,
            partnerAvatar: avatar,
            video: call.video,
            outgoing: false)));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _retry?.cancel();
    _poll?.cancel();
    unawaited(_pushes?.cancel());
    unawaited(_auth?.cancel());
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
Future<void> startCallFlow(BuildContext context,
    {required String partnerId,
    required String partnerName,
    String? partnerAvatar,
    required bool video}) async {
  final messenger = ScaffoldMessenger.of(context);
  final router = GoRouter.of(context);
  final media = ProviderScope.containerOf(context, listen: false)
      .read(mediaServiceProvider);
  try {
    final id = await media.startCall(partnerId, video: video);
    unawaited(router.push(AppRoutes.call,
        extra: CallArgs(
            callId: id,
            partnerId: partnerId,
            partnerName: partnerName,
            partnerAvatar: partnerAvatar,
            video: video,
            outgoing: true)));
  } catch (error) {
    messenger.showSnackBar(SnackBar(
        content: Text(error is MediaFailure
            ? error.message
            : 'Залгаж чадсангүй. Дахин оролдоно уу.')));
  }
}
