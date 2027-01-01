import 'package:flutter/material.dart';

import '../../../core/constants/story_music.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/web_audio.dart';
import '../../../models/post.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/l10n/tr.dart';

/// The app's own track a post names; null without music or for a title
/// this build does not have.
StorySong? postSong(Post post) =>
    bundledStorySong(post.musicTitle, post.musicArtist);

/// Whether the feed plays sound (videos and post music). Off until the
/// person turns it on, as on Instagram; the same switch everywhere.
final ValueNotifier<bool> feedSoundMuted = ValueNotifier<bool>(true);

/// One post's music at a time, for the whole app.
class PostMusicPlayer {
  PostMusicPlayer._();
  static final PostMusicPlayer instance = PostMusicPlayer._();

  final WebAudio _audio = WebAudio();
  Object? _owner;
  String? _url;

  /// The track playing now, if any (for tests and the label).
  String? get playing => _url;

  void claim(Object owner, String url) {
    if (identical(_owner, owner) && _url == url) return;
    _owner = owner;
    _url = url;
    _audio.play(url, loop: true, volume: 0.9);
  }

  void release(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _url = null;
    _audio.stop();
  }
}

/// Plays [song] while [child] is mostly on screen, the sound is on and the
/// page is in front (not covered, app not in the background). Another
/// post's music takes over as it scrolls into view.
class PostMusic extends StatefulWidget {
  final StorySong song;
  final bool muted;

  /// False while the page holding it is not the current one (a viewer).
  final bool active;

  /// Measure the share of [child] on screen (a scrolling feed). A page that
  /// is the whole screen passes false.
  final bool measure;
  final Widget child;
  const PostMusic(
      {super.key,
      required this.song,
      required this.muted,
      this.active = true,
      this.measure = true,
      required this.child});

  @override
  State<PostMusic> createState() => _PostMusicState();
}

class _PostMusicState extends State<PostMusic> with WidgetsBindingObserver {
  ScrollPosition? _position;
  bool _visible = false;
  bool _onstage = true;
  bool _resumed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _resumed = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _onstage = TickerMode.valuesOf(context).enabled;
    final next = widget.measure ? Scrollable.maybeOf(context)?.position : null;
    if (!identical(next, _position)) {
      _position?.removeListener(_check);
      _position = next?..addListener(_check);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void didUpdateWidget(covariant PostMusic old) {
    super.didUpdateWidget(old);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
    _sync();
  }

  void _check() {
    if (!mounted) return;
    _visible = !widget.measure || _mostlyOnScreen();
    _sync();
  }

  bool _mostlyOnScreen() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return false;
    final screen = MediaQuery.sizeOf(context).height;
    final top = box.localToGlobal(Offset.zero).dy;
    final shown =
        (top + box.size.height).clamp(0.0, screen) - top.clamp(0.0, screen);
    return box.size.height > 0 && shown / box.size.height >= 0.6;
  }

