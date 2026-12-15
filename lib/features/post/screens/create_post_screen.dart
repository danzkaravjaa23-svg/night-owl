import 'dart:typed_data';

import '../../../core/widgets/content_review_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:video_player/video_player.dart';

import '../../../core/services/device_gallery.dart';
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
import '../../../core/widgets/camera_choice.dart';
import '../../../core/widgets/gallery_picker.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/widgets/photo_edit_screen.dart';
import '../../../core/router/app_router.dart' show AppRoutes;
import '../../auth/providers/auth_provider.dart';
import '../../discovery/widgets/venue_picker.dart';
import '../../feed/providers/feed_provider.dart';
import '../../feed/services/hashtags.dart' show hashtagsIn;
import '../../feed/widgets/tag_suggestions.dart';
import '../../map/providers/venue_story_activity_provider.dart';
import '../utils/post_media.dart';
import '../services/content_publication.dart';
import '../widgets/text_post_card.dart';
import '../widgets/post_music.dart';
import '../../../core/constants/story_music.dart' show StorySong;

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

class CreatePostScreen extends ConsumerStatefulWidget {
  final bool videoOnly;
  final ContentPublicationService? publicationService;
  final Future<List<PickedMediaFile>> Function(
      {bool multiple, int? limit, bool imagesOnly})? mediaPicker;

