import 'dart:async';
import 'dart:typed_data';

import '../../../core/widgets/content_review_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:video_player/video_player.dart';

import '../../../core/services/media_access.dart' show postThumbnailSuffix;
import '../../../core/constants/photo_filters.dart';
import '../../../core/services/video_compress.dart'
    show canCompressVideo, canFilterVideo;
import '../../../core/widgets/video_filter_strip.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/utils/lost_pick.dart';
import '../../../core/utils/phone_app.dart';
import '../../../core/widgets/camera_choice.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/permission_hint.dart';
import '../../../core/widgets/photo_edit_screen.dart';
import '../../../core/router/app_router.dart' show AppRoutes;
import '../../auth/providers/auth_provider.dart';
import '../../discovery/widgets/venue_picker.dart';
import '../../feed/providers/feed_provider.dart';
import '../../feed/services/hashtags.dart' show hashtagsIn;
import '../../feed/widgets/story_video.dart' show videoFileDuration;
import '../../feed/widgets/tag_suggestions.dart';
import '../../map/providers/venue_story_activity_provider.dart';
import '../utils/post_media.dart';
import '../services/content_publication.dart';
import '../widgets/text_post_card.dart';
import '../widgets/post_music.dart';
import '../../../core/constants/story_music.dart' show StorySong;
import '../../../core/l10n/tr.dart';

const int _maxImages = 10;

/// Videos in one post: each is shrunk and uploaded in turn, so a post of
/// ten would take minutes. Photos fill the rest of the ten.
const int _maxVideos = 5;
// Файлын дээд хэмжээ — placeholder дээр амласантай нийцнэ
const int _maxVideoMb = 50; // Storage bucket limit
const int _maxImageBytes = 25 * 1024 * 1024; // 25MB

/// Where the phone makes a video smaller before it is sent, a larger one may
/// be chosen: a minute straight from the camera is often over 50MB.
int get _pickableVideoMb => canCompressVideo ? 400 : _maxVideoMb;

/// A longer video is over the limit also after it was made smaller: the phone
/// writes 2.8 megabits a second.
const int _maxLargeVideoSecs = 145;

class CreatePostScreen extends ConsumerStatefulWidget {
  final bool videoOnly;
  final ContentPublicationService? publicationService;
  final Future<List<PickedMediaFile>> Function(
      {bool multiple, int? limit, bool imagesOnly})? mediaPicker;

  /// Opens the camera for a photo or a video; replaced in tests.
  final Future<List<PickedMediaFile>> Function({required bool video})? camera;
  final VenueCatalogLoader? venueLoader;

  /// What was in the composer that Android closed (openLostPost).
  final LostMedia? lost;
  const CreatePostScreen(
      {super.key,
      this.lost,
      this.videoOnly = false,
      this.publicationService,
      this.mediaPicker,
      this.camera,
      this.venueLoader});

  @override
  ConsumerState<CreatePostScreen> createState() => _CreatePostScreenState();
}

class _CreatePostScreenState extends ConsumerState<CreatePostScreen> {
  final List<PickedMediaFile> _media = [];
  final PageController _pageCtrl = PageController();
  int _page = 0;

  VideoPlayerController? _videoCtrl;

  /// The video [_videoCtrl] previews: the one on the page being shown.
  PickedMediaFile? _videoFile;
  bool _videoPlaying = false;

  /// The colour filter chosen for each video (an index of [kPhotoFilters]).
  final _videoFilters = <PickedMediaFile, int>{};
  bool _filterStrip = false;

  final _captionCtrl = TextEditingController();
  String? _venueName;
  String? _venueRef;
  String? _venueId;
  bool _loading = false;
  String? _error;
  late final ContentPublicationService _publisher;
  late final PublicationSession _session;
  bool _picking = false;
  bool _choosingVenue = false;
  bool _allowExit = false;
  Map<String, dynamic>? _pendingRow;
  // Message of a publish attempt for _pendingRow that got no answer: that
  // insert may have committed, so a later refusal must not unlock the draft.
  String? _unconfirmed;

  /// Null while nothing goes out: a file is being made ready, or the server
  /// saves the post.
  double? _uploadProgress;
  int _uploadIndex = 0;

  /// The addresses of what was sent of [_sentOf] (each file with its filter),
  /// in that order. Another try goes on after them, as far as the same files
  /// are still chosen.
  final _sent = <String>[];
  List<(PickedMediaFile, int)> _sentOf = const [];

  bool get _hasMedia => _media.isNotEmpty;

  /// A post of words only: with no photo or video chosen, the text is drawn
  /// on a coloured card and that picture is what gets published.
  int _textStyle = 0;
  bool get _textPost =>
      !widget.videoOnly && !_hasMedia && _captionCtrl.text.trim().isNotEmpty;
  bool get _canShare => _hasMedia || _textPost;
  bool get _isVideoPost => _media.length == 1 && _media.first.isVideo;

  /// A track from the app's own music (photo and words-only posts; a
  /// video keeps its own sound).
  StorySong? _song;
  bool get _musicAllowed =>
      !widget.videoOnly && !_media.any((media) => media.isVideo);

  Future<void> _chooseSong() async {
    if (!_canEdit) return;
    final picked = await pickPostSong(context, current: _song);
    if (!mounted || !picked.changed || !_canEdit) return;
    setState(() => _song = picked.song);
  }

  bool get _canEdit =>
      !_loading && !_picking && _pendingRow == null && _session.isCurrent;
  // Never leave a silent tap: say why the draft cannot continue.
  void _explainSessionChanged() =>
      _fail(tr('Нэвтрэлт шинэчлэгдсэн байна. Энэ цонхыг хаагаад дахин нээнэ үү.'));

  void _fail(String message) => setState(() => _error = message);

  bool get _hasDraft =>
      _hasMedia || _captionCtrl.text.trim().isNotEmpty || _venueRef != null;

