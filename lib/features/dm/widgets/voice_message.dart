import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:video_player/video_player.dart';

import '../../../core/services/media_access.dart';
import '../../../core/services/screen_awake.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../calls/screens/call_screen.dart' show callLayerProvider;
import '../services/chat_attachments.dart';
import '../../../core/l10n/tr.dart';

/// Begins a voice message. It stands where the send button appears once
/// something is written.
class VoiceStartButton extends StatelessWidget {
  final VoidCallback? onTap;
  const VoiceStartButton({super.key, this.onTap});

  @override
  Widget build(BuildContext context) => SizedBox.square(
        dimension: 44,
        child: IconButton(
            key: const ValueKey('voice-start'),
            tooltip: tr('Дуут мессеж бичих'),
            onPressed: onTap,
            icon: Icon(Icons.mic_none_rounded,
                size: 22, color: AppColors.textSecondary)),
      );
}

/// Takes the composer's place while a voice message is recorded: throw it
/// away on the left, its length and loudness in the middle, send on the
/// right. Recording begins as soon as the bar is shown.
class VoiceRecordBar extends ConsumerStatefulWidget {
  /// Sends the clip. True when it was sent; otherwise the bar keeps it, so
  /// the person can try again without speaking again.
  final Future<bool> Function(VoiceClip clip) onSend;

  /// The bar is no longer needed. [message] says why when it was not the
  /// person's own choice.
  final void Function([String? message]) onClose;
  const VoiceRecordBar(
      {super.key, required this.onSend, required this.onClose});

  @override
  ConsumerState<VoiceRecordBar> createState() => _VoiceRecordBarState();
}