  /// Opens the camera for a photo or a video; replaced in tests.
  final Future<List<PickedMediaFile>> Function({required bool video})? camera;
  final DeviceGallery gallery;
  final VenueCatalogLoader? venueLoader;
  const CreatePostScreen(
      {super.key,
      this.videoOnly = false,
      this.publicationService,
      this.mediaPicker,
      this.camera,
      this.gallery = const DeviceGallery(),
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

  /// Whether the phone's photos can be shown inside the app; if not, a
  /// picker opens instead: the phone's own, or the one that was passed in.
  late bool _galleryHere =
      widget.mediaPicker == null && widget.gallery.possible;

  /// The gallery is the first step and covers the form until something is
  /// chosen. "+" opens it again, to add to what is there ([_appending]).
  late bool _choosing = _galleryHere;
  bool _appending = false;

  final _captionCtrl = TextEditingController();
  final _captionFocus = FocusNode();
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
  double? _uploadProgress;
  int _uploadIndex = 0;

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
      _fail('Нэвтрэлт шинэчлэгдсэн байна. Энэ цонхыг хаагаад дахин нээнэ үү.');

  /// Under the form, or over the gallery that covers it.
  void _fail(String message) =>
      _choosing ? _toast(message) : setState(() => _error = message);

  bool get _hasDraft =>
      _hasMedia || _captionCtrl.text.trim().isNotEmpty || _venueRef != null;

  @override
  void initState() {
    super.initState();
    _publisher = widget.publicationService ?? ContentPublicationService();
    _session = _publisher.captureSession();
    _captionCtrl.addListener(_draftChanged);
  }

  void _draftChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _requestClose() async {
    if (_loading || _picking) {
      _toast('Илгээх эсвэл файл сонгох үйлдэл дуусахыг хүлээнэ үү.');
      return;
    }
    if (_choosing && _hasDraft) {
      setState(() => _choosing = false);
      return;
    }
    if (_hasDraft) {
      final discard = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                title: const Text('Нооргоос гарах уу?'),
                content: Text(_pendingRow == null
                    ? 'Сонгосон медиа, бичсэн тайлбар энэ дэлгэцээс гарахад хадгалагдахгүй.'
                    : 'Нийтлэлийн төлөв тодорхойгүй байна. Feed-ээ шалгана уу; гарснаар серверийн хүсэлт цуцлагдахгүй.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Үргэлжлүүлэх')),
                  // Ноорог хаях баталгаа — dangerFill дээр цагаан (DS-03)
                  FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: AppColors.dangerFill,
                          foregroundColor: Colors.white),
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Гарах'))
                ],
              ));
      if (!mounted || discard != true) return;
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

  /// Shows the phone's photos and videos inside the app; elsewhere opens the
  /// phone's own picker.
  void _chooseMedia({bool append = false}) {
    if (!_canEdit || _freeSlots(append: append) <= 0) return;
    if (!_galleryHere) {
      _pickMedia(append: append);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    _videoCtrl?.pause();
    setState(() {
      _videoPlaying = false;
      _error = null;
      _appending = append;
      _choosing = true;
    });
  }

  bool get _cameraHere => widget.camera != null || canOpenPostCamera;

  /// A photo or a video straight from the camera.
  Future<void> _useCamera({required bool video, bool append = false}) async {
    if (!_canEdit) {
      if (!_session.isCurrent) _explainSessionChanged();
      return;
    }
    if (_freeSlots(append: append) <= 0) return;
    if (video && _freeVideoSlots(append: append) <= 0) {
      _toast('Нэг постод $_maxVideos хүртэл видео оруулна.');
      return;
    }
    _videoCtrl?.pause();
    setState(() {
      _videoPlaying = false;
      _picking = true;
      _error = null;
    });
    try {
      final taken = await (widget.camera ?? openPostCamera)(video: video);
      await _acceptMedia(taken, append: append);
    } catch (_) {
      if (mounted) {
        _fail('Камер нээж чадсангүй. Утасны тохиргооноос зөвшөөрлөө шалгана уу.');
      }
    } finally {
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

  /// "Бичвэр" in the gallery: a post of words only.
  void _writeWords() {
    setState(() => _choosing = false);
    _captionFocus.requestFocus();
  }

  /// Runs one choice of media and says when it did not work.
  Future<void> _whilePicking(Future<void> Function() pick) async {
    setState(() {
      _picking = true;
      _error = null;
    });
    try {
      await pick();
    } catch (_) {
      if (mounted) _fail('Медиа сонгож чадсангүй. Дахин оролдоно уу.');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  /// The photos and videos tapped in the gallery inside the app.
  Future<void> _takeFromGallery(List<GalleryItem> items) async {
    if (!_canEdit) {
      if (!_session.isCurrent) _explainSessionChanged();
      return;
    }
    await _whilePicking(() async {
      final picked = <PickedMediaFile>[];
      for (final item in items) {
        try {
          picked.add(galleryMedia(await widget.gallery.file(item),
              isVideo: item.isVideo));
        } catch (_) {
          // One unreadable file does not cost the others.
        }
        if (!mounted) return;
      }
      if (picked.isEmpty) throw StateError('Nothing could be read');
      await _acceptMedia(picked, append: _appending);
      if (picked.length < items.length) {
        _toast('${items.length - picked.length} файлыг уншиж чадсангүй.');
      }
    });
  }

  /// The phone's own picker.
  Future<void> _pickMedia({bool append = false}) async {
    if (!_canEdit || _freeSlots(append: append) <= 0) return;
    await _whilePicking(() async {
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
    });
  }

  /// Puts what was chosen in the draft, as far as the limits allow.
  Future<void> _acceptMedia(List<PickedMediaFile> picked,
      {required bool append}) async {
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
          file.size <= 0 ||
          file.size >
              (file.isVideo
                  ? _pickableVideoMb * 1024 * 1024
                  : _maxImageBytes)) {
        revokePreviewUrl(file.previewUrl);
      } else {
        accepted.add(file);
        if (file.isVideo) videoRoom--;
      }
    }
    if (accepted.isEmpty) {
      _fail(widget.videoOnly
          ? '50MB хүртэл MP4, MOV эсвэл WebM видео сонгоно уу.'
          : 'Тохирох файл алга. Нэг пост 10 хүртэл файл, үүнээс 5 хүртэл видео; зураг 25MB, видео 50MB хүртэл.');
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
      _choosing = false;
    });
    if (accepted.length < picked.length) {
      _toast(
          'Зөвшөөрөгдсөн ${accepted.length} файл нэмлээ. Бусдыг нь төрөл, хэмжээ эсвэл тооны хязгаараар (10 файл, 5 видео) алгаслаа.');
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
        _toast('Видео урьдчилан тоглуулах боломжгүй байна.');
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
      if (mounted) _toast('Зургийг засаж чадсангүй. Дахин оролдоно уу.');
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
          'Нэвтрэх хаяг өөрчлөгдсөн байна. Нооргийг өөр хаягаар нийтлэхгүй.');
      return;
    }
    final textOnly = _textPost;
    if (_media.isEmpty && !textOnly) {
      setState(() => _error = widget.videoOnly
          ? 'Видео сонгоно уу'
          : 'Зураг, видео сонгох эсвэл бичвэрээ бичнэ үү');
      return;
    }
    final media = List<PickedMediaFile>.of(_media);
    final caption = _captionCtrl.text.trim();
    final textStyle = _textStyle;
    final venueName = _venueName;
    final venueRef = _venueRef;
    final venueId = _venueId;
    final video = _isVideoPost;
    final song = _musicAllowed ? _song : null;
    setState(() {
      _loading = true;
      _error = null;
      _uploadProgress = 0;
      _uploadIndex = 0;
    });
    try {
      if (_pendingRow == null) {
        final id = ContentPublicationService.newId();
        final urls = <String>[];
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
        for (var i = 0; i < media.length; i++) {
          _session.check();
          if (!mounted) return;
          setState(() {
            _uploadIndex = i;
            _uploadProgress = 0;
          });
          final file = media[i];
          final video = file.isVideo
              ? await preparePostVideo(file,
                  filter: kPhotoFilters[_videoFilters[file] ?? 0].matrix)
              : null;
          final blob = video?.blob ?? await _publisher.preparePostImage(file);
          _session.check();
          if (!mounted) return;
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
            context.go(AppRoutes.reels);
          } else {
            context.canPop() ? context.pop() : context.go(AppRoutes.feed);
          }
        }
      });
    } catch (error) {
      var message = error is PublicationFailure
          ? error.message
          : 'Илгээж чадсангүй. Ноорог хэвээр байна; дахин оролдоно уу.';
      if (error is PublicationRejected) {
        // This request saved nothing, so the draft is editable again and the
        // next attempt uploads it under a new id. After an unanswered attempt
        // the row stays frozen instead, with that attempt's message.
        if (_unconfirmed == null) {
          _pendingRow = null;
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
    _captionFocus.dispose();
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
              tooltip: _choosing && _hasDraft ? 'Буцах' : 'Хаах',
              onPressed: (_loading || _picking) ? null : _requestClose,
              icon: Icon(
                  _choosing && _hasDraft ? AppIcons.back : AppIcons.close)),
          title: Text(
              widget.videoOnly
                  ? 'Богино видео'
                  : _choosing && _appending
                      ? 'Зураг, видео нэмэх'
                      : 'Шинэ пост',
              style: AppTextStyles.title),
          actions: [
            if (!_choosing)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: TextButton(
                  onPressed: (_loading || _picking || !_canShare) ? null : _post,
                  style: TextButton.styleFrom(
                    backgroundColor:
                        _canShare ? AppColors.accentStart : AppColors.bgSurface,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadii.sm)),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  ),
                  child: _loading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : Text(_pendingRow == null ? 'Хуваалцах' : 'Дахин шалгах',
                          style: AppTextStyles.labelMd.copyWith(
                              color: _canShare
                                  ? Colors.white
                                  : AppColors.textTertiary)),
                ),
              ),
          ],
        ),
        body: _underGallery(Column(children: [
          Expanded(
            // The whole (short) form stays built, so a field scrolled out of
            // view keeps its text, focus and keyboard.
            child: ListView(
                padding: const EdgeInsets.all(20),
                cacheExtent: 2000,
                children: [
              if (_picking)
                const Padding(
                    padding: EdgeInsets.only(bottom: 16),
                    child: Row(children: [
                      SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2)),
                      SizedBox(width: 12),
                      Expanded(child: Text('Медиа сонгож байна…'))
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
                              label: 'Зураг авах',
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
                            label: 'Бичлэг хийх',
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
                            ? 'Зураггүй пост: бичвэр тань энэ өнгөт карт болж нийтлэгдэнэ.'
                            : 'Зураггүй бол доор бичвэрээ бичээд шууд хуваалцаж болно.',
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

              Text('ТАЙЛБАР',
                  style: AppTextStyles.labelSm.copyWith(
                      color: AppColors.textSecondary, letterSpacing: 0.8)),
              const SizedBox(height: 8),
              TextField(
                controller: _captionCtrl,
                focusNode: _captionFocus,
                enabled: _canEdit,
                maxLines: 4,
                maxLength: 300,
                style: AppTextStyles.bodyMd.copyWith(color: AppColors.textPrimary),
                decoration: InputDecoration(
                    hintText: 'Өнөө шөнө юу болов? #hashtag, @нэр бичиж болно',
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
                Text('ДУУ',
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
                                  ? 'Дуу нэмэх (сонголтоор)'
                                  : '${_song!.title} · ${_song!.artist}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTextStyles.bodyMd.copyWith(
                                  color: _song != null
                                      ? AppColors.textPrimary
                                      : AppColors.textTertiary))),
                      if (_song != null)
                        IconButton(
                            tooltip: 'Дууг хасах',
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

              Text('БАЙРШИЛ',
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
                        child: Text(_venueName ?? 'Байршил нэмэх (сонголтоор)',
                            style: AppTextStyles.bodyMd.copyWith(
                                color: _venueName != null
                                    ? AppColors.textPrimary
                                    : AppColors.textTertiary))),
                    if (_venueName != null)
                      IconButton(
                          tooltip: 'Байршлыг хасах',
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
                    ? 'Байршилтай видео газрын хэмнэлд 7 хоног тооцогдоно. Видео болон байршил хэвээр үлдэнэ.'
                    : 'Байршилтай пост газрын хэмнэлд 7 хоног тооцогдоно. Пост болон байршил хэвээр үлдэнэ.',
                style:
                    AppTextStyles.bodyXs.copyWith(color: AppColors.textSecondary),
              ),
              const SizedBox(height: 16),
            ]),
          ),
          // "Хуваалцах" гүйлгэх хэсгийн гадна, доор нь бэхлэгдсэн: жижиг
          // дэлгэц, гар нээлттэй үед ч харагдана. Алдааны мэдэгдэл товчны
          // дээр, хэрэглэгчийн харж буй газарт гарна. (Дээд мөрний
          // "Хуваалцах" мөн хэвээр.)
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
                          ? 'Дахин шалгах'
                          : widget.videoOnly
                              ? 'Reel хуваалцах'
                              : _media.length > 1
                                  ? 'Хуваалцах (${_media.length})'
                                  : 'Хуваалцах',
                      onPressed: (!_canShare || _loading || _picking) ? null : _post,
                    ),
                  ]),
            ),
          ),
        ])),
      ));

  /// The gallery covers the [form], which keeps its text, place and preview
  /// while more photos are chosen.
  Widget _underGallery(Widget form) {
    final videoSlots = _freeVideoSlots(append: _appending);
    return Stack(fit: StackFit.expand, children: [
      Offstage(offstage: _choosing, child: form),
      if (_choosing)
        GalleryPicker(
          gallery: widget.gallery,
          kind: widget.videoOnly
              ? GalleryKind.videos
              : videoSlots > 0
                  ? GalleryKind.all
                  : GalleryKind.images,
          maxItems: _freeSlots(append: _appending),
          maxVideos: videoSlots,
          tileRatio: widget.videoOnly ? 3 / 4 : 1,
          problem: (item) => item.videoProblem(maxMb: _pickableVideoMb),
          onCamera: _cameraHere
              ? () => _chooseCamera(append: _appending)
              : null,
          onPicked: _takeFromGallery,
          onSystemPicker: () => _pickMedia(append: _appending),
          onUnavailable: () => setState(() {
            _galleryHere = false;
            _choosing = false;
          }),
          trailing: widget.videoOnly || _hasMedia
              ? null
              : TextButton.icon(
                  key: const ValueKey('post-write-words'),
                  onPressed: _picking ? null : _writeWords,
                  icon: const Icon(Icons.text_fields_rounded, size: 18),
                  label: const Text('Бичвэр')),
        ),
    ]);
  }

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
                Text('Илгээж байна...',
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
                  label: 'Дэвсгэр өнгө ${i + 1}',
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
            label: const Text('Зураг сонгох')),
      ]);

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
                      SizedBox.expand(
                          child: FittedBox(
                        fit: BoxFit.cover,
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
                      Text('Засах, filter',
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
                Text(
                    _media.length > 1
                        ? 'Илгээж байна ${_uploadIndex + 1}/${_media.length}...'
                        : 'Илгээж байна...',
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
        title: widget.videoOnly ? 'Видеоны байршил' : 'Постын байршил',
        helperText: widget.videoOnly
            ? 'Нийтэлснээс хойш 7 хоног газрын хэмнэлд тооцогдоно. Видео болон байршил хэвээр үлдэнэ.'
            : 'Нийтэлснээс хойш 7 хоног газрын хэмнэлд тооцогдоно. Пост болон байршил хэвээр үлдэнэ.',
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
          Text(videoOnly ? 'Видео сонгох' : 'Зураг, видео сонгох (10 хүртэл)',
              style: AppTextStyles.labelLg, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          Text(
              videoOnly
                  ? 'Нэг видео · 50MB хүртэл\nMP4, MOV, WebM'
                  : 'Зураг 25MB · Видео 50MB хүртэл\nMP4, MOV, WebM, JPG, PNG',
              textAlign: TextAlign.center,
              style:
                  AppTextStyles.bodyXs.copyWith(color: AppColors.textTertiary)),
        ],
      );
}