  @override
  void initState() {
    super.initState();
    _publisher = widget.publicationService ?? ContentPublicationService();
    _session = _publisher.captureSession();
    final lost = widget.lost;
    if (lost != null) _captionCtrl.text = '${lost.note['caption'] ?? ''}';
    _captionCtrl.addListener(_draftChanged);
    // On a phone its own picker is the first step. Backing out of it leaves
    // the form, for the camera or for words only.
    if (lost != null || isPhoneApp && widget.mediaPicker == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) lost == null ? _chooseMedia() : _putBack(lost);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A call covers the page: nothing under it may be heard.
    final onstage = TickerMode.valuesOf(context).enabled;
    if (!onstage) _pausePreview();
  }

  void _pausePreview() {
    _videoCtrl?.pause();
    _videoPlaying = false;
  }

  void _draftChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _requestClose() async {
    if (_loading || _picking) {
      _toast(tr('Илгээх эсвэл файл сонгох үйлдэл дуусахыг хүлээнэ үү.'));
      return;
    }
    if (_hasDraft) {
      final discard = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                title: Text(tr('Нооргоос гарах уу?')),
                content: Text(_pendingRow == null
                    ? tr('Сонгосон медиа, бичсэн тайлбар энэ дэлгэцээс гарахад хадгалагдахгүй.')
                    : tr('Нийтлэлийн төлөв тодорхойгүй байна. Feed-ээ шалгана уу; гарснаар серверийн хүсэлт цуцлагдахгүй.')),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(tr('Үргэлжлүүлэх##Stay'))),
                  // Ноорог хаях баталгаа — dangerFill дээр цагаан (DS-03)
                  FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: AppColors.dangerFill,
                          foregroundColor: Colors.white),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(tr('Гарах')))
                ],
              ));
      if (!mounted || discard != true) return;
      if (_pendingRow != null) {
        // It may be on the server all the same.
        ref.invalidate(feedProvider);
        ref.read(postsVersionProvider.notifier).state++;
      }
    }
    setState(() => _allowExit = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.canPop()
            ? context.pop()
            : context.go(widget.videoOnly ? AppRoutes.reels : AppRoutes.feed);
      }
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 3)));
  }

  // ─── Media сонгох (олон зураг эсвэл нэг видео) ───
  int _freeSlots({required bool append}) =>
      widget.videoOnly ? 1 : _maxImages - (append ? _media.length : 0);
  int _freeVideoSlots({required bool append}) => widget.videoOnly
      ? 1
      : _maxVideos -
          (append ? _media.where((media) => media.isVideo).length : 0);

  bool get _cameraHere => widget.camera != null || canOpenPostCamera;

  /// Writes down what is here, should Android close the app behind the camera
  /// or the picker that opens now. Not waited for: it is written long before
  /// the other app is there.
  void _noteDraft({required bool append}) {
    final me = _session.ownerId;
    if (me == null) return;
    unawaited(LostPick.opens(me, widget.videoOnly ? 'reel' : 'post', {
      'caption': _captionCtrl.text,
      'files': [
        if (append)
          for (final file in _media) file.previewUrl
      ],
    }));
  }

  /// Puts that back, with what was chosen or taken meanwhile.
  Future<void> _putBack(LostMedia lost) async {
    setState(() => _picking = true);
    try {
      await _acceptMedia([
        for (final path in lost.note['files'] as List? ?? const [])
          postMediaAt('$path'),
        for (final file in lost.files) postMediaAt(file.path),
      ], append: false, taken: true);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  /// A photo or a video straight from the camera.
  Future<void> _useCamera({required bool video, bool append = false}) async {
    if (!_canEdit) {
      if (!_session.isCurrent) _explainSessionChanged();
      return;
    }
    if (_freeSlots(append: append) <= 0) return;
    if (video && _freeVideoSlots(append: append) <= 0) {
      _toast(tr('Нэг постод {0} хүртэл видео оруулна.', [_maxVideos]));
      return;
    }
    _videoCtrl?.pause();
    setState(() {
      _videoPlaying = false;
      _picking = true;
      _error = null;
    });
    try {
      _noteDraft(append: append);
      final taken = await (widget.camera ?? openPostCamera)(video: video);
      await _acceptMedia(taken, append: append, taken: true);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(permissionHint(
            tr('Камер нээж чадсангүй. Утасны тохиргооноос зөвшөөрлөө шалгана уу.')));
      }
    } finally {
      unawaited(LostPick.answered());
      if (mounted) setState(() => _picking = false);
    }
  }

  /// One camera button for both: asks which, unless only a video fits.
  Future<void> _chooseCamera({bool append = false}) async {
    final video = widget.videoOnly ? true : await chooseCameraMode(context);
    if (video != null && mounted) {
      await _useCamera(video: video, append: append);
    }
  }

  /// Opens the phone's own picker (or the one passed in). It shows the newest
  /// photos and videos at once and needs no permission: the app is given only
  /// what is chosen.
  Future<void> _chooseMedia({bool append = false}) async {
    if (!_canEdit || _freeSlots(append: append) <= 0) return;
    _videoCtrl?.pause();
    setState(() {
      _videoPlaying = false;
      _picking = true;
      _error = null;
    });
    try {
      _noteDraft(append: append);
      // Reels use the gallery's single-video picker. A post's gallery stops
      // at the free slots ("up to N"); a post is a carousel of photos and
      // videos, so adding offers photos only once it holds its five videos.
      final picker = widget.mediaPicker;
      final picked = widget.videoOnly
          ? await (picker == null ? pickPostVideo() : picker(multiple: false))
          : await (picker ?? pickPostMedia)(
              multiple: true,
              limit: _freeSlots(append: append),
              imagesOnly: _freeVideoSlots(append: append) <= 0);
      await _acceptMedia(picked, append: append);
    } catch (_) {
      if (mounted) _fail(tr('Медиа сонгож чадсангүй. Дахин оролдоно уу.'));
    } finally {
      unawaited(LostPick.answered());
      if (mounted) setState(() => _picking = false);
    }
  }

  /// Puts what was chosen in the draft, as far as the limits allow. What was
  /// just [taken] may be of any size: it is nowhere else, and a minute of it
  /// is made as small as any other.
  Future<void> _acceptMedia(List<PickedMediaFile> picked,
      {required bool append, bool taken = false}) async {
    // Said now, not after minutes of making it smaller. The web cannot tell
    // the length, and takes nothing over the limit anyway.
    final tooLong = {
      for (final file in picked)
        if (file.isVideo && file.size > _maxVideoMb * 1024 * 1024)
          if (await videoFileDuration(file.previewUrl) case final seconds?
              when seconds > _maxLargeVideoSecs)
            file
    };
    if (!mounted || !_session.isCurrent) {
      for (final media in picked) {
        revokePreviewUrl(media.previewUrl);
      }
      return;
    }
    if (picked.isEmpty) return;
    // A post is a carousel of photos and videos together (Instagram); the
    // Reels composer takes one video.
    final room = _freeSlots(append: append);
    var videoRoom = _freeVideoSlots(append: append);
    final accepted = <PickedMediaFile>[];
    for (final file in picked) {
      final supported = file.isVideo
          ? const {
              'video/mp4',
              'video/webm',
              'video/quicktime',
              'video/x-m4v'
            }.contains(file.mimeType)
          : file.mimeType.startsWith('image/');
      if (accepted.length >= room ||
          (file.isVideo ? videoRoom <= 0 : widget.videoOnly) ||
          !supported ||
          tooLong.contains(file) ||
          file.size <= 0 ||
          (!taken &&
              file.size >
                  (file.isVideo
                      ? _pickableVideoMb * 1024 * 1024
                      : _maxImageBytes))) {
        revokePreviewUrl(file.previewUrl);
      } else {
        accepted.add(file);
        if (file.isVideo) videoRoom--;
      }
    }
    if (accepted.isEmpty) {
      _fail(tooLong.isNotEmpty
          ? tr('Видео хэт урт байна. 2 минутаас богино видео сонгоно уу.')
          : widget.videoOnly
              ? tr('{0}MB хүртэл MP4, MOV эсвэл WebM видео сонгоно уу.', [_pickableVideoMb])
              : tr('Тохирох файл алга. Нэг пост 10 хүртэл файл, үүнээс 5 хүртэл видео; зураг 25MB, видео {0}MB хүртэл.', [_pickableVideoMb]));
      return;
    }
    // Validate replacement before releasing the existing draft.
    if (!append) {
      _videoCtrl?.dispose();
      _videoCtrl = null;
      _videoFile = null;
      for (final media in _media) {
        revokePreviewUrl(media.previewUrl);
      }
      _media.clear();
      _page = 0;
    }
    setState(() {
      _media.addAll(accepted);
      _uploadProgress = null;
      _videoPlaying = false;
    });
    if (accepted.length < picked.length) {
      _toast(
          tr('Зөвшөөрөгдсөн {0} файл нэмлээ. Бусдыг нь төрөл, хэмжээ, урт эсвэл тооны хязгаараар (10 файл, 5 видео) алгаслаа.', [accepted.length]));
    }
    await _previewVideoAt(_page);
  }

  /// Gets the preview player ready for the video on page [i], one video
  /// at a time; a photo page releases it.
  Future<void> _previewVideoAt(int i) async {
    final file =
        i >= 0 && i < _media.length && _media[i].isVideo ? _media[i] : null;
    if (identical(file, _videoFile) && (file == null || _videoCtrl != null)) {
      return;
    }
    _videoCtrl?.dispose();
    _videoCtrl = null;
    _videoFile = file;
    _videoPlaying = false;
    if (mounted) setState(() {});
    if (file == null) return;
    final controller = previewVideoController(file);
    try {
      await controller.initialize().timeout(const Duration(seconds: 15));
      if (mounted && _session.isCurrent && identical(_videoFile, file)) {
        setState(() => _videoCtrl = controller);
        return;
      }
    } catch (_) {
      if (mounted && _session.isCurrent && identical(_videoFile, file)) {
        _toast(tr('Видео урьдчилан тоглуулах боломжгүй байна.'));
      }
    }
    controller.dispose();
  }

  /// Crop, colour looks, drawing, words and stickers for the photo shown.
  Future<void> _editPhoto(int i) async {
    if (!_canEdit || i < 0 || i >= _media.length || _media[i].isVideo) return;
    final before = _media[i];
    try {
      final photo = await readPostPhoto(before);
      if (!mounted) return;
      final edited = await editPhoto(context, photo);
      if (!mounted || edited == null || identical(edited, photo)) return;
      final file = await editedPostPhoto(edited);
      final at = _media.indexOf(before);
      if (!mounted || !_canEdit || at < 0) return revokePreviewUrl(file.previewUrl);
      setState(() => _media[at] = file);
      revokePreviewUrl(before.previewUrl);
    } catch (_) {
      if (mounted) _toast(tr('Зургийг засаж чадсангүй. Дахин оролдоно уу.'));
    }
  }

  void _removeAt(int i) {
    if (!_canEdit || i < 0 || i >= _media.length) return;
    revokePreviewUrl(_media[i].previewUrl);
    _videoFilters.remove(_media[i]);
    if (identical(_media[i], _videoFile)) {
      _videoCtrl?.dispose();
      _videoCtrl = null;
      _videoFile = null;
    }
    setState(() {
      _media.removeAt(i);
      if (_page >= _media.length) {
        _page = _media.isEmpty ? 0 : _media.length - 1;
      }
    });
    _previewVideoAt(_page);
  }

  /// Best effort: grids load this small picture instead of the full photo
  /// or the video. Without it they fall back to the original file.
  Future<void> _uploadThumbnail(
      Future<Uint8List?> Function() make, String mediaPath) async {
    try {
      final jpeg = await make();
      if (jpeg == null || !mounted) return;
      _session.check();
      await _publisher.uploadPost(_session, jpeg,
          path: '$mediaPath$postThumbnailSuffix', contentType: 'image/jpeg');
    } catch (error) {
      debugPrint('thumbnail upload skipped: $error');
    }
  }

  // ─── Хуваалцах ───
  Future<void> _post() async {
    if (_loading || _picking || _choosingVenue) return;
    if (!_session.isCurrent) {
      setState(() => _error =
          tr('Нэвтрэх хаяг өөрчлөгдсөн байна. Нооргийг өөр хаягаар нийтлэхгүй.'));
      return;
    }
    final textOnly = _textPost;
    if (_media.isEmpty && !textOnly) {
      setState(() => _error = widget.videoOnly
          ? tr('Видео сонгоно уу')
          : tr('Зураг, видео сонгох эсвэл бичвэрээ бичнэ үү'));
      return;
    }
    final caption = _captionCtrl.text.trim();
    final textStyle = _textStyle;
    final venueName = _venueName;
    final venueRef = _venueRef;
    final venueId = _venueId;
    final video = _isVideoPost;
    final song = _musicAllowed ? _song : null;
    _pausePreview();
    setState(() {
      _loading = true;
      _error = null;
      _uploadProgress = null;
      _uploadIndex = 0;
    });
    try {
      if (_pendingRow == null) {
        // New names for every try: the server takes none twice, and a file
        // whose answer was lost may be there.
        final id = ContentPublicationService.newId();
        final files = [
          for (final file in _media) (file, _videoFilters[file] ?? 0)
        ];
        var same = 0;
        while (same < _sent.length &&
            same < files.length &&
            files[same] == _sentOf[same]) {
          same++;
        }
        _sent.removeRange(same, _sent.length);
        _sentOf = files;
        final urls = textOnly ? <String>[] : _sent;
        if (textOnly) {
          // The words are the picture; there is nothing else to upload.
          final card = await _publisher.prepareTextPost(caption, textStyle);
          _session.check();
          if (!mounted) return;
          final path = '${_session.ownerId}/${id}_0.jpg';
          urls.add(await _publisher.uploadPost(_session, card,
              path: path, contentType: 'image/jpeg', onProgress: (progress) {
            if (mounted && _session.isCurrent) {
              setState(() => _uploadProgress = progress.clamp(0, 1));
            }
          }));
          await _uploadThumbnail(
              () => _publisher.prepareTextThumbnail(card), path);
        }
        for (var i = _sent.length; i < files.length; i++) {
          _session.check();
          if (!mounted) return;
          setState(() {
            _uploadIndex = i;
            _uploadProgress = null;
          });
          final (file, filter) = files[i];
          final video = file.isVideo
              ? await preparePostVideo(file,
                  filter: kPhotoFilters[filter].matrix)
              : null;
          final blob = video?.blob ?? await _publisher.preparePostImage(file);
          _session.check();
          if (!mounted) return;
          setState(() => _uploadProgress = 0);
          final ext = video?.ext ?? 'jpg';
          urls.add(await _publisher.uploadPost(_session, blob,
              path: '${_session.ownerId}/${id}_$i.$ext',
              contentType: video?.mime ?? 'image/jpeg', onProgress: (progress) {
            if (mounted && _session.isCurrent) {
              setState(() => _uploadProgress = progress.clamp(0, 1));
            }
          }));
          if (i == 0) {
            await _uploadThumbnail(
                () => _publisher.preparePostThumbnail(file, blob),
                '${_session.ownerId}/${id}_0.$ext');
          }
        }
        _session.check();
        if (!mounted) return;
        _pendingRow = Map.unmodifiable({
          'id': id,
          'user_id': _session.ownerId,
          // A words-only post shows its text once, on the card; only its
          // hashtags are kept as words, so that the post can be found.
          'caption': textOnly
              ? hashtagsIn(caption).map((tag) => '#$tag').join(' ')
              : caption,
          'media_url': urls.first,
          'media_urls': List<String>.unmodifiable(urls),
          'media_type': video ? 'video' : 'image',
          if (song != null) ...{
            'music_title': song.title,
            'music_artist': song.artist,
          },
          if (venueName != null) 'venue_name': venueName,
          if (venueRef != null) 'venue_ref': venueRef,
          if (venueId != null) 'venue_id': venueId,
        });
      }
      setState(() => _uploadProgress = null);
      final status = await _publisher.publish(_session, 'posts', _pendingRow!);
      if (!mounted || !_session.isCurrent) return;
      showPublicationFeedback(context, SavedContentKind.post, status);
      ref.invalidate(feedProvider);
      ref.read(postsVersionProvider.notifier).state++;
      ref.invalidate(currentProfileProvider);
      ref.invalidate(venueStoryActivityProvider);
      setState(() => _allowExit = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _session.isCurrent) {
          if (widget.videoOnly) {
            context.go('${AppRoutes.reels}?id=${_pendingRow!['id']}');
          } else {
            context.canPop() ? context.pop() : context.go(AppRoutes.feed);
          }
        }
      });
    } catch (error) {
      var message = error is PublicationFailure
          ? error.message
          : tr('Илгээж чадсангүй. Ноорог хэвээр байна; дахин оролдоно уу.');
      if (error is PublicationRejected) {
        // This request saved nothing, so the draft is editable again and the
        // next attempt uploads it under a new id. After an unanswered attempt
        // the row stays frozen instead, with that attempt's message.
        if (_unconfirmed == null) {
          _pendingRow = null;
          _sent.clear();
        } else {
          message = _unconfirmed!;
        }
      } else if (_pendingRow != null) {
        _unconfirmed ??= message;
      }
      if (mounted) setState(() => _error = message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _session.close();
    _captionCtrl.removeListener(_draftChanged);
    _captionCtrl.dispose();
    _pageCtrl.dispose();
    _videoCtrl?.dispose();
    for (final m in _media) {
      revokePreviewUrl(m.previewUrl);
    }
    super.dispose();
  }

  // ─── Build ───
  @override
  Widget build(BuildContext context) => PopScope(
      canPop: _allowExit || (!_hasDraft && !_loading && !_picking),
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _requestClose();
      },
      child: Scaffold(
        backgroundColor: AppColors.bgBase,
        appBar: AppBar(
          backgroundColor: AppColors.bgBase,
          leading: IconButton(
              tooltip: tr('Хаах'),
              onPressed: (_loading || _picking) ? null : _requestClose,
              icon: const Icon(AppIcons.close)),
          title: Text(widget.videoOnly ? tr('Богино видео') : tr('Шинэ пост'),
              style: AppTextStyles.title),
        ),
        body: Column(children: [
          Expanded(
            // The whole (short) form stays built, so a field scrolled out of
            // view keeps its text, focus and keyboard.
            child: ListView(
                padding: const EdgeInsets.all(20),
                cacheExtent: 2000,
                children: [
              if (_picking)
                Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Row(children: [
                      const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2)),
                      const SizedBox(width: 12),
                      Expanded(child: Text(tr('Медиа сонгож байна…')))
                    ])),
              // ── Media picker / carousel preview ──
              // One list child whatever it shows: the fields below keep their
              // place (and the keyboard) while the words-only card comes and goes.
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                _hasMedia
                    ? Column(mainAxisSize: MainAxisSize.min, children: [
                        _buildPreview(),
                        if (_filterStrip &&
                            canFilterVideo &&
                            _page < _media.length &&
                            _media[_page].isVideo)
                          Padding(
                              padding:
                                  const EdgeInsets.only(top: AppSpacing.x3),
                              child: VideoFilterStrip(
                                  selected: _videoFilters[_media[_page]] ?? 0,
                                  onSelected: _canEdit
                                      ? (i) => setState(() =>
                                          _videoFilters[_media[_page]] = i)
                                      : null)),
                      ])
                    : _textPost
                        ? _buildTextCard()
                        : _Press(
                            scale: 0.98,
                            onTap: _canEdit
                                ? _chooseMedia
                                : (!_session.isCurrent
                                    ? _explainSessionChanged
                                    : null),
                            child: Container(
                              height: 280,
                              decoration: BoxDecoration(
                                color: AppColors.bgSurface,
                                borderRadius: BorderRadius.circular(AppRadii.lg),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child:
                                  _PickerPlaceholder(videoOnly: widget.videoOnly),
                            ),
                          ),
                if (!_hasMedia && _cameraHere) ...[
                  const SizedBox(height: AppSpacing.x3),
                  Row(children: [
                    if (!widget.videoOnly) ...[
                      Expanded(
                          child: OutlineButton(
                              key: const ValueKey('post-take-photo'),
                              label: tr('Зураг авах'),
                              size: GradientButtonSize.md,
                              icon: const Icon(Icons.photo_camera_outlined,
                                  size: 18),
                              onPressed: _canEdit
                                  ? () => _useCamera(video: false)
                                  : null)),
                      const SizedBox(width: AppSpacing.x2),
                    ],
                    Expanded(
                        child: OutlineButton(
                            key: const ValueKey('post-record-video'),
                            label: tr('Бичлэг хийх'),
                            size: GradientButtonSize.md,
                            icon: const Icon(Icons.videocam_outlined, size: 18),
                            onPressed: _canEdit
                                ? () => _useCamera(video: true)
                                : null)),
                  ]),
                ],
                if (!_hasMedia && !widget.videoOnly)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                        _textPost
                            ? tr('Зураггүй пост: бичвэр тань энэ өнгөт карт болж нийтлэгдэнэ.')
                            : tr('Зураггүй бол доор бичвэрээ бичээд шууд хуваалцаж болно.'),
                        textAlign: TextAlign.center,
                        style: AppTextStyles.bodyXs
                            .copyWith(color: AppColors.textSecondary)),
                  ),
              ]),

              // ── Thumbnail strip (зургийн пост дээр) ──
              if (_hasMedia && !widget.videoOnly) ...[
                const SizedBox(height: 12),
                SizedBox(
                  height: 64,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (var i = 0; i < _media.length; i++)
                        _Thumb(
                          image: previewImageProvider(_media[i]),
                          video: _media[i].isVideo,
                          selected: i == _page,
                          onTap: () {
                            setState(() => _page = i);
                            _pageCtrl.animateToPage(i,
                                duration: const Duration(milliseconds: 250),
                                curve: Curves.easeOut);
                          },
                          onRemove: _canEdit ? () => _removeAt(i) : null,
                        ),
                      if (_media.length < _maxImages)
                        _Press(
                          key: const ValueKey('post-add-media'),
                          onTap:
                              _canEdit ? () => _chooseMedia(append: true) : null,
                          child: Container(
                            width: 56,
                            height: 56,
                            margin: const EdgeInsets.only(right: 8),
                            decoration: BoxDecoration(
                              color: AppColors.bgSurface,
                              borderRadius: BorderRadius.circular(AppRadii.sm),
                            ),
                            child: Icon(AppIcons.add,
                                color: AppColors.textSecondary, size: 24),
                          ),
                        ),
                      if (_media.length < _maxImages && _cameraHere)
                        _Press(
                          key: const ValueKey('post-add-camera'),
                          onTap: _canEdit
                              ? () => _chooseCamera(append: true)
                              : null,
                          child: Container(
                            width: 56,
                            height: 56,
                            margin: const EdgeInsets.only(right: 8),
                            decoration: BoxDecoration(
                              color: AppColors.bgSurface,
                              borderRadius: BorderRadius.circular(AppRadii.sm),
                            ),
                            child: Icon(Icons.photo_camera_outlined,
                                color: AppColors.textSecondary, size: 22),
                          ),
                        ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: 24),

              Text(tr('ТАЙЛБАР'),
                  style: AppTextStyles.labelSm.copyWith(
                      color: AppColors.textSecondary, letterSpacing: 0.8)),
              const SizedBox(height: 8),
              TextField(
                controller: _captionCtrl,
                enabled: _canEdit,
                maxLines: 4,
                maxLength: 300,
                style: AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary),
                decoration: InputDecoration(
                    hintText: tr('Өнөө шөнө юу болов? #hashtag, @нэр бичиж болно'),
                    counterStyle: AppTextStyles.bodyXs
                        .copyWith(color: AppColors.textTertiary)),
              ),
              // After the field, so it never pushes the field while typing.
              TagSuggestions(
                  controller: _captionCtrl,
                  maxLength: 300,
                  padding: const EdgeInsets.only(top: AppSpacing.x2)),
              if (_textPost) _textStyleRow(),
              const SizedBox(height: 20),

              if (_musicAllowed) ...[
                Text(tr('ДУУ'),
                    style: AppTextStyles.labelSm.copyWith(
                        color: AppColors.textSecondary, letterSpacing: 0.8)),
                const SizedBox(height: 8),
                _Press(
                  key: const ValueKey('post-music-picker'),
                  scale: 0.98,
                  onTap: _canEdit ? _chooseSong : null,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    decoration: BoxDecoration(
                      color: AppColors.bgSurface,
                      borderRadius: BorderRadius.circular(AppRadii.md),
                      border: Border.all(
                          color: _song != null
                              ? AppColors.accentStart.withValues(alpha: 0.4)
                              : Colors.transparent),
                    ),
                    child: Row(children: [
                      Icon(Icons.music_note_rounded,
                          color: _song != null
                              ? AppColors.accentText
                              : AppColors.textSecondary,
                          size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Text(
                              _song == null
                                  ? tr('Дуу нэмэх (сонголтоор)')
                                  : '${tr(_song!.title)} · ${_song!.artist}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.bodyMd.copyWith(
                                  color: _song != null
                                      ? AppColors.textPrimary
                                      : AppColors.textTertiary))),
                      if (_song != null)
                        IconButton(
                            tooltip: tr('Дууг хасах'),
                            onPressed: _canEdit
                                ? () => setState(() => _song = null)
                                : null,
                            icon: Icon(AppIcons.close,
                                color: AppColors.textTertiary, size: 18))
                      else
                        Icon(AppIcons.forward, color: AppColors.textTertiary),
                    ]),
                  ),
                ),
                const SizedBox(height: 20),
              ],

              Text(tr('БАЙРШИЛ'),
                  style: AppTextStyles.labelSm.copyWith(
                      color: AppColors.textSecondary, letterSpacing: 0.8)),
              const SizedBox(height: 8),
              _Press(
                key: const ValueKey('post-location-picker'),
                scale: 0.98,
                onTap: _canEdit && !_choosingVenue ? _showVenuePicker : null,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  decoration: BoxDecoration(
                    color: AppColors.bgSurface,
                    borderRadius: BorderRadius.circular(AppRadii.md),
                    border: Border.all(
                        color: _venueName != null
                            ? AppColors.accentStart.withValues(alpha: 0.4)
                            : Colors.transparent),
                  ),
                  child: Row(children: [
                    Icon(_venueName != null ? AppIcons.venueActive : AppIcons.venue,
                        color: _venueName != null
                            ? AppColors.accentText
                            : AppColors.textSecondary,
                        size: 20),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(_venueName ?? tr('Байршил нэмэх (сонголтоор)'),
                            style: AppTextStyles.bodyMd.copyWith(
                                color: _venueName != null
                                    ? AppColors.textPrimary
                                    : AppColors.textTertiary))),
                    if (_venueName != null)
                      IconButton(
                          tooltip: tr('Байршлыг хасах'),
                          onPressed: _canEdit
                              ? () => setState(() {
                                    _venueName = null;
                                    _venueRef = null;
                                    _venueId = null;
                                  })
                              : null,
                          icon: Icon(AppIcons.close,
                              color: AppColors.textTertiary, size: 18))
                    else
                      Icon(AppIcons.forward, color: AppColors.textTertiary),
                  ]),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                widget.videoOnly
                    ? tr('Байршилтай видео газрын хэмнэлд 7 хоног тооцогдоно. Видео болон байршил хэвээр үлдэнэ.')
                    : tr('Байршилтай пост газрын хэмнэлд 7 хоног тооцогдоно. Пост болон байршил хэвээр үлдэнэ.'),
                style:
                    AppTextStyles.bodyXs.copyWith(color: AppColors.textSecondary),
              ),
              const SizedBox(height: 16),
            ]),
          ),
          // "Хуваалцах" гүйлгэх хэсгийн гадна, доор нь бэхлэгдсэн: жижиг
          // дэлгэц, гар нээлттэй үед ч харагдана. Алдааны мэдэгдэл товчны
          // дээр, хэрэглэгчийн харж буй газарт гарна.
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_error != null)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          // 6% tint: 11 px danger text stays AA on bgBase
                          // (Day 4.72:1, Night 5.54:1).
                          color: AppColors.danger.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(AppRadii.md),
                          border: Border.all(
                              color: AppColors.danger.withValues(alpha: 0.4)),
                        ),
                        child: Row(children: [
                          Icon(Icons.error_outline,
                              color: AppColors.danger, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Text(_error!,
                                  style: AppTextStyles.bodyXs
                                      .copyWith(color: AppColors.danger))),
                        ]),
                      ),
                    GradientButton(
                      key: const ValueKey('post-publish'),
                      busy: _loading,
                      label: _pendingRow != null
                          ? tr('Дахин шалгах')
                          : widget.videoOnly
                              ? tr('Богино видео хуваалцах')
                              : _media.length > 1
                                  ? tr('Хуваалцах ({0})', [_media.length])
                                  : tr('Хуваалцах'),
                      onPressed: (!_canShare || _loading || _picking) ? null : _post,
                    ),
                  ]),
            ),
          ),
        ]),
      ));

  /// Preview of a words-only post, in the picker's own frame so nothing
  /// below it moves while typing.
  Widget _buildTextCard() => SizedBox(
        height: 280,
        child: Stack(alignment: Alignment.center, children: [
          TextPostCard(
              key: const ValueKey('text-post-card'),
              text: _captionCtrl.text.trim(),
              style: _textStyle),
          if (_loading)
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(AppRadii.lg)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                    width: 44,
                    height: 44,
                    child: CircularProgressIndicator(
                        value: _uploadProgress,
                        color: AppColors.accentStart,
                        backgroundColor: Colors.white24,
                        strokeWidth: 4)),
                const SizedBox(height: 10),
                Text(tr('Илгээж байна...'),
                    style:
                        AppTextStyles.bodySm.copyWith(color: Colors.white70)),
              ]),
            ),
        ]),
      );

  /// Background choices of a words-only post, and the way back to media.
  Widget _textStyleRow() => Row(children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (var i = 0; i < textCardBackgrounds.length; i++)
                Semantics(
                  button: true,
                  selected: i == _textStyle,
                  label: tr('Дэвсгэр өнгө {0}', [i + 1]),
                  child: _Press(
                    key: ValueKey('text-post-style-$i'),
                    onTap:
                        _canEdit ? () => setState(() => _textStyle = i) : null,
                    child: Container(
                      width: 30,
                      height: 30,
                      margin: const EdgeInsets.only(right: 8),
                      decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient:
                              LinearGradient(colors: textCardBackgrounds[i]),
                          border: Border.all(
                              color: i == _textStyle
                                  ? AppColors.textPrimary
                                  : AppColors.hairline,
                              width: i == _textStyle ? 2.5 : 1)),
                    ),
                  ),
                ),
            ]),
          ),
        ),
        TextButton.icon(
            key: const ValueKey('text-post-pick-media'),
            onPressed: _canEdit ? _chooseMedia : null,
            icon: const Icon(Icons.perm_media_outlined, size: 18),
            label: Text(tr('Зураг сонгох'))),
      ]);

  /// What the upload is at, for the words under its ring. A video is made
  /// smaller for up to three minutes before anything of it goes out.
  String get _step {
    final several = _media.length > 1;
    if (_uploadProgress == null &&
        _pendingRow == null &&
        _media[_uploadIndex].isVideo) {
      final which = several ? ' ${_uploadIndex + 1}/${_media.length}' : '';
      return '${tr('Медиа бэлдэж байна…')}$which';
    }
    return several
        ? tr('Илгээж байна {0}/{1}...', [_uploadIndex + 1, _media.length])
        : tr('Илгээж байна...');
  }

  Widget _buildPreview() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadii.lg),
      child: SizedBox(
        height: 380,
        child: Stack(children: [
          // PageView of media
          PageView.builder(
            controller: _pageCtrl,
            itemCount: _media.length,
            onPageChanged: (i) {
              setState(() => _page = i);
              _previewVideoAt(i);
            },
            itemBuilder: (_, i) {
              final m = _media[i];
              if (m.isVideo) {
                if (identical(m, _videoFile) &&
                    _videoCtrl != null &&
                    _videoCtrl!.value.isInitialized) {
                  return GestureDetector(
                    onTap: () {
                      setState(() {
                        _videoPlaying = !_videoPlaying;
                        _videoPlaying
                            ? _videoCtrl!.play()
                            : _videoCtrl!.pause();
                      });
                    },
                    child: Stack(children: [
                      // All of it, as it will be posted.
                      Container(
                          width: double.infinity,
                          height: double.infinity,
                          color: Colors.black,
                          child: FittedBox(
                        child: SizedBox(
                          width: _videoCtrl!.value.size.width,
                          height: _videoCtrl!.value.size.height,
                          child: FilteredColours(
                              index: _videoFilters[m] ?? 0,
                              child: VideoPlayer(_videoCtrl!)),
                        ),
                      )),
                      if (!_videoPlaying)
                        const Center(
                            child: Icon(Icons.play_circle_fill,
                                color: Colors.white70, size: 60)),
                    ]),
                  );
                }
                return Container(
                    color: Colors.black87,
                    child: const Center(
                        child: Icon(Icons.videocam_rounded,
                            color: Colors.white54, size: 64)));
              }
              return Image(
                  image: previewImageProvider(m),
                  fit: BoxFit.cover,
                  width: double.infinity,
                  height: double.infinity);
            },
          ),

          // Count badge (1/3)
          if (_media.length > 1)
            Positioned(
                top: 12,
                left: 12,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(AppRadii.lg)),
                  child: Text('${_page + 1}/${_media.length}',
                      style:
                          AppTextStyles.bodyXs.copyWith(color: Colors.white)),
                )),

          // Edit the photo being shown.
          if (_canEdit && _page < _media.length && !_media[_page].isVideo)
            Positioned(
                left: 12,
                bottom: 12,
                child: _Press(
                  key: const ValueKey('post-edit-photo'),
                  onTap: () => _editPhoto(_page),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(AppRadii.pill)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.auto_awesome_rounded,
                          color: Colors.white, size: 16),
                      const SizedBox(width: AppSpacing.x2),
                      Text(tr('Засах, filter'),
                          style: AppTextStyles.labelMd
                              .copyWith(color: Colors.white)),
                    ]),
                  ),
                )),

          // Colour filters for the video being shown.
          if (_canEdit &&
              canFilterVideo &&
              _page < _media.length &&
              _media[_page].isVideo)
            Positioned(
                left: 12,
                bottom: 12,
                child: _Press(
                  key: const ValueKey('post-filter-video'),
                  onTap: () => setState(() => _filterStrip = !_filterStrip),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(AppRadii.pill)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(
                          _filterStrip
                              ? Icons.expand_less_rounded
                              : Icons.auto_awesome_rounded,
                          color: Colors.white,
                          size: 16),
                      const SizedBox(width: AppSpacing.x2),
                      Text('Filter',
                          style: AppTextStyles.labelMd
                              .copyWith(color: Colors.white)),
                    ]),
                  ),
                )),

          // Remove current — the 28pt disc sits in a 44pt hit box, inset so
          // the disc keeps its 12pt offset from the corner.
          if (_canEdit)
            Positioned(
                top: 4,
                right: 4,
                child: _Press(
                  scale: 0.85,
                  onTap: () => _removeAt(_page),
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: const BoxDecoration(
                            color: Colors.black54, shape: BoxShape.circle),
                        child: const Icon(AppIcons.close,
                            color: Colors.white, size: 16),
                      ),
                    ),
                  ),
                )),

          // Dots
          if (_media.length > 1)
            Positioned(
                bottom: 12,
                left: 0,
                right: 0,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < _media.length; i++)
                      Container(
                        width: 7,
                        height: 7,
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: i == _page
                                ? AppColors.accentStart
                                : Colors.white54),
                      ),
                  ],
                )),

          // Upload overlay
          if (_loading)
            Positioned.fill(
                child: Container(
              color: Colors.black.withValues(alpha: 0.65),
              child: Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                SizedBox(
                    width: 72,
                    height: 72,
                    child: CircularProgressIndicator(
                      value: _uploadProgress,
                      color: AppColors.accentStart,
                      backgroundColor: Colors.white24,
                      strokeWidth: 4,
                    )),
                const SizedBox(height: 16),
                if (_uploadProgress != null)
                  Text('${((_uploadProgress ?? 0) * 100).toStringAsFixed(0)}%',
                      style: AppTextStyles.h2.copyWith(color: Colors.white)),
                const SizedBox(height: 4),
                Text(_step,
                    style:
                        AppTextStyles.bodyMd.copyWith(color: Colors.white70)),
              ])),
            )),
        ]),
      ),
    );
  }

  Future<void> _showVenuePicker() async {
    if (!_canEdit || _choosingVenue) return;
    _choosingVenue = true;
    try {
      final venue = await pickDiscoveryVenue(
        context,
        selectedRef: _venueRef,
        title: widget.videoOnly ? tr('Видеоны байршил') : tr('Постын байршил'),
        helperText: widget.videoOnly
            ? tr('Нийтэлснээс хойш 7 хоног газрын хэмнэлд тооцогдоно. Видео болон байршил хэвээр үлдэнэ.')
            : tr('Нийтэлснээс хойш 7 хоног газрын хэмнэлд тооцогдоно. Пост болон байршил хэвээр үлдэнэ.'),
        loader: widget.venueLoader,
      );
      if (venue != null && mounted && _canEdit) {
        setState(() {
          _venueName = venue['name'] as String;
          _venueRef = venue['ref'] as String;
          _venueId = venue['venue_id'] as String?;
        });
      }
    } finally {
      _choosingVenue = false;
    }
  }
}