class _VoiceRecordBarState extends ConsumerState<VoiceRecordBar>
    with WidgetsBindingObserver {
  static const _bars = 28;
  static const _tick = Duration(milliseconds: 100);
  late final ScreenAwake _awake = ref.read(screenAwakeProvider);
  final _clock = Stopwatch();
  final _levels = <double>[];
  Timer? _timer;
  VoiceClip? _clip; // recorded and waiting to be sent
  bool _recording = false, _sending = false, _closed = false, _asking = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _awake.hold();
    _start();
  }

  Future<void> _start() async {
    if (ref.read(callLayerProvider) != null) {
      // The call has the microphone.
      await Future<void>.value();
      return _close(tr('Дуудлагын үеэр дуут мессеж бичих боломжгүй.'));
    }
    try {
      await VoiceRecorder.instance.start();
    } on VoiceNotAllowed {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(permissionHint(
            tr('Микрофоны зөвшөөрөл алга. Утасны тохиргооноос Night Owl-д зөвшөөрнө үү.')));
      }
      return _close();
    } catch (_) {
      return _close(tr('Дуу бичиж чадсангүй. Дахин оролдоно уу.'));
    }
    if (!mounted) {
      // Left the chat while the phone was asking for permission.
      unawaited(VoiceRecorder.instance.cancel());
      return;
    }
    HapticFeedback.lightImpact();
    _clock.start();
    setState(() => _recording = true);
    _timer = Timer.periodic(_tick, (_) => _onTick());
  }

  Future<void> _onTick() async {
    if (_clock.elapsed >= VoiceRecorder.maxLength) return _finish();
    final level = await VoiceRecorder.instance
        .level()
        .catchError((Object _) => 0.0);
    if (!mounted || !_recording) return;
    // A phone call, or a message that is played, has ended it: what is said
    // from here on would be lost without a word.
    if (level == null) return _finish();
    setState(() {
      _levels.add(level);
      if (_levels.length > _bars) _levels.removeAt(0);
    });
  }

  /// Ends the recording and keeps it, ready to send.
  Future<void> _finish({bool leaveSession = false}) async {
    if (!_recording) return;
    _recording = false;
    _timer?.cancel();
    _clock.stop();
    VoiceClip? clip;
    try {
      clip = await VoiceRecorder.instance.stop(leaveSession: leaveSession);
    } catch (_) {}
    if (!mounted) return;
    if (clip == null) {
      return _close(tr('Дуу бичиж чадсангүй. Дахин оролдоно уу.'));
    }
    if (clip.length < const Duration(milliseconds: 700)) {
      return _close(tr('Хэт богино байна. Дахин бичнэ үү.'));
    }
    setState(() => _clip = clip);
  }

  Future<void> _send() async {
    if (_sending) return;
    await _finish();
    final clip = _clip;
    if (!mounted || clip == null || _sending) return;
    setState(() => _sending = true);
    final sent = await widget.onSend(clip);
    if (!mounted) return;
    if (sent) return _close();
    setState(() => _sending = false);
  }

  void _close([String? message]) {
    if (!mounted || _closed) return;
    _closed = true;
    widget.onClose(message);
  }

  Future<void> _throwAway() async {
    if (_recording) {
      _recording = false;
      _timer?.cancel();
      try {
        await VoiceRecorder.instance.cancel();
      } catch (_) {}
    }
    _close();
  }

  /// Android's back ends the recording and asks before it is deleted.
  Future<void> _back() async {
    if (_asking) return;
    _asking = true;
    await _finish();
    if (!mounted || _closed) return;
    final sure = _clip == null ||
        await showDialog<bool>(
                context: context,
                builder: (dialog) => AlertDialog(
                        title: Text(tr('Дуут мессежийг устгах уу?')),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(dialog, false),
                              child: Text(tr('Болих'))),
                          FilledButton(
                              key: const ValueKey('voice-delete'),
                              style: FilledButton.styleFrom(
                                  backgroundColor: AppColors.dangerFill,
                                  foregroundColor: Colors.white),
                              onPressed: () => Navigator.pop(dialog, true),
                              child: Text(tr('Устгах'))),
                        ])) ==
            true;
    _asking = false;
    if (sure) _close();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Nobody is recorded behind a closed app.
    if (state == AppLifecycleState.paused) _finish();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _awake.release();
    if (_recording) {
      _recording = false;
      unawaited(VoiceRecorder.instance.cancel().catchError((_) {}));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(callLayerProvider, (_, call) {
      if (call != null) _finish(leaveSession: true);
    });
    final length = _clip?.length ?? _clock.elapsed;
    return PopScope(
      // One on its way arrives also when the chat is left. The iPhone has no
      // such button, and its edge swipe would stop working.
      canPop: _sending || defaultTargetPlatform != TargetPlatform.android,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: Padding(
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.x4, AppSpacing.x1, AppSpacing.x4, AppSpacing.x3),
      child: Row(children: [
        IconButton(
            key: const ValueKey('voice-cancel'),
            tooltip: tr('Дуут мессежийг устгах'),
            onPressed: _sending ? null : _throwAway,
            icon: Icon(Icons.delete_outline_rounded, color: AppColors.danger)),
        const SizedBox(width: AppSpacing.x1),
        Expanded(
          child: Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.x4),
            decoration: BoxDecoration(
                color: AppColors.bgSurface, borderRadius: AppRadii.lgR),
            child: Row(children: [
              Icon(
                  _clip == null
                      ? Icons.fiber_manual_record_rounded
                      : Icons.mic_rounded,
                  size: 16,
                  color:
                      _clip == null ? AppColors.danger : AppColors.accentText),
              const SizedBox(width: AppSpacing.x2),
              Semantics(
                liveRegion: _clip != null,
                child: Text(clockOf(length),
                    key: const ValueKey('voice-length'),
                    style: AppTextStyles.labelMd
                        .copyWith(color: AppColors.textPrimary)),
              ),
              const SizedBox(width: AppSpacing.x3),
              Expanded(
                child: SizedBox(
                  height: 28,
                  child: CustomPaint(
                      painter: _LevelPainter(
                          List.of(_levels), _bars, AppColors.accentText)),
                ),
              ),
            ]),
          ),
        ),
        const SizedBox(width: AppSpacing.x2),
        Semantics(
          button: true,
          label: tr('Дуут мессеж илгээх'),
          child: GestureDetector(
            key: const ValueKey('voice-send'),
            behavior: HitTestBehavior.opaque,
            onTap: _sending || (!_recording && _clip == null) ? null : _send,
            child: Container(
              width: 44,
              height: 44,
              decoration: const BoxDecoration(
                  shape: BoxShape.circle, gradient: AppColors.accentGradient),
              child: _sending
                  ? const Padding(
                      padding: EdgeInsets.all(AppSpacing.x3),
                      child: CircularProgressIndicator(
                          color: Colors.white, strokeWidth: 2))
                  : const Icon(AppIcons.send, color: Colors.white, size: 19),
            ),
          ),
        ),
      ]),
    ));
  }
}

class _LevelPainter extends CustomPainter {
  final List<double> levels;
  final int count;
  final Color color;
  const _LevelPainter(this.levels, this.count, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final step = size.width / count;
    final paint = Paint()
      ..color = color
      ..strokeWidth = step * .5
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < count; i++) {
      // The newest sound is on the right.
      final at = levels.length - count + i;
      final level = at < 0 ? 0.0 : levels[at];
      final half = (size.height / 2 - step) * level + 1;
      final x = step * (i + .5);
      canvas.drawLine(Offset(x, size.height / 2 - half),
          Offset(x, size.height / 2 + half), paint);
    }
  }

  @override
  bool shouldRepaint(_LevelPainter old) =>
      !listEquals(old.levels, levels) || old.color != color;
}

/// A voice message in a chat. The sound is fetched when it is first played,
/// and only one plays at a time.
class VoiceMessageTile extends StatefulWidget {
  final String url;

  /// The length its sender wrote; the file's own length replaces it.
  final Duration? length;
  final bool isMe;
  final BoxDecoration decoration;
  const VoiceMessageTile(
      {super.key,
      required this.url,
      required this.length,
      required this.isMe,
      required this.decoration});

  @override
  State<VoiceMessageTile> createState() => _VoiceMessageTileState();
}

