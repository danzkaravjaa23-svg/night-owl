import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import '../../../core/router/app_router.dart';
import '../../../core/services/screen_awake.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../calls/screens/call_screen.dart'
    show callLayerProvider, roomConnectorProvider;
import '../../../models/user_profile.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../services/media_service.dart';
import '../widgets/live_comments.dart';
import '../../../core/l10n/tr.dart';

enum _Stage { connecting, watching, ended, failed }

/// Watching someone's live: their video, the comments, and a way out.
class LiveViewerScreen extends ConsumerStatefulWidget {
  final String liveId;
  const LiveViewerScreen({super.key, required this.liveId});
  @override
  ConsumerState<LiveViewerScreen> createState() => _LiveViewerScreenState();
}

class _LiveViewerScreenState extends ConsumerState<LiveViewerScreen>
    with WidgetsBindingObserver {
  _Stage _stage = _Stage.connecting;
  String? _hostId, _hostName, _hostUsername, _hostAvatar, _error;
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _events;

  /// Which join counts: leaving makes one that is still on its way void.
  int _turn = 0;

  /// The next look after a break, and how often it is joined again by itself
  /// before the person is asked.
  Timer? _look;
  int _tries = 0;
  static const _pause = Duration(seconds: 4);

  /// In another app, or the screen is dark.
  bool _away = false;

  /// Read once: it is also needed while the screen is being disposed.
  late final ScreenAwake _awake = ref.read(screenAwakeProvider);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // A live is watched without touching the screen: it must not lock.
    _awake.hold();
    _loadHost();
    _join();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _away = true;
      setState(_leave);
    } else if (state == AppLifecycleState.resumed && _away) {
      _away = false;
      _rejoin();
    }
  }

  Future<void> _loadHost() async {
    try {
      final live = await SupabaseService.client
          .from('live_streams')
          .select('id, user_id, is_live')
          .eq('id', widget.liveId)
          .maybeSingle();
      final host = live?['user_id'] as String?;
      if (host == null) return;
      final profile = await SupabaseService.client
          .from('profiles')
          .select('id, username, full_name, avatar_url')
          .eq('id', host)
          .maybeSingle();
      if (!mounted) return;
      setState(() {
        _hostId = host;
        _hostName = UserProfile.nameToShow(
            profile?['username'] as String?, profile?['full_name'] as String?);
        _hostUsername = profile?['username'] as String?;
        _hostAvatar = profile?['avatar_url'] as String?;
      });
      if (live?['is_live'] == false) _ended();
    } catch (_) {}
  }

  Future<void> _join() async {
    // A live is not heard behind another app, nor together with a call.
    if (_away || ref.read(callLayerProvider) != null) return;
    final turn = ++_turn;
    bool current() => mounted && turn == _turn;
    try {
      final grant = await ref
          .read(mediaServiceProvider)
          .grant('live_view', widget.liveId);
      if (!current()) return;
      // A viewer only watches: the token cannot publish anyway.
      final room = await ref.read(roomConnectorProvider)(grant,
          camera: false, microphone: false);
      if (!current()) {
        await room.disconnect();
        await room.dispose();
        return;
      }
      _room = room;
      room.addListener(_onRoom);
      _events = room.createListener()
        ..on<lk.ParticipantDisconnectedEvent>((event) {
          if (event.participant.identity == _hostId) _ask();
        })
        ..on<lk.RoomDisconnectedEvent>((_) => _lost());
      setState(() => _stage = _Stage.watching);
      if (_tries == 0) return;
      // After a break the host may be missing as well.
      _tries = 0;
      _ask();
    } catch (error) {
      if (!current()) return;
      if (_tries > 0) {
        _tries--;
        _look = Timer(_pause, _ask);
        return;
      }
      setState(() {
        _stage = _Stage.failed;
        _error =
            error is MediaFailure ? error.message : tr('Live-д нэгдэж чадсангүй.');
      });
    }
  }

  bool get _hostHere =>
      _room?.remoteParticipants.values
          .any((participant) => participant.identity == _hostId) ??
      false;

  /// My own connection is gone.
  void _lost() {
    if (!mounted || _stage == _Stage.ended) return;
    setState(() {
      _leave();
      _stage = _Stage.connecting;
    });
    _tries = 4;
    _ask();
  }

  /// The host is not in the room, or I am not. Either of us may have lost the
  /// connection for a moment: only the server knows whether the live is over.
  Future<void> _ask() async {
    final turn = _turn, host = _hostId;
    if (host != null && !_hostHere) {
      try {
        final lives =
            await ref.read(mediaServiceProvider).activeLives(userId: host);
        if (!mounted || turn != _turn) return;
        if (!lives.any((live) => live.id == widget.liveId)) return _ended();
      } catch (_) {
        if (!mounted || turn != _turn) return; // no answer says nothing
      }
    }
    if (_room == null) {
      _join();
    } else if (host != null && !_hostHere) {
      _look?.cancel();
      _look = Timer(_pause, _ask);
    }
  }

  /// Joins again after a failure. The button is shown only then, so a
  /// second tap finds nothing to press.
  void _retry() {
    if (_stage != _Stage.failed) return;
    setState(() {
      _stage = _Stage.connecting;
      _error = null;
    });
    if (_hostId == null) _loadHost();
    _join();
  }

  /// After a call, or back in the app: the live may be over by now.
  void _rejoin() {
    if (_stage == _Stage.ended) return;
    _loadHost();
    _join();
  }

  void _onRoom() {
    if (mounted) setState(() {});
  }

  void _ended() {
    if (!mounted || _stage == _Stage.ended) return;
    setState(() => _stage = _Stage.ended);
    _awake.release();
    _leave();
  }

  void _leave() {
    _turn++;
    _look?.cancel();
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
    WidgetsBinding.instance.removeObserver(this);
    if (_stage != _Stage.ended) _awake.release();
    _leave();
    super.dispose();
  }

  lk.VideoTrack? get _hostVideo {
    final room = _room;
    if (room == null) return null;
    for (final participant in room.remoteParticipants.values) {
      if (_hostId != null && participant.identity != _hostId) continue;
      for (final publication in participant.videoTrackPublications) {
        final track = publication.track;
        if (track is lk.VideoTrack && !publication.muted) return track;
      }
    }
    return null;
  }

  void _close() =>
      context.canPop() ? context.pop() : context.go(AppRoutes.feed);

  /// Report or block the person who is live. Nothing of a live is kept, so the
  /// report says that it was one.
  void _hostMenu() => showUserOptionsSheet(context,
      userId: _hostId!,
      username: (_hostUsername ?? tr('хэрэглэгч')).replaceAll('@', ''),
      reportNote: 'Live үзэж байхдаа мэдээлсэн (${widget.liveId})',
      onBlocked: _close);

  @override
  Widget build(BuildContext context) {
    ref.listen(callLayerProvider, (before, call) {
      if (call == null) {
        _rejoin();
      } else if (before == null) {
        setState(_leave);
      }
    });
    final calling = ref.watch(callLayerProvider) != null;
    final video = _hostVideo;
    final watchers = (_room?.remoteParticipants.length ?? 1);
    final name = (_hostName ?? '').replaceAll('@', '');
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(fit: StackFit.expand, children: [
        // The picture keeps the whole screen when the keyboard comes up, and
        // the keyboard covers its foot. Laid out in what the keyboard leaves,
        // it jumped up each time a comment was begun, and back afterwards.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: MediaQuery.sizeOf(context).height,
          child: video != null
              ? lk.VideoTrackRenderer(video, fit: lk.VideoViewFit.cover)
              : Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      if (_stage == _Stage.connecting && !calling)
                        const CircularProgressIndicator(color: Colors.white)
                      else
                        Icon(
                            _stage == _Stage.ended
                                ? Icons.check_circle_outline
                                : Icons.videocam_off_outlined,
                            color: Colors.white70,
                            size: 56),
                      const SizedBox(height: 14),
                      Text(
                          switch (_stage) {
                            _Stage.connecting ||
                            _Stage.watching when calling =>
                              tr('Дуудлагын үеэр live үзэх боломжгүй.'),
                            _Stage.connecting => tr('Холбогдож байна…'),
                            _Stage.watching => tr('Видео ачаалж байна…'),
                            _Stage.ended => tr('Live дууслаа'),
                            _Stage.failed =>
                              _error ?? tr('Live-д нэгдэж чадсангүй.'),
                          },
                          key: const ValueKey('live-viewer-status'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 16)),
                      // Not a dead end: a failed join can be tried again, and a
                      // live that is over closes with one tap (as for its host).
                      if (_stage == _Stage.failed) ...[
                        const SizedBox(height: AppSpacing.x5),
                        FilledButton(
                            key: const ValueKey('live-viewer-retry'),
                            onPressed: _retry,
                            child: Text(tr('Дахин оролдох'))),
                      ] else if (_stage == _Stage.ended) ...[
                        const SizedBox(height: AppSpacing.x5),
                        FilledButton(
                            key: const ValueKey('live-viewer-close'),
                            onPressed: _close,
                            child: Text(tr('Хаах'))),
                      ],
                    ]),
                  ),
                ),
        ),
        if (_stage == _Stage.watching)
          Positioned(
              left: 14,
              right: 14,
              bottom: MediaQuery.paddingOf(context).bottom + 12,
              child: LiveComments(liveId: widget.liveId)),
        Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: Row(children: [
                  // Буцах — апп-ын нэгдсэн шилэн товч (DS-06), видео дээр onMedia.
                  GlassIconButton(
                      icon: AppIcons.back,
                      iconSize: 24,
                      onMedia: true,
                      tooltip: tr('Буцах'),
                      onTap: _close),
                  const SizedBox(width: 4),
                  AppAvatar(
                      imageUrl: _hostAvatar,
                      initial: name.isEmpty ? '?' : name[0].toUpperCase(),
                      size: 36),
                  const SizedBox(width: 8),
                  Flexible(
                      child: Text(name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              shadows: [
                                Shadow(blurRadius: 6, color: Colors.black87)
                              ]))),
                  const SizedBox(width: 8),
                  if (_stage != _Stage.ended)
                    Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                            // Цагаан текстийн ард dangerFill (DS-01).
                            color: AppColors.dangerFill,
                            borderRadius: BorderRadius.circular(6)),
                        child: const Text('LIVE',
                            style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                                fontSize: 12))),
                  const Spacer(),
                  if (_stage == _Stage.watching)
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.visibility_outlined,
                          color: Colors.white, size: 16),
                      const SizedBox(width: 4),
                      Text('$watchers',
                          style: const TextStyle(color: Colors.white)),
                      const SizedBox(width: 8),
                    ]),
                  if (_hostId != null)
                    GlassIconButton(
                        key: const ValueKey('live-viewer-menu'),
                        icon: AppIcons.more,
                        iconSize: 24,
                        onMedia: true,
                        tooltip: tr('Мэдээлэх, блоклох'),
                        onTap: _hostMenu),
                ]),
              ),
            )),
      ]),
    );
  }
}