// ─── Дарахад жижигрэх + hover cursor (веб мэдрэмж) ───
class _Press extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double scale;
  const _Press({super.key, required this.child, this.onTap, this.scale = 0.92});

  @override
  State<_Press> createState() => _PressState();
}

class _PressState extends State<_Press> {
  bool _down = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
        cursor: widget.onTap == null
            ? SystemMouseCursors.basic
            : SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown:
              widget.onTap == null ? null : (_) => setState(() => _down = true),
          onTapUp: (_) => setState(() => _down = false),
          onTapCancel: () => setState(() => _down = false),
          onTap: widget.onTap,
          child: AnimatedScale(
            scale: _down ? widget.scale : 1.0,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            child: widget.child,
          ),
        ),
      );
}

// ─── Thumbnail ───
class _Thumb extends StatelessWidget {
  final ImageProvider image;

  /// A video: drawn as a dark tile with a camera, not decoded as a picture.
  final bool video;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onRemove;
  const _Thumb(
      {required this.image,
      this.video = false,
      required this.selected,
      required this.onTap,
      this.onRemove});

  @override
  Widget build(BuildContext context) => _Press(
        scale: 0.9,
        onTap: onTap,
        child: Container(
          width: 56,
          height: 56,
          margin: const EdgeInsets.only(right: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadii.sm),
            border: Border.all(
                color: selected ? AppColors.accentStart : AppColors.hairline,
                width: selected ? 2 : 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(fit: StackFit.expand, children: [
            if (video)
              const ColoredBox(
                  color: Colors.black87,
                  child: Center(
                      child: Icon(Icons.videocam_rounded,
                          color: Colors.white70, size: 22)))
            else
              Image(image: image, fit: BoxFit.cover),
            // The 16pt badge keeps its spot; the hit box is the thumbnail's
            // top-right 24pt corner. A larger box would cover the centre of
            // the 54x62 thumbnail and turn "view this photo" taps into deletes.
            if (onRemove != null)
              Positioned(
                  top: 0,
                  right: 0,
                  child: _Press(
                    scale: 0.8,
                    onTap: onRemove,
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: Align(
                        alignment: Alignment.topRight,
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Container(
                            padding: const EdgeInsets.all(2),
                            decoration: const BoxDecoration(
                                color: Colors.black54, shape: BoxShape.circle),
                            child: const Icon(AppIcons.close,
                                color: Colors.white, size: 12),
                          ),
                        ),
                      ),
                    ),
                  )),
          ]),
        ),
      );
}

