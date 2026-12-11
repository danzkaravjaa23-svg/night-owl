import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/router/app_router.dart';
import '../../../core/services/supabase_service.dart';
import '../../auth/providers/auth_provider.dart';
import '../../live/services/media_service.dart';
import '../screens/call_screen.dart';

/// Shows the incoming-call screen when someone rings me: live while the app
/// is open (Realtime), and on opening the app from the call's push.
class IncomingCallWatcher extends ConsumerStatefulWidget {
  final Widget child;
  const IncomingCallWatcher({super.key, required this.child});
  @override
  ConsumerState<IncomingCallWatcher> createState() =>
      _IncomingCallWatcherState();
}

class _IncomingCallWatcherState extends ConsumerState<IncomingCallWatcher>
    with WidgetsBindingObserver {
  RealtimeChannel? _channel;
  String? _me;
  final _shown = <String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  /// Only a real session listens (tests and signed-out screens do not).
  String? get _session => SupabaseService.currentUser?.id;

  void _refresh() {
    if (!mounted) return;
    final me = _session;
    if (me != _me) {
      final old = _channel;
      _channel = null;
      if (old != null) {
        unawaited(ref.read(mediaServiceProvider).stopListening(old));
      }
      _me = me;
      if (me != null) {
        try {
          _channel = ref.read(mediaServiceProvider).listenIncoming(me, _ring);
        } catch (_) {}
      }
    }
    if (me != null) unawaited(_checkRinging(me));
  }

  Future<void> _checkRinging(String me) async {
    final call = await ref.read(mediaServiceProvider).ringingForMe(me);
    if (call != null) _ring(call);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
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
    final channel = _channel;
    if (channel != null) {
      unawaited(SupabaseService.client.removeChannel(channel));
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
