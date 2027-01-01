import 'dart:async';

import '../../../core/widgets/content_review_notice.dart';
import '../../profile/services/safety_controls.dart';
import '../../profile/widgets/block_report_sheet.dart';
import '../../profile/widgets/mute_sheet.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../discovery/services/discovery_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/widgets/authorized_media.dart';
import '../../../core/utils/web_audio.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/dark_system_ui.dart';
import '../../../core/widgets/keyboard_dismiss_area.dart' show closeKeyboard;
import '../../../core/widgets/network_video.dart' show isVideoUrl;
import '../../../core/widgets/pinch_zoom.dart';
import '../../dm/widgets/search_field.dart';
import '../../../core/services/supabase_service.dart';
import '../../../models/story.dart';
import '../providers/stories_provider.dart';
import '../widgets/highlights_row.dart' show addToHighlight;
import '../widgets/mention_picker.dart' show maxStoryMentions;
import '../widgets/story_edit_sheet.dart';
import '../widgets/story_overlays.dart';
import '../widgets/story_poll.dart';
import '../widgets/story_sticker.dart';
import '../widgets/story_video.dart';
import '../../map/providers/venue_story_activity_provider.dart';
import '../../../core/constants/story_music.dart';
import '../../../core/widgets/owl_sticker.dart';
import '../../../models/user_profile.dart';
import '../../../core/l10n/tr.dart';

class StoryViewerScreen extends StatefulWidget {
  final List<StoryRing> rings;
  final int initialRingIndex;

  /// The name of the highlight these stories are kept in. Their 24 hours are
  /// over: nothing is counted as seen or liked, and the date is shown.
  final String? highlight;

  const StoryViewerScreen({
    super.key,
    required this.rings,
    this.initialRingIndex = 0,
    this.highlight,
  });

  @override
  State<StoryViewerScreen> createState() => _StoryViewerScreenState();
}

/// The phone's own bars are back. Android 7 to 9 do not know edgeToEdge: they
/// would stay hidden there in the whole app, and are told in the older way.
void _showBars() {
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
      overlays: SystemUiOverlay.values);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
}