// ─── Picker placeholder ───
class _PickerPlaceholder extends StatelessWidget {
  final bool videoOnly;
  const _PickerPlaceholder({required this.videoOnly});

  /// The length counts where the phone makes a large video smaller.
  String get _limit =>
      tr('{0}{1}MB хүртэл', [canCompressVideo ? tr('2 минут, ') : '', _pickableVideoMb]);

  @override
  Widget build(BuildContext context) => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 80,
            height: 80,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              gradient: AppColors.accentGradientSoft,
            ),
            // Icon = текстийн accent (accentStart нь зөвхөн fill-д, DS-01)
            child: Icon(
                videoOnly
                    ? Icons.slow_motion_video_outlined
                    : Icons.perm_media_outlined,
                color: AppColors.accentText,
                size: 38),
          ),
          const SizedBox(height: 16),
          Text(videoOnly ? tr('Видео сонгох') : tr('Зураг, видео сонгох (10 хүртэл)'),
              style: AppTextStyles.labelLg, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(
              videoOnly
                  ? tr('Нэг видео · {0}\nMP4, MOV, WebM', [_limit])
                  : tr('Зураг 25MB · Видео {0}\nMP4, MOV, WebM, JPG, PNG', [_limit]),
              textAlign: TextAlign.center,
              style:
                  AppTextStyles.bodyXs.copyWith(color: AppColors.textTertiary)),
        ],
      );
}