  void _sync() {
    final play =
        widget.active && !widget.muted && _visible && _onstage && _resumed;
    if (play) {
      PostMusicPlayer.instance.claim(this, widget.song.url);
    } else {
      PostMusicPlayer.instance.release(this);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _position?.removeListener(_check);
    PostMusicPlayer.instance.release(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// "♪ Үүр цайх · Night Owl" under the author's name. [onDark] for the
/// full-screen viewer.
class PostMusicLabel extends StatelessWidget {
  final StorySong song;
  final bool onDark;
  final VoidCallback? onTap;
  const PostMusicLabel(
      {super.key, required this.song, this.onDark = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final color = onDark ? Colors.white : AppColors.textSecondary;
    final label = Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(Icons.music_note_rounded, size: 13, color: color),
      const SizedBox(width: 3),
      Flexible(
          child: Text('${tr(song.title)} · ${song.artist}',
              key: const ValueKey('post-music-label'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  AppTextStyles.bodyXs.copyWith(fontSize: 12, color: color))),
    ]);
    return Semantics(
        label: tr('Дуу: {0}, {1}', [tr(song.title), song.artist]),
        button: onTap != null,
        excludeSemantics: true,
        child: onTap == null
            ? label
            : GestureDetector(
                behavior: HitTestBehavior.opaque, onTap: onTap, child: label));
  }
}

/// The music picker of the post composer: every track with a short
/// listen; tapping one chooses it. Returns the chosen track, or null for
/// "no music" (the sheet's own button), or the unchanged choice when closed.
Future<({bool changed, StorySong? song})> pickPostSong(BuildContext context,
    {StorySong? current}) async {
  final preview = WebAudio();
  try {
    final result = await showAppSheet<({StorySong? song})>(
      context: context,
      backgroundColor: AppColors.bgElevated,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => _SongSheet(current: current, preview: preview),
    );
    if (result == null) return (changed: false, song: current);
    return (changed: true, song: result.song);
  } finally {
    preview.stop();
  }
}

class _SongSheet extends StatefulWidget {
  final StorySong? current;
  final WebAudio preview;
  const _SongSheet({required this.current, required this.preview});
  @override
  State<_SongSheet> createState() => _SongSheetState();
}

class _SongSheetState extends State<_SongSheet> {
  String? _listening;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A call covers the sheet: nothing under it may be heard.
    if (!TickerMode.valuesOf(context).enabled && _listening != null) {
      widget.preview.stop();
      _listening = null;
    }
  }

  void _listen(StorySong song) {
    if (_listening == song.url) {
      widget.preview.stop();
      setState(() => _listening = null);
    } else {
      widget.preview.play(song.url, loop: true);
      setState(() => _listening = song.url);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  Expanded(
                      child: Text(tr('Дуу нэмэх'),
                          style: AppTextStyles.h3
                              .copyWith(color: AppColors.textPrimary))),
                  if (widget.current != null)
                    TextButton(
                        key: const ValueKey('post-music-remove'),
                        onPressed: () =>
                            Navigator.pop(context, (song: null as StorySong?)),
                        child: Text(tr('Хасах'),
                            style: const TextStyle(color: AppColors.error))),
                ]),
                Text(tr('▶ дарж сонсоод, дуун дээр дарж сонгоно.'),
                    style: AppTextStyles.bodyXs
                        .copyWith(color: AppColors.textSecondary)),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * 0.55),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: kPostSongs.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (_, i) {
                      final song = kPostSongs[i];
                      final chosen = widget.current?.url == song.url;
                      final listening = _listening == song.url;
                      return Material(
                        color: chosen
                            ? AppColors.accentStart.withValues(alpha: 0.16)
                            : AppColors.bgSurface,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(AppRadii.md),
                            side: BorderSide(
                                color: chosen
                                    ? AppColors.accentStart
                                    : AppColors.hairline)),
                        child: InkWell(
                          key: ValueKey('post-song-$i'),
                          borderRadius: BorderRadius.circular(AppRadii.md),
                          onTap: () => Navigator.pop(
                              context, (song: song as StorySong?)),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(6, 6, 12, 6),
                            child: Row(children: [
                              IconButton(
                                  key: ValueKey('post-song-listen-$i'),
                                  tooltip: listening ? tr('Зогсоох') : tr('Сонсох'),
                                  onPressed: () => _listen(song),
                                  icon: Icon(
                                      listening
                                          ? Icons.pause_circle_filled_rounded
                                          : Icons.play_circle_fill_rounded,
                                      size: 34,
                                      color: AppColors.accentStart)),
                              const SizedBox(width: 6),
                              Expanded(
                                  child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                    Text(tr(song.title),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: AppTextStyles.bodyMd.copyWith(
                                            color: AppColors.textPrimary,
                                            fontWeight: FontWeight.w600)),
                                    Text(song.artist,
                                        style: AppTextStyles.bodyXs.copyWith(
                                            color: AppColors.textSecondary)),
                                  ])),
                              if (chosen)
                                const Icon(Icons.check_circle_rounded,
                                    color: AppColors.accentStart, size: 22),
                            ]),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ]),
        ),
      );
}