class _StoryViewerScreenState extends State<StoryViewerScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  /// The rings as they are now: my own story may be changed or deleted here.
  late final List<StoryRing> _rings = [...widget.rings];
  late int _ringIndex;
  int _storyIndex = 0;
  late AnimationController _progressCtrl;

  /// The story whose picture or video is on the screen. Any other is still
  /// loading, and its time does not run yet.
  String? _shown;
  bool get _waiting => _shown != _currentStory.id;

  /// A call covers the app, or the app is away. The story waits silently and
  /// goes on afterwards only if it was running.
  bool _covered = false, _away = false, _goesOn = false;
  final _replyCtrl = TextEditingController();
  // Owned here: the viewers sheet still builds its field while it slides away.
  final _viewersSearch = TextEditingController();
  final _replyFocus = FocusNode();
  final WebAudio _musicPlayer = WebAudio();
  String? _playingMusicUrl;
  // story_id → лайк дарсан эсэх (одоогийн харагдаж буй story-ийн төлөв)
  final Map<String, bool> _likedMap = {};

  /// A story that tags many shows a few names until it is asked for all.
  static const _taggedShown = 4;
  bool _allTagged = false;

  // Видео удирдлага
  final ValueNotifier<bool> _videoPaused = ValueNotifier<bool>(false);
  // Browsers block autoplay with sound, so only the web starts muted and
  // unlocks on the first gesture; the app plays a video's sound right away.
  final ValueNotifier<bool> _videoMuted = ValueNotifier<bool>(kIsWeb);
  bool _userMuted = false; // хэрэглэгч speaker-ээр өөрөө хаасан
  bool _soundUnlocked = !kIsWeb;

  /// How far the video is, and where it is sent back to.
  final _videoProgress = ValueNotifier<double>(0);
  final _videoSeek = ValueNotifier<double?>(null);

  /// Whether the clock gives this story its time. A video that plays takes its
  /// own: on a slow line it stands still, and its bar with it.
  bool _timed = true;

  // Доош чирж хаах
  double _dragY = 0, _dragX = 0;
  bool _dragging = false;
  // A pinch resumes only a story that was running when it began.
  bool _zoomResumes = false;
  bool _zooming = false;

  // Viewer-ийг root navigator дээр pageless route-оор push хийдэг тул
  // GoRouter-ийн context.pop() биш яг энэ navigator-оос хаана.
  // Давхар дуудагдвал (чирэлт + progress дуусах) доорх хуудсыг pop хийхгүй.
  bool _closed = false;

  /// [result] true: the author wants to change this highlight.
  void _close([bool? result]) {
    if (_closed || !mounted) return;
    _closed = true;
    _progressCtrl.stop();
    // A page opened over the story (a profile) stays: only the viewer goes.
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      Navigator.of(context).removeRoute(route);
    } else {
      Navigator.of(context).pop(result);
    }
  }

  String get _myId => SupabaseService.currentUser?.id ?? '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ringIndex = widget.initialRingIndex;
    _storyIndex = _currentRing.firstNew;
    // Цаг хэмждэг таймер: системийн "animation унтраах" тохиргоо (0x) үед
    // Flutter normal controller-ийн хугацааг 5% болгодог тул preserve —
    // 5 секундийн story жинхэнэ 5 секунд үргэлжилнэ.
    _progressCtrl = AnimationController(
      vsync: this,
      animationBehavior: AnimationBehavior.preserve,
    );
    // Зөвхөн жинхэнэ дуустал л дараагийн story руу шилжинэ.
    // (stop() дуудахад .then() callback давхар ажиллаж story-г хурдасгадаг
    //  байсныг status listener-ээр зассан.)
    _progressCtrl.addStatusListener((s) {
      if (s == AnimationStatus.completed &&
          _progressCtrl.value == 1.0 &&
          mounted) {
        _nextStory();
      }
    });
    _videoProgress.addListener(_followVideo);
    _replyFocus.addListener(() {
      if (_replyFocus.hasFocus) _pause();
    });
    _startProgress();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersive);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cover();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden) _away = true;
    if (state == AppLifecycleState.resumed) _away = false;
    _cover();
  }

  void _cover() {
    // Under a call TickerMode is off (call_layer.dart), as under a page.
    final covered = _away || !TickerMode.valuesOf(context).enabled;
    if (covered == _covered) return;
    if (covered) {
      _goesOn = !_videoPaused.value;
      _pause();
      _covered = true;
    } else {
      _covered = false;
      if (_goesOn) _resume();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _progressCtrl.dispose();
    _replyCtrl.dispose();
    _viewersSearch.dispose();
    _replyFocus.dispose();
    _musicPlayer.dispose();
    _videoPaused.dispose();
    _videoMuted.dispose();
    _videoProgress.dispose();
    _videoSeek.dispose();
    _showBars();
    super.dispose();
  }

  StoryRing get _currentRing => _rings[_ringIndex];
  Story get _currentStory => _currentRing.stories[_storyIndex];
  int get _totalStories => _currentRing.stories.length;
  bool get _isVideoStory =>
      _currentStory.mediaType == 'video' || isVideoUrl(_currentStory.mediaUrl);
  bool get _hasMusic =>
      storyMusicSource(
          musicUrl: _currentStory.musicUrl,
          musicTitle: _currentStory.musicTitle,
          musicArtist: _currentStory.musicArtist) !=
      null;

  // Идэвхтэй story-ийн хөгжмийг тааруулж тоглуулна
  void _syncMusic() {
    final url = storyMusicSource(
        musicUrl: _currentStory.musicUrl,
        musicTitle: _currentStory.musicTitle,
        musicArtist: _currentStory.musicArtist);
    if (url == null || url.isEmpty) {
      _playingMusicUrl = null;
      _musicPlayer.stop();
      return;
    }
    if (url == _playingMusicUrl) {
      _musicPlayer.resume();
      return;
    }
    _playingMusicUrl = url;
    _musicPlayer.play(url, loop: true);
  }

  // ── Түр зогсоох / үргэлжлүүлэх (progress + хөгжим + видео хамт) ──
  /// Sheet listing the people who saw [storyId], newest first. Gives the id
  /// of the one tapped, whose profile the caller opens.
  Future<String?> _showViewers(String storyId) async {
    Future<List<Map<String, dynamic>>> load() {
      final rows = SupabaseService.client
          .rpc('story_viewers', params: {'p_story': storyId})
          .timeout(const Duration(seconds: 10))
          .then((rows) => (rows as List).cast<Map<String, dynamic>>());
      // The sheet starts listening a frame later: a failure quicker than
      // that is still the sheet's to show, not an unheard error.
      rows.ignore();
      return rows;
    }

    var future = load();
    final search = _viewersSearch..clear();
    // Always-dark screen, so a dark sheet (DS-02); the theme draws the handle.
    return showAppSheet<String>(
      context: context,
      dark: true,
      builder: (sheet) => SafeArea(
        top: false,
        // Above the keyboard while a name is typed.
        minimum: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * .6),
          child: StatefulBuilder(
              builder: (_, setSheet) =>
                  FutureBuilder<List<Map<String, dynamic>>>(
            future: future,
            builder: (_, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: CircularProgressIndicator()));
              }
              final rows = snap.data ?? const [];
              final query = search.text.trim().toLowerCase();
              final shown = [
                for (final r in rows)
                  if ((r['username'] as String? ?? '')
                      .toLowerCase()
                      .contains(query))
                    r
              ];
              return Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Row(children: [
                    const Icon(Icons.visibility_outlined, size: 20),
                    const SizedBox(width: 8),
                    Text(
                        snap.hasError
                            ? tr('Ачаалж чадсангүй')
                            : tr('{0} хүн үзсэн', [rows.length]),
                        style: const TextStyle(
                            fontWeight: FontWeight.w700, fontSize: 16)),
                  ]),
                ),
                // The list did not come: it can be asked for again without
                // closing the sheet.
                if (snap.hasError)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 4, bottom: 8),
                      child: TextButton(
                          key: const ValueKey('story-viewers-retry'),
                          onPressed: () => setSheet(() {
                                future = load();
                              }),
                          child: Text(tr('Дахин оролдох'))),
                    ),
                  ),
                if (rows.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: SearchField(
                        key: const ValueKey('story-viewers-search'),
                        controller: search,
                        onChanged: (_) => setSheet(() {}),
                        hint: tr('Нэрээр хайх...')),
                  ),
                if (rows.isNotEmpty && shown.isEmpty)
                  Padding(
                      padding: const EdgeInsets.all(24), child: Text(tr('Олдсонгүй'))),
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: shown.length,
                    itemBuilder: (_, i) {
                      final r = shown[i];
                      final name = r['username'] as String? ?? '';
                      return ListTile(
                        leading: AppAvatar(
                            imageUrl: r['avatar_url'] as String?,
                            initial: name.isEmpty ? '?' : name[0].toUpperCase(),
                            size: 40),
                        title: Text(name),
                        // The quickest way to keep somebody from my stories.
                        trailing: IconButton(
                            key: ValueKey('story-hide-${r['viewer_id']}'),
                            tooltip: tr('Story-гоо нуух'),
                            icon: const Icon(Icons.visibility_off_outlined),
                            onPressed: () => _hideMineFrom(
                                sheet, '${r['viewer_id']}', name)),
                        onTap: () =>
                            Navigator.pop(sheet, r['viewer_id'] as String?),
                      );
                    },
                  ),
                ),
              ]);
            },
          )),
        ),
      ),
    );
  }

  /// What I can do with my own story: change it or take it away.
  Future<void> _ownStoryMenu() async {
    final story = _currentStory;
    _unlockSound();
    _pause();
    final choice = await showAppSheet<String>(
      context: context,
      dark: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              key: const ValueKey('story-highlight'),
              leading: const Icon(Icons.bookmark_add_outlined),
              title: Text(tr('Highlight-д нэмэх')),
              subtitle: Text(tr('24 цагийн дараа ч профайлд үлдэнэ')),
              onTap: () => Navigator.pop(sheet, 'highlight')),
          ListTile(
              key: const ValueKey('story-edit'),
              leading: const Icon(Icons.edit_outlined),
              title: Text(tr('Засах')),
              subtitle: Text(tr('Тайлбар, байршил, тэмдэглэсэн хүмүүс')),
              onTap: () => Navigator.pop(sheet, 'edit')),
          ListTile(
              key: const ValueKey('story-delete'),
              leading: const Icon(Icons.delete_outline_rounded),
              title: Text(tr('Устгах')),
              iconColor: AppColors.dangerDark,
              textColor: AppColors.dangerDark,
              onTap: () => Navigator.pop(sheet, 'delete')),
        ]),
      ),
    );
    if (!mounted || _closed) return;
    if (choice == 'highlight') await addToHighlight(context, story);
    if (!mounted || _closed) return;
    if (choice == 'edit') await _editStory(story);
    if (choice == 'delete' && await _deleteStory(story)) return;
    if (mounted && !_closed) _resume();
  }

  /// Hides my stories from one of the people who saw this one, once sure.
  Future<void> _hideMineFrom(BuildContext sheet, String id, String name) async {
    final sure = await showDialog<bool>(
      context: sheet,
      builder: (dialog) => AlertDialog(
        title: Text(tr('Story-гоо @{0}-с нуух уу?', [name])),
        content: Text(tr('Таны бүх story түүнд харагдахгүй. Тэр мэдэхгүй. '
            'Тохиргоо › Нууцлал дотроос буцааж болно.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('Болих'))),
          FilledButton(
              key: const ValueKey('story-hide-confirm'),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('Нуух'))),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await setStoryHiddenFrom(context, userId: id, username: name, hidden: true);
  }

  /// What I can do with somebody else's story.
  Future<void> _otherStoryMenu() async {
    final story = _currentStory;
    final name = _currentRing.author.username ?? '';
    _unlockSound();
    _pause();
    final choice = await showAppSheet<String>(
      context: context,
      dark: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              key: const ValueKey('story-mute'),
              leading: const Icon(Icons.volume_off_outlined),
              title: Text(tr('@{0}-ийн story-г нуух', [name])),
              subtitle: Text(tr('Мөрөнд дахин гарахгүй. Тэр мэдэхгүй.')),
              onTap: () => Navigator.pop(sheet, 'mute')),
          ListTile(
              key: const ValueKey('story-hide-mine'),
              leading: const Icon(Icons.visibility_off_outlined),
              title: Text(tr('Story-гоо @{0}-с нуух', [name])),
              subtitle: Text(tr('Таны story түүнд харагдахгүй')),
              onTap: () => Navigator.pop(sheet, 'hide')),
          ListTile(
              key: const ValueKey('story-report'),
              leading: const Icon(Icons.flag_outlined),
              title: Text(tr('Мэдээлэх')),
              iconColor: AppColors.dangerDark,
              textColor: AppColors.dangerDark,
              onTap: () => Navigator.pop(sheet, 'report')),
        ]),
      ),
    );
    if (!mounted || _closed) return;
    switch (choice) {
      case 'mute':
        if (await _muteStories(story.userId, name)) return;
      case 'hide':
        await setStoryHiddenFrom(context,
            userId: story.userId, username: name, hidden: true);
      case 'report':
        await showReportSheet(context,
            targetType: 'story',
            targetId: story.id,
            authorId: story.userId,
            authorName: name);
    }
    if (mounted && !_closed) _resume();
  }

  /// Takes this person's stories out of my row and goes on to the next
  /// person. False when that did not work.
  Future<bool> _muteStories(String userId, String name) async {
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      final before = await container.read(mutesProvider.future);
      await container.read(safetyControlsProvider).setMute(userId,
          posts: before[userId]?.posts ?? false, stories: true);
      refreshAfterMute(container.invalidate);
    } catch (_) {
      _say(tr('Хадгалж чадсангүй. Дахин оролдоно уу.'), failed: true);
      return false;
    }
    if (!mounted) return true;
    _say(tr('@{0}-ийн story мөрөнд харагдахгүй боллоо', [name]));
    _nextRing();
    return true;
  }

  Future<void> _editStory(Story story) async {
    final changed = await showStoryEditSheet(context, story);
    if (changed == null || !mounted) return;
    final ring = _currentRing;
    setState(() => _rings[_ringIndex] = StoryRing(
        userId: ring.userId,
        author: ring.author,
        stories: [
          for (final other in ring.stories)
            other.id == story.id ? changed : other
        ],
        hasUnseenStories: ring.hasUnseenStories));
    _refreshPlaces();
    _say(tr('Story засагдлаа'));
  }

  /// True when the story is gone and the next one, or nothing, is showing.
  Future<bool> _deleteStory(Story story) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(tr('Story-г устгах уу?')),
        content: Text(tr('Бүх хүнээс алга болно. Буцааж болохгүй.')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(tr('Болих'))),
          FilledButton(
              key: const ValueKey('story-delete-confirm'),
              style: FilledButton.styleFrom(
                  backgroundColor: AppColors.dangerFill,
                  foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(tr('Устгах'))),
        ],
      ),
    );
    if (sure != true || !mounted) return false;
    try {
      await StoryService.delete(story.id);
    } catch (_) {
      _say(tr('Устгаж чадсангүй. Дахин оролдоно уу.'), failed: true);
      return false;
    }
    if (!mounted) return true;
    _refreshPlaces();
    _say(tr('Story устлаа'));
    final ring = _currentRing;
    final left = [
      for (final other in ring.stories)
        if (other.id != story.id) other
    ];
    if (left.isEmpty) {
      _close();
      return true;
    }
    setState(() {
      _rings[_ringIndex] = StoryRing(
          userId: ring.userId,
          author: ring.author,
          stories: left,
          hasUnseenStories: ring.hasUnseenStories);
      _storyIndex = _storyIndex.clamp(0, left.length - 1);
    });
    _startProgress();
    return true;
  }

  /// The map counts the stories of a place.
  void _refreshPlaces() => ProviderScope.containerOf(context, listen: false)
      .invalidate(venueStoryActivityProvider);

  void _say(String text, {bool failed = false}) {
    if (!mounted) return;
    // dangerFill дээр цагаан текст (Day-ийн SnackBar текст бараан тул).
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(text,
            style: failed ? const TextStyle(color: Colors.white) : null),
        duration: const Duration(seconds: 2),
        behavior: SnackBarBehavior.floating,
        backgroundColor: failed ? AppColors.dangerFill : null));
  }

  void _pause() {
    _progressCtrl.stop();
    _musicPlayer.pause();
    _videoPaused.value = true;
  }

  void _resume() {
    if (_covered) {
      _goesOn = true;
      return;
    }
    // It never runs on behind the open keyboard.
    if (_replyFocus.hasFocus) closeKeyboard();
    _musicPlayer.resume();
    _videoPaused.value = false;
    if (!_waiting && _timed) _progressCtrl.forward();
  }

  // Эхний хэрэглэгчийн gesture дээр дууг нээнэ (autoplay unlock)
  void _unlockSound() {
    if (_soundUnlocked) return;
    _soundUnlocked = true;
    if (!_userMuted) _videoMuted.value = false;
  }

  void _toggleMute() {
    _soundUnlocked = true;
    // Music is not held back by the web autoplay mute, so on a photo the
    // button flips the user's own choice.
    final nowMuted = !(_isVideoStory ? _videoMuted.value : _userMuted);
    _videoMuted.value = nowMuted;
    // Kept by the player, so the next story's track starts muted too.
    _musicPlayer.setMuted(nowMuted);
    setState(() => _userMuted = nowMuted);
  }

  Future<void> _sendReply(String body) async {
    final text = body.trim();
    final authorId = _currentRing.userId;
    if (text.isEmpty || _myId.isEmpty || authorId == _myId) return;
    _replyCtrl.clear();
    _replyFocus.unfocus();
    try {
      await DiscoveryService().send(authorId, text, story: _currentStory.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(tr('Илгээлээ')),
            duration: const Duration(seconds: 1),
            behavior: SnackBarBehavior.floating));
      }
    } catch (error) {
      if (mounted) {
        // A timeout may still have delivered it, and the field outlives this
        // story: putting it back invites a double or misdirected resend.
        final unsure = error is TimeoutException;
        if (!unsure && _currentRing.userId == authorId) _replyCtrl.text = text;
        // dangerFill дээр цагаан текст (Day-ийн SnackBar текст бараан тул).
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                unsure
                    ? tr('Илгээсэн эсэхийг баталж чадсангүй. Давтан илгээхээс өмнө яриагаа шалгаарай.')
                    : tr('Илгээж чадсангүй'),
                style: const TextStyle(color: Colors.white)),
            backgroundColor: AppColors.dangerFill));
      }
    }
    // үргэлжлүүлэх (дуустал нь status listener шилжүүлнэ), unless something
    // else holds the story now: a profile or sheet resumes it when it closes,
    // a pinch when it is let go, and a second reply being typed must not see
    // the story move on to the next person.
    if (!mounted ||
        _closed ||
        _replyFocus.hasFocus ||
        !(ModalRoute.of(context)?.isCurrent ?? false)) {
      return;
    }
    if (_zooming) {
      _zoomResumes = true;
    } else {
      _resume();
    }
  }

  void _startProgress() {
    _allTagged = false;
    _progressCtrl.reset();
    _videoPaused.value = false;
    // Бага/буруу утганаас хамгаалж хязгаар тавина — зураг ~5с,
    // видеог хадгалсан бодит уртаар (metadata ирэхэд дахин нарийвчилна).
    final secs = _isVideoStory
        ? _currentStory.duration.clamp(3, 90)
        : _currentStory.duration.clamp(5, 30);
    _progressCtrl.duration = Duration(seconds: secs.toInt());
    if (_waiting) {
      _shown = null; // also when it was here before: it loads again
      _timed = true;
    } else if (_timed) {
      _progressCtrl.forward(); // the same story from its beginning
    } else {
      _videoSeek
        ..value = null
        ..value = 0;
    }
    _syncMusic();
    if (widget.highlight != null) return;
    _loadLiked(_currentStory.id);
  }

  /// The picture or video is there, or will not come ([failed]): the time of
  /// the story starts. One that never came was not seen.
  void _mediaShown({bool failed = false}) {
    if (!_waiting) return;
    _shown = _currentStory.id;
    if (_timed && !_videoPaused.value) _progressCtrl.forward();
    if (failed || widget.highlight != null) return;
    StoryService.markViewed(_currentStory.id);
  }

  /// [_mediaShown] for a photo, which is known while it is being built.
  void _photoShown(Story story, {bool failed = false}) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || story.id != _currentStory.id) return;
        _mediaShown(failed: failed);
      });

  /// The video is there. Its length is kept for a clock that may have to go on
  /// for it.
  void _onVideoDuration(double secs) {
    if (!mounted) return;
    _timed = false;
    _progressCtrl
      ..stop()
      ..duration = Duration(milliseconds: (secs.clamp(1, 120) * 1000).round());
    _mediaShown();
  }

  /// It will not come, or it broke off: the clock takes over, so that it does
  /// not hold up the others.
  void _onVideoFailed() {
    if (!mounted) return;
    _timed = true;
    if (_waiting) return _mediaShown(failed: true);
    if (!_videoPaused.value) _progressCtrl.forward();
  }

  void _followVideo() {
    if (_timed) return;
    // As long as it takes until the player tells the next one.
    _progressCtrl.animateTo(_videoProgress.value,
        duration: const Duration(milliseconds: kIsWeb ? 250 : 100));
  }

  // Лайкийн төлөвийг ачаална — хэрэглэгч түрүүлж дарсан бол дарж бичихгүй
  Future<void> _loadLiked(String storyId) async {
    if (_likedMap.containsKey(storyId)) return;
    final liked = await StoryService.isLiked(storyId);
    if (mounted) setState(() => _likedMap.putIfAbsent(storyId, () => liked));
  }

  // Зүрх дарж лайк toggle хийнэ (DM илгээхгүй); алдаа гарвал буцаана
  Future<void> _toggleLike() async {
    final id = _currentStory.id;
    // One request at a time for a story: a like and its undo sent together
    // could land in either order.
    if (!_likingStories.add(id)) return;
    final now = !(_likedMap[id] ?? false);
    HapticFeedback.lightImpact();
    setState(() => _likedMap[id] = now);
    final ok = await StoryService.toggleLike(id, now);
    _likingStories.remove(id);
    if (!ok && mounted) setState(() => _likedMap[id] = !now);
  }

  final _likingStories = <String>{};

  void _nextStory() {
    if (_storyIndex < _totalStories - 1) {
      setState(() => _storyIndex++);
      _startProgress();
    } else {
      _nextRing();
    }
  }

  void _prevStory() {
    if (_storyIndex > 0) {
      setState(() => _storyIndex--);
      _startProgress();
    } else if (_ringIndex > 0) {
      _dropReply();
      setState(() {
        _ringIndex--;
        _storyIndex = _rings[_ringIndex].stories.length - 1;
      });
      _startProgress();
    } else {
      // Хамгийн эхний story — Instagram шиг одоогийнхоо эхнээс дахин тоглуулна
      // (өмнө нь controller зогссон хэвээр үлдэж хөлддөг байсан)
      _startProgress();
    }
  }

  void _nextRing() {
    if (_ringIndex < _rings.length - 1) {
      _dropReply();
      setState(() {
        _ringIndex++;
        _storyIndex = _currentRing.firstNew;
      });
      _startProgress();
    } else {
      _close();
    }
  }

  /// To the person before this one, from their first story.
  void _prevRing() {
    if (_ringIndex > 0) {
      _dropReply();
      setState(() {
        _ringIndex--;
        _storyIndex = 0;
      });
    }
    _startProgress();
  }

  /// Another person is shown: words typed for the last one are not for them.
  void _dropReply() {
    _replyCtrl.clear();
    _replyFocus.unfocus();
  }

  void _holdForDrag() {
    _dragging = true;
    _progressCtrl.stop();
    _musicPlayer.pause();
    _videoPaused.value = true;
  }

  /// A pull to the left skips to the next person at once, to the right back
  /// to the one before; a short one lets the story go on.
  void _endSideDrag(double speed) {
    final pulled = _dragX;
    final skip = pulled.abs() > 70 ||
        (speed.abs() > 450 && pulled.abs() > 12 && speed.sign == pulled.sign);
    final forward = pulled < 0;
    if (!skip || (!forward && _ringIndex == 0)) {
      setState(() {
        _dragX = 0;
        _dragging = false;
      });
      _resume();
      return;
    }
    HapticFeedback.selectionClick();
    final last = forward && _ringIndex == _rings.length - 1;
    if (last) return _close();
    // The next person comes in from the side the finger pulled from.
    setState(() => _dragX =
        MediaQuery.sizeOf(context).width * (forward ? 0.4 : -0.4));
    forward ? _nextRing() : _prevRing();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        _dragX = 0;
        _dragging = false;
      });
    });
  }

  /// The story waits where it was until the profile is closed.
  /// Opens a page over the story, which waits meanwhile. The phone's own bar
  /// on top (clock, battery) is back as long as that page is open.
  Future<void> _openOver(String path) async {
    _unlockSound();
    _pause();
    _showBars();
    await context.push(path);
    if (!mounted || _closed) return;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersive);
    _resume();
  }

  @override
  Widget build(BuildContext context) =>
      DarkSystemUi(child: _buildPage(context));

  Widget _buildPage(BuildContext context) {
    final story = _currentStory;
    final author = _currentRing.author;
    final isVideo = _isVideoStory;
    final caption = splitStoryCaption(story.caption);
    final stickers = isVideo
        ? StorySticker.listFrom(story.stickers)
        : const <StorySticker>[];
    // Null for the stories of builds before 34: words at the bottom.
    final words = isVideo && caption.words.isNotEmpty
        ? StoryWordsPlace.from(story.stickers)
        : null;

    return Scaffold(
      backgroundColor: Colors.transparent,
      // The reply bar moves up by itself; the picture keeps its size.
      resizeToAvoidBottomInset: false,
      body: AnimatedContainer(
        duration: _dragging ? Duration.zero : const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        transform: Matrix4.translationValues(_dragX, _dragY, 0),
        color: Colors.black,
        child: GestureDetector(
          onTapUp: (d) {
            _unlockSound();
            // The first tap only puts the keyboard away.
            if (_replyFocus.hasFocus) return _resume();
            final x = d.globalPosition.dx;
            final w = MediaQuery.of(context).size.width;
            if (x < w * 0.35) {
              _progressCtrl.stop();
              _prevStory();
            } else if (x > w * 0.65) {
              _progressCtrl.stop();
              _nextStory();
            } else {
              // Center tap: pause/resume
              if (_videoPaused.value) {
                _resume();
              } else {
                _pause();
              }
            }
          },
          // onDoubleTap байхгүй: байвал Flutter товшилт бүрийг ~300 ms
          // саатуулдаг. Лайк нь доорх зүрх товчоор хийгдэнэ.
          onLongPressStart: (_) {
            _unlockSound();
            _pause();
          },
          onLongPressEnd: (_) => _resume(),
          // Доош чирж хаах
          onVerticalDragStart: (_) => _holdForDrag(),
          onVerticalDragUpdate: (d) =>
              setState(() => _dragY = (_dragY + d.delta.dy).clamp(0.0, 600.0)),
          onVerticalDragEnd: (_) {
            if (_dragY > 120) {
              _close();
            } else {
              setState(() {
                _dragY = 0;
                _dragging = false;
              });
              _resume();
            }
          },
          // Sideways: the next or the previous person, without waiting
          // for this one's stories to end.
          onHorizontalDragStart: (_) {
            _unlockSound();
            _holdForDrag();
          },
          onHorizontalDragUpdate: (d) =>
              setState(() => _dragX += d.primaryDelta ?? 0),
          onHorizontalDragEnd: (d) => _endSideDrag(d.primaryVelocity ?? 0),
          onHorizontalDragCancel: () {
            if (_dragging) _endSideDrag(0);
          },
          child: Stack(fit: StackFit.expand, children: [
            // ── Media (зураг эсвэл видео) ──
            // Two fingers pull it larger; the story waits meanwhile.
            PinchZoom(
              onZoom: (on) {
                _zooming = on;
                if (on) {
                  _zoomResumes = !_videoPaused.value;
                  _pause();
                } else if (_zoomResumes) {
                  _resume();
                }
              },
              child: isVideo
                  ? StoryVideoView(
                      key: ValueKey('story-${story.id}'),
                      url: story.mediaUrl,
                      height: MediaQuery.of(context).size.height,
                      loop: false,
                      paused: _videoPaused,
                      muted: _videoMuted,
                      progress: _videoProgress,
                      seek: _videoSeek,
                      onDuration: _onVideoDuration,
                      // Not once more when a tap has just gone on from it.
                      onEnded: () {
                        if (mounted && story.id == _currentStory.id) {
                          _nextStory();
                        }
                      },
                      onFailed: _onVideoFailed)
                  // The frame it had in the editor: filling a taller screen
                  // would cut off its left and right edges.
                  : Center(
                      child: AspectRatio(
                        aspectRatio: 9 / 16,
                        child: AuthorizedImage(
                          key: ValueKey('story-${story.id}'),
                          imageUrl: story.mediaUrl,
                          fit: BoxFit.cover,
                          onSize: (_) => _photoShown(story),
                          placeholder: (_, __) => const _ShimmerBox(),
                          // Эвдэрсэн зураг — emoji биш icon (DS-09), харанхуй дээр цайвар
                          errorWidget: (_, __, ___) {
                            _photoShown(story, failed: true);
                            return Container(
                              color: AppColors.bgElevatedDark,
                              child: const Center(
                                  child: Icon(AppIcons.imageBroken,
                                      color: AppColors.textTertiaryDark,
                                      size: 56)),
                            );
                          },
                        ),
                      ),
                    ),
            ),

            // ── Скрим давхарга — олон зогсоолтой зөөлөн шилжилт (дээд + доод) ──
            // Touches pass through to the picture, which two fingers zoom.
            // Not on the web: no zoom there, and the video's platform view
            // under it would win the taps.
            IgnorePointer(
                ignoring: !kIsWeb,
                child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.center,
                  colors: [
                    Color(0x99000000),
                    Color(0x33000000),
                    Colors.transparent
                  ],
                  stops: [0.0, 0.5, 1.0],
                ),
              ),
            )),
            IgnorePointer(
                ignoring: !kIsWeb,
                child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.center,
                  colors: [
                    Color(0x8C000000),
                    Color(0x2E000000),
                    Colors.transparent
                  ],
                  stops: [0.0, 0.55, 1.0],
                ),
              ),
            )),

            if (stickers.isNotEmpty)
              Positioned.fill(
                  key: const ValueKey('story-stickers'),
                  child: StoryStickersLayer(stickers: stickers)),
            if (words != null)
              Positioned.fill(
                  key: const ValueKey('story-words'),
                  child: StoryWordsLayer(
                      place: words, words: caption.words, onOpen: _openOver)),

            if (StoryPoll.from(story.poll) case final poll?)
              Positioned.fill(
                  key: ValueKey('story-poll-${story.id}'),
                  // On the same part of the screen as in the editor.
                  child: Center(
                      child: AspectRatio(
                          aspectRatio: isVideo
                              ? MediaQuery.sizeOf(context).aspectRatio
                              : 9 / 16,
                          child: StoryPollLayer(
                              storyId: story.id,
                              poll: poll,
                              onBusy: (busy) =>
                                  busy ? _pause() : _resume())))),

            // ── Progress bars ──
            Positioned(
              top: MediaQuery.of(context).padding.top + 10,
              left: 12, right: 12,
              // Нимгэн progress — идэвхтэй хэсэг үзүүр рүүгээ тодорч glow-той
              child: Row(
                children: List.generate(
                    _totalStories,
                    (i) => Expanded(
                          child: Container(
                            margin: const EdgeInsets.symmetric(horizontal: 2),
                            height: 2,
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(2),
                            ),
                            child: i < _storyIndex
                                ? Container(
                                    decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(2)))
                                : i == _storyIndex
                                    ? AnimatedBuilder(
                                        animation: _progressCtrl,
                                        builder: (_, __) =>
                                            FractionallySizedBox(
                                              alignment: Alignment.centerLeft,
                                              widthFactor: _progressCtrl.value,
                                              child: Container(
                                                  decoration: BoxDecoration(
                                                      gradient:
                                                          const LinearGradient(
                                                              colors: [
                                                            Colors.white70,
                                                            Colors.white
                                                          ]),
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              2),
                                                      boxShadow: [
                                                    BoxShadow(
                                                        color: Colors.white
                                                            .withValues(
                                                                alpha: 0.55),
                                                        blurRadius: 6),
                                                  ])),
                                            ))
                                    : const SizedBox.shrink(),
                          ),
                        )),
              ),
            ),

            // ── Author header ──
            Positioned(
              top: MediaQuery.of(context).padding.top + 22,
              left: 12,
              right: 4,
              child: Row(children: [
                // The picture or the name opens the person's profile.
                Expanded(
                    child: Semantics(
                  button: true,
                  label: tr('Профайл нээх'),
                  child: GestureDetector(
                    key: const ValueKey('story-author'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () =>
                        _openOver('/creator/${_currentStory.userId}'),
                    child: Row(children: [
                      AppAvatar(
                        imageUrl: author.avatarUrl,
                        initial: author.initial,
                        size: 36,
                        showRing: true,
                        onDark: true,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(UserProfile.labelOf(author, '—'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14)),
                          const SizedBox(height: 1),
                          if (story.userId == _myId)
                            ContentReviewNotice(
                                status: story.moderationStatus, onDark: true),
                          // Micro цагийн шошго
                          Text(
                              widget.highlight == null
                                  ? _timeAgo(story.createdAt)
                                  : '${widget.highlight} · ${_day(story.createdAt)}',
                              key: const ValueKey('story-time'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w500,
                                  letterSpacing: 0.3)),
                        ],
                      )),
                    ]),
                  ),
                )),
                if (story.closeFriends)
                  Semantics(
                    label: tr('Ойрын найзуудын story'),
                    child: Container(
                        key: const ValueKey('story-close-friends'),
                        padding: const EdgeInsets.all(5),
                        decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.closeFriends),
                        child: const Icon(Icons.star_rounded,
                            color: Colors.white, size: 16)),
                  ),
                if (story.userId == _myId)
                  IconButton(
                      key: const ValueKey('story-menu'),
                      tooltip: widget.highlight == null
                          ? tr('Засах, устгах')
                          : tr('Highlight засах'),
                      icon: Icon(
                          widget.highlight == null
                              ? AppIcons.more
                              : Icons.edit_outlined,
                          color: Colors.white),
                      onPressed: widget.highlight == null
                          ? _ownStoryMenu
                          : () => _close(true))
                else
                  IconButton(
                      key: const ValueKey('story-other-menu'),
                      tooltip: tr('Нуух, мэдээлэх'),
                      icon: const Icon(AppIcons.more, color: Colors.white),
                      onPressed: _otherStoryMenu),
                // Sound on/off: a video's own sound or a photo's music.
                if (isVideo || _hasMusic)
                  ValueListenableBuilder<bool>(
                      valueListenable: _videoMuted,
                      builder: (_, m, __) {
                        final muted = isVideo ? m : _userMuted;
                        return Semantics(
                          button: true,
                          label: muted ? tr('Дуу асаах') : tr('Дуу хаах'),
                          child: _Pressable(
                              onTap: _toggleMute,
                              // 11 + 22 + 11: a 44 px target.
                              child: Padding(
                                key: const ValueKey('story-sound'),
                                padding: const EdgeInsets.all(11),
                                child: Icon(
                                    muted
                                        ? Icons.volume_off_rounded
                                        : Icons.volume_up_rounded,
                                    color: Colors.white,
                                    size: 22),
                              )),
                        );
                      }),
                // Хаах 32 — 40px+ хүрэлтийн талбай
                Semantics(
                  button: true,
                  label: tr('Хаах'),
                  child: _Pressable(
                    onTap: _close,
                    child: const Padding(
                        padding: EdgeInsets.all(8),
                        child: Icon(AppIcons.close,
                            color: Colors.white, size: 32)),
                  ),
                ),
              ]),
            ),

            // ── Хөгжмийн шошго ──
            if (storyMusicSource(
                    musicUrl: story.musicUrl,
                    musicTitle: story.musicTitle,
                    musicArtist: story.musicArtist) !=
                null)
              StoryMusicLabel(
                  title: story.musicTitle, artist: story.musicArtist),

            // ── Доод хэсэг: venue/mention + caption + reply ──
            Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  child: Padding(
                      padding: EdgeInsets.only(
                          bottom: MediaQuery.of(context).viewInsets.bottom + 8,
                          left: 14,
                          right: 14,
                          top: 8),
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // A shared post: open it (Instagram's post sticker).
                            if (story.sharedPostId != null)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Center(
                                  child: InkWell(
                                    key: const ValueKey('story-shared-post'),
                                    borderRadius: BorderRadius.circular(AppRadii.pill),
                                    onTap: () => _openOver(
                                        '/post/${story.sharedPostId}'),
                                    child: _storyPill(Icons.grid_view_rounded,
                                        tr('Нийтлэлийг харах')),
                                  ),
                                ),
                              ),
                            if (story.venueName != null ||
                                story.mentionNames.isNotEmpty)
                              Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Wrap(
                                      alignment: WrapAlignment.center,
                                      spacing: 8,
                                      runSpacing: 6,
                                      children: [
                                        if (story.venueName != null)
                                          InkWell(
                                              onTap: story.venueRef == null
                                                  ? null
                                                  : () => _openOver(
                                                      '/place/${Uri.encodeComponent(story.venueRef!)}'),
                                              child: _storyPill(
                                                  AppIcons.venue,
                                                  story.venueName!)),
                                        // Each opens that person's profile.
                                        for (final person in story
                                            .mentionNames.entries
                                            .take(_allTagged
                                                ? maxStoryMentions
                                                : _taggedShown))
                                          InkWell(
                                              key: ValueKey(
                                                  'story-mention-${person.key}'),
                                              onTap: () => _openOver(
                                                  '/creator/${person.key}'),
                                              child: _storyPill(
                                                  Icons.alternate_email_rounded,
                                                  person.value)),
                                        if (!_allTagged &&
                                            story.mentionNames.length >
                                                _taggedShown)
                                          InkWell(
                                              key: const ValueKey(
                                                  'story-mentions-more'),
                                              onTap: () => setState(
                                                  () => _allTagged = true),
                                              child: _storyPill(
                                                  Icons.people_outline_rounded,
                                                  '+${story.mentionNames.length - _taggedShown}')),
                                      ])),
                            if ((caption.words.isNotEmpty && words == null) ||
                                (caption.sticker != null && stickers.isEmpty))
                              Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (caption.words.isNotEmpty &&
                                            words == null)
                                          StoryWords(caption.words,
                                              onOpen: _openOver),
                                        if (caption.sticker != null &&
                                            stickers.isEmpty)
                                          OwlSticker(caption.sticker!,
                                              size: 150, animated: true),
                                      ])),
                            // Own story: who saw it (Instagram "Activity").
                            if (story.userId == _myId)
                              Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton.icon(
                                  key: const ValueKey('story-viewers'),
                                  style: TextButton.styleFrom(
                                      foregroundColor: Colors.white),
                                  onPressed: () async {
                                    _pause();
                                    final id = await _showViewers(story.id);
                                    if (!mounted || _closed) return;
                                    if (id == null) {
                                      _resume();
                                    } else {
                                      await _openOver('/creator/$id');
                                    }
                                  },
                                  icon: const Icon(Icons.visibility_outlined,
                                      size: 20),
                                  label: Text(tr('Хэн үзсэн')),
                                ),
                              ),
                            // ── Түргэн реакц — Instagram маягийн emoji мөр
                            //    (reply талбар фокустай үед л гарч ирнэ; _sendReply-г
                            //     хэвээр ашиглана → DM болж илгээгдэнэ) ──
                            if (_currentRing.userId != _myId)
                              AnimatedBuilder(
                                  animation: _replyFocus,
                                  builder: (_, __) => AnimatedSwitcher(
                                        duration:
                                            const Duration(milliseconds: 180),
                                        transitionBuilder: (child, anim) =>
                                            FadeTransition(
                                                opacity: anim,
                                                child: SizeTransition(
                                                    sizeFactor: anim,
                                                    alignment:
                                                        Alignment.topCenter,
                                                    child: child)),
                                        child: _replyFocus.hasFocus
                                            ? Padding(
                                                key: const ValueKey(
                                                    'quick-reactions'),
                                                padding: const EdgeInsets.only(
                                                    bottom: 14),
                                                // Six pictures in one line:
                                                // larger text is for words.
                                                child: MediaQuery
                                                    .withNoTextScaling(
                                                        child: Row(
                                                    mainAxisAlignment:
                                                        MainAxisAlignment
                                                            .spaceEvenly,
                                                    children: [
                                                      for (final e in const [
                                                        '🔥',
                                                        '😂',
                                                        '😍',
                                                        '👏',
                                                        '🎉',
                                                        '💜'
                                                      ])
                                                        _Pressable(
                                                            onTap: () =>
                                                                _sendReply(e),
                                                            child: Text(e,
                                                                style: const TextStyle(
                                                                    fontSize:
                                                                        30))),
                                                    ])))
                                            : const SizedBox.shrink(
                                                key: ValueKey('no-reactions')),
                                      )),
                            // ── Reply — шилэн pill бар (зөвхөн бусдын story дээр) ──
                            if (_currentRing.userId != _myId)
                              Row(children: [
                                // Шилэн pill талбар — фокуслоход хүрээ гэрэлтэнэ
                                Expanded(
                                    child: AnimatedBuilder(
                                        animation: _replyFocus,
                                        builder: (_, __) => AnimatedContainer(
                                              duration: const Duration(
                                                  milliseconds: 180),
                                              decoration: BoxDecoration(
                                                  color: AppColors
                                                      .bgElevatedDark
                                                      .withValues(alpha: 0.72),
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          999),
                                                  border: Border.all(
                                                      color: _replyFocus
                                                              .hasFocus
                                                          ? Colors.white70
                                                          : AppColors
                                                              .hairline2Dark),
                                                  boxShadow:
                                                      AppColors.shadowCard),
                                              child: TextField(
                                                  controller: _replyCtrl,
                                                  focusNode: _replyFocus,
                                                  style: const TextStyle(
                                                      color: Colors.white),
                                                  textInputAction:
                                                      TextInputAction.send,
                                                  onSubmitted: _sendReply,
                                                  decoration: InputDecoration(
                                                    hintText:
                                                        tr('Мессеж илгээх...'),
                                                    hintStyle: TextStyle(
                                                        color: Colors.white
                                                            .withValues(
                                                                alpha: 0.55)),
                                                    filled: false,
                                                    isDense: true,
                                                    contentPadding:
                                                        const EdgeInsets
                                                            .symmetric(
                                                            horizontal: 18,
                                                            vertical: 13),
                                                    border: InputBorder.none,
                                                    enabledBorder:
                                                        InputBorder.none,
                                                    focusedBorder:
                                                        InputBorder.none,
                                                  )),
                                            ))),
                                if (widget.highlight == null)
                                  const SizedBox(width: 8),
                                // Зүрх — шилэн дугуй товч, дарахад pop анимац.
                                // Double-tap лайк хасагдсан тул лайкийн цорын ганц зам.
                                if (widget.highlight == null)
                                Semantics(
                                  button: true,
                                  toggled: _likedMap[story.id] ?? false,
                                  enabled: true,
                                  label: tr('Таалагдах'),
                                  child: _Pressable(
                                    onTap: _toggleLike,
                                    child: Container(
                                      width: 44,
                                      height: 44,
                                      decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: AppColors.bgElevatedDark
                                              .withValues(alpha: 0.72)),
                                      alignment: Alignment.center,
                                      child: TweenAnimationBuilder<double>(
                                          key: ValueKey(
                                              '${story.id}-${_likedMap[story.id] ?? false}'),
                                          tween: Tween(begin: 0.7, end: 1.0),
                                          duration:
                                              const Duration(milliseconds: 250),
                                          curve: Curves.easeOutBack,
                                          builder: (_, s, child) =>
                                              Transform.scale(
                                                  scale: s, child: child),
                                          // Харанхуй медиа дээр Day горимд ч likeOnMedia
                                          child: Icon(
                                              (_likedMap[story.id] ?? false)
                                                  ? AppIcons.likeActive
                                                  : AppIcons.like,
                                              color:
                                                  (_likedMap[story.id] ?? false)
                                                      ? AppColors.likeOnMedia
                                                      : Colors.white,
                                              size: 24)),
                                    )),
                                ),
                                const SizedBox(width: 8),
                                // Илгээх — градиент дугуй CTA + glow
                                Semantics(
                                  button: true,
                                  label: tr('Илгээх'),
                                  child: _Pressable(
                                      onTap: () => _sendReply(_replyCtrl.text),
                                      child: Container(
                                          width: 44,
                                          height: 44,
                                          decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              gradient:
                                                  AppColors.accentGradient,
                                              boxShadow: AppColors.glowShadow(
                                                  AppColors.accentStart)),
                                          alignment: Alignment.center,
                                          child: const Icon(AppIcons.send,
                                              color: Colors.white, size: 20))),
                                ),
                              ]),
                          ])),
                )),
          ]),
        ),
      ),
    );
  }

  // Venue/mention pill — шилэн glass хэв (bgElevated + hairline)
  Widget _storyPill(IconData icon, String text) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
          color: AppColors.bgElevatedDark.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(AppRadii.pill),
          boxShadow: AppColors.shadowCard),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, color: AppColors.neonCyanDark, size: 13),
        const SizedBox(width: 5),
        Flexible(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600))),
      ]));

  static String _day(DateTime dt) {
    final day = dt.toLocal();
    return '${day.year}.${day.month}.${day.day}';
  }

  String _timeAgo(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    // Not "0м өмнө": posts and comments say "Одоо" too.
    if (diff.inSeconds < 60) return tr('Одоо');
    if (diff.inMinutes < 60) return tr('{0}м өмнө', [diff.inMinutes]);
    return tr('{0}ц өмнө', [diff.inHours]);
  }
}

// Дарахад жижигрэх + hover курсор — веб мэдрэмж
class _Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const _Pressable({required this.child, this.onTap});
  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _down = false;
  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown:
            widget.onTap == null ? null : (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTapUp: (_) => setState(() => _down = false),
        onTap: widget.onTap,
        child: AnimatedScale(
            scale: _down ? 0.92 : 1.0,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            child: widget.child),
      ),
    );
  }
}

// Зураг ачаалах үеийн бүдэг skeleton (spinner-ийн оронд)
class _ShimmerBox extends StatefulWidget {
  const _ShimmerBox();
  @override
  State<_ShimmerBox> createState() => _ShimmerBoxState();
}

class _ShimmerBoxState extends State<_ShimmerBox>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (_, __) => Container(
          decoration: BoxDecoration(
              gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                const Color(0xFF14101f),
                Color.lerp(const Color(0xFF1e1630), const Color(0xFF2a1f42),
                    _c.value)!,
                const Color(0xFF14101f),
              ])),
        ),
      );
}