class _VoiceMessageTileState extends State<VoiceMessageTile>
    with AutomaticKeepAliveClientMixin {
  static final _playing = ValueNotifier<Object?>(null);

  /// Who listens may read on: the row is kept while it plays out of sight.
  @override
  bool get wantKeepAlive => _player?.value.isPlaying ?? false;

  /// Kept for every voice message until the app is closed.
  static double _speed = 1;
  VideoPlayerController? _player;
  bool _loading = false;

  // A screen that turns itself off would stop the sound with it.
  late final ScreenAwake _awake =
      ProviderScope.containerOf(context, listen: false)
          .read(screenAwakeProvider);
  bool _awakeHeld = false;

  void _keepAwake(bool playing) {
    if (playing == _awakeHeld) return;
    _awakeHeld = playing;
    playing ? _awake.hold() : _awake.release();
  }

  @override
  void initState() {
    super.initState();
    _playing.addListener(_otherStarted);
  }

  void _otherStarted() {
    if (_playing.value != this) _player?.pause();
  }

  Future<void> _toggle() async {
    final player = _player;
    if (_loading) return;
    if (player != null) {
      if (player.value.isPlaying) return player.pause();
      _playing.value = this;
      await player.setPlaybackSpeed(_speed);
      return player.play();
    }
    setState(() => _loading = true);
    VideoPlayerController? next;
    try {
      final url = await ProviderScope.containerOf(context, listen: false)
          .read(authorizedMediaSignerProvider)(widget.url);
      next = VideoPlayerController.networkUrl(Uri.parse(url));
      await next.initialize();
      if (!mounted) return next.dispose();
      next.addListener(_onPlayer);
      _player = next;
      _playing.value = this;
      setState(() => _loading = false);
      await next.setPlaybackSpeed(_speed);
      await next.play();
    } catch (error) {
      debugPrint('voice message failed: $error');
      if (!identical(_player, next)) unawaited(next?.dispose());
      if (mounted) _failed();
    }
  }

  void _failed() {
    setState(() => _loading = false);
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Дуут мессежийг тоглуулж чадсангүй'))));
  }

  void _faster() {
    setState(() => _speed = _speed == 1
        ? 1.5
        : _speed == 1.5
            ? 2
            : 1);
    _player?.setPlaybackSpeed(_speed);
  }

  void _onPlayer() {
    final player = _player;
    if (!mounted || player == null) return;
    if (player.value.hasError) {
      // It never plays again. The next tap makes a new one, with a new address.
      _player = null;
      player.removeListener(_onPlayer);
      unawaited(player.dispose());
    }
    _keepAwake(wantKeepAlive);
    updateKeepAlive();
    if (_player == null) return _failed();
    if (player.value.isCompleted && !player.value.isPlaying) {
      // Back to the beginning, ready to be heard again.
      if (player.value.position > Duration.zero) player.seekTo(Duration.zero);
    }
    setState(() {});
  }

  @override
  void dispose() {
    _playing.removeListener(_otherStarted);
    if (_playing.value == this) _playing.value = null;
    _keepAwake(false);
    _player?.removeListener(_onPlayer);
    _player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final value = _player?.value;
    final playing = value?.isPlaying ?? false;
    final length = value?.duration ?? widget.length ?? Duration.zero;
    final position = value?.position ?? Duration.zero;
    final part = length == Duration.zero
        ? 0.0
        : (position.inMilliseconds / length.inMilliseconds).clamp(0.0, 1.0);
    final ink = widget.isMe ? Colors.white : AppColors.textPrimary;
    return Container(
      key: const ValueKey('voice-message'),
      width: 220,
      padding: const EdgeInsets.fromLTRB(
          AppSpacing.x1, AppSpacing.x1, AppSpacing.x4, AppSpacing.x1),
      decoration: widget.decoration,
      child: Row(children: [
        IconButton(
            tooltip: playing ? tr('Түр зогсоох') : tr('Дуут мессеж сонсох'),
            onPressed: _toggle,
            icon: _loading
                ? SizedBox(
                    width: 24,
                    height: 24,
                    child:
                        CircularProgressIndicator(strokeWidth: 2, color: ink))
                : Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 28, color: ink)),
        Expanded(
          child: ClipRRect(
            borderRadius: AppRadii.pillR,
            child: LinearProgressIndicator(
                value: part,
                minHeight: 4,
                color: ink,
                backgroundColor: ink.withValues(alpha: .25)),
          ),
        ),
        const SizedBox(width: AppSpacing.x3),
        // While it plays: how fast. The length stands there otherwise.
        if (playing)
          Semantics(
              button: true,
              label: tr('Сонсох хурд'),
              child: InkWell(
                  key: const ValueKey('voice-speed'),
                  borderRadius: AppRadii.pillR,
                  onTap: _faster,
                  child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.x2, vertical: AppSpacing.x3),
                      child: Text('${_speed == 1.5 ? '1.5' : _speed.toInt()}×',
                          style: AppTextStyles.labelMd.copyWith(
                              color: ink, fontWeight: FontWeight.w700)))))
        else
          Text(clockOf(position > Duration.zero ? position : length),
              style: AppTextStyles.labelSm.copyWith(color: ink)),
      ]),
    );
  }
}
