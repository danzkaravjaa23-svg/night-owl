import '../../../core/widgets/content_review_notice.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import '../../discovery/widgets/venue_picker.dart';
import '../../map/providers/venue_story_activity_provider.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import '../../../core/services/device_gallery.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/services/supabase_service.dart';
import '../../../core/widgets/app_avatar.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/camera_choice.dart';
import '../../../core/widgets/gallery_picker.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/utils/image_uploader.dart';
import '../../../core/constants/photo_filters.dart';
import '../../../core/services/video_compress.dart';
import '../../../core/widgets/video_filter_strip.dart';
import '../../../core/constants/stickers.dart';
import '../../../core/widgets/owl_sticker.dart';
import '../../../core/constants/story_music.dart';
import '../../../core/utils/web_audio.dart';
import '../../../core/utils/web_media_picker.dart';
import '../providers/stories_provider.dart';
import '../../post/services/content_publication.dart';
import '../widgets/story_sticker.dart';
import '../widgets/story_video.dart';
import 'story_camera.dart';

const _kStoryEmojis = [
  '😀',
  '😂',
  '😍',
  '🥳',
  '😎',
  '🔥',
  '❤️',
  '✨',
  '💯',
  '🎉',
  '🍻',
  '🥂',
  '🌃',
  '🌙',
  '⭐',
  '🎶',
  '💃',
  '🕺',
  '📍',
  '👀',
  '🙌',
  '💋',
  '🤩',
  '🫶',
];

const _kTextColors = [
  Colors.white,
  Colors.black,
  Color(0xFFFF3B7B),
  Color(0xFFFFD60A),
  Color(0xFF32D6FF),
  Color(0xFF7CFF6B),
];

// Зурсан зураасны нэг шугам (өнгө + цэгүүд)
class _Stroke {
  final Color color;
  final double width;
  final List<Offset> points;
  _Stroke(this.color, this.width) : points = [];
}

class _DrawPainter extends CustomPainter {
  final List<_Stroke> strokes;
  _DrawPainter(this.strokes);
  @override
  void paint(Canvas canvas, Size size) {
    for (final s in strokes) {
      if (s.points.isEmpty) continue;
      final paint = Paint()
        ..color = s.color
        ..strokeWidth = s.width
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      final path = Path()..moveTo(s.points.first.dx, s.points.first.dy);
      if (s.points.length == 1) {
        canvas.drawPoints(ui.PointMode.points, s.points, paint);
        continue;
      }
      for (var i = 1; i < s.points.length; i++) {
        path.lineTo(s.points[i].dx, s.points[i].dy);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_DrawPainter old) => true;
}

/// The media and music columns of a story row. Music is photo-only: the
/// viewer would play a video's own sound and the track at once.
@visibleForTesting
Map<String, dynamic> storyMediaFields(
    {required bool video,
    required int videoSeconds,
    String? songUrl,
    String? songTitle,
    String? songArtist}) {
  final music = !video && songTitle != null;
  return {
    'media_type': video ? 'video' : 'image',
    // A photo with a track stays up long enough to hear it (viewer: 5..30s).
    'duration': video ? videoSeconds : (music ? 15 : 5),
    if (music) ...{
      // Bundled tracks travel as title + artist; the server only accepts
      // music_url values inside our own Storage.
      if (songUrl != null && !songUrl.startsWith(kBundledAudioPrefix))
        'music_url': songUrl,
      'music_title': songTitle,
      if (songArtist != null) 'music_artist': songArtist,
    },
  };
}

class CreateStoryScreen extends ConsumerStatefulWidget {
  final ContentPublicationService? publicationService;
  final Future<Uint8List?> Function()? imagePicker;
  final DeviceGallery gallery;
  final VenueCatalogLoader? venueLoader;

  /// A post shared to the story: its drawn picture and its id.
  final Uint8List? initialImage;
  final String? sharedPostId;
  const CreateStoryScreen(
      {super.key,
      this.publicationService,
      this.imagePicker,
      this.gallery = const DeviceGallery(),
      this.venueLoader,
      this.initialImage,
      this.sharedPostId});
  @override
  ConsumerState<CreateStoryScreen> createState() => _CreateStoryScreenState();
}

class _CreateStoryScreenState extends ConsumerState<CreateStoryScreen> {
  Uint8List? _bytes;
  bool _isVideo = false;
  String _videoExt = 'mp4';
  String? _videoPreviewUrl; // blob URL — сонгосон видеог урьдчилан харах
  int _videoDurationSecs = 5; // видеоны бодит урт (metadata-аас)

  // Текст overlay
  String _text = '';
  Offset? _textPos;

  /// Owl stickers and emoji on a photo, beside the words and as many as
  /// wanted. A video carries one owl sticker in its caption instead.
  final _stickers = <StorySticker>[];
  StorySticker? _stickerPicked;
  String? _videoSticker;
  int _font = 0;
  int _color = 0;

  // Өнгөний filter
  int _filter = 0;
  bool _filterBar = false;

  // Height of the bottom panel (chips + share), which bounds the toolbar.
  double _bottomPanelHeight = 0;

  String? _venueId;
  String? _venueRef;
  // The post this story shows; dropped when other media replaces it.
  String? _sharedPostId;
  String? _venueName;
  bool _choosingVenue = false;
  final List<Map<String, dynamic>> _mentions = [];
  late final ContentPublicationService _publisher;
  late final PublicationSession _session;
  bool _picking = false;

  /// Whether the phone's photos can be shown inside the app; if not, there
  /// are buttons for the phone's own picker (or the one passed in).
  late bool _galleryHere =
      widget.imagePicker == null && widget.gallery.possible;
  bool _allowExit = false;
  Map<String, dynamic>? _pendingRow;
  // Message of a publish attempt for _pendingRow that got no answer: that
  // insert may have committed, so a later refusal must not unlock the draft.
  String? _unconfirmed;
  String _progressLabel = 'Медиа бэлдэж байна…';
  bool _busy = false;
  String? _error;

  // Хөгжим
  String? _songTitle;
  String? _songArtist;
  String? _songUrl;
  Offset? _songPos;
  final WebAudio _previewPlayer = WebAudio();

  // Зураас (draw)
  bool _drawMode = false;
  int _drawColor = 2; // pink
  final List<_Stroke> _strokes = [];

  final _boundaryKey = GlobalKey();

  /// Pinch to zoom in or out and drag to place the photo; baked on share.
  final _photoFrame = TransformationController();

  bool get _canEdit =>
      !_busy && !_picking && _pendingRow == null && _session.isCurrent;

  // Never leave a silent tap: say why the draft cannot continue.
  void _explainIfSessionChanged() {
    if (_session.isCurrent || !mounted) return;
    setState(() => _error =
        'Нэвтрэлт шинэчлэгдсэн байна. Энэ цонхыг хаагаад дахин нээнэ үү.');
  }

  @override
  void initState() {
    super.initState();
    _publisher = widget.publicationService ?? ContentPublicationService();
    _session = _publisher.captureSession();
    if (widget.initialImage != null) {
      _bytes = widget.initialImage;
      _sharedPostId = widget.sharedPostId;
    }
  }

  Future<void> _requestClose() async {
    if (_busy || _picking) return;
    if (_bytes != null) {
      final discard = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
                title: const Text('Нооргоос гарах уу?'),
                content: Text(_pendingRow == null
                    ? 'Сонгосон медиа болон засварууд энэ дэлгэцээс гарахад хадгалагдахгүй.'
                    : 'Нийтлэлийн төлөв тодорхойгүй байна. Story-гаа шалгана уу; гарах нь серверийн хүсэлтийг цуцлахгүй.'),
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
      if (mounted) context.canPop() ? context.pop() : context.go('/feed');
    });
  }

  Future<void> _acceptImage(Uint8List? bytes) async {
    if (bytes == null || !mounted || !_session.isCurrent) return;
    if (bytes.isEmpty || bytes.length > 25 * 1024 * 1024) {
      throw const PublicationFailure('Зураг хоосон эсвэл 25MB-ээс том байна.');
    }
    final codec = await ui
        .instantiateImageCodec(bytes, targetWidth: 32)
        .timeout(const Duration(seconds: 10));
    codec.dispose();
    if (!mounted || !_session.isCurrent) return;
    setState(() {
      _bytes = bytes;
      _sharedPostId = null;
      _isVideo = false;
      _error = null;
      _photoFrame.value = Matrix4.identity();
      _clearVideoPreview();
    });
  }

  @override
  void dispose() {
    _session.close();
    _previewPlayer.dispose();
    _photoFrame.dispose();
    if (_videoPreviewUrl != null) revokeBlobUrl(_videoPreviewUrl!);
    super.dispose();
  }

  // Видеоны preview blob URL-ыг цэвэрлэнэ
  void _clearVideoPreview() {
    if (_videoPreviewUrl != null) {
      revokeBlobUrl(_videoPreviewUrl!);
      _videoPreviewUrl = null;
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(m),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 2)));

  // ── Медиа сонгох ──
  static const _photoFailed = 'Зураг уншиж чадсангүй. Өөр зураг сонгоно уу.';
  static const _videoFailed = 'Видео сонгоход алдаа гарлаа.';

  /// Runs one choice of media; [failed] is said when it did not work.
  Future<void> _whilePicking(
      String failed, Future<void> Function() pick) async {
    if (!_canEdit) {
      _explainIfSessionChanged();
      return;
    }
    setState(() => _picking = true);
    try {
      await pick();
    } on VideoTooLargeException catch (error) {
      if (mounted) {
        _toast('Видео хэт том байна (дээд тал нь ${error.limitMb} MB)');
      }
    } catch (error) {
      if (mounted) {
        _toast(error is PublicationFailure ? error.message : failed);
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  /// The photo or video tapped in the gallery inside the app. 1920 is the
  /// long side of a 9:16 story, 1080 wide.
  Future<void> _takeFromGallery(GalleryItem item) =>
      _whilePicking(item.isVideo ? _videoFailed : _photoFailed, () async {
        final file = XFile(await widget.gallery.file(item, maxSide: 1920));
        await _acceptFile(file, isVideo: item.isVideo);
      });

  /// The phone's own picker, with photos and videos together.
  Future<void> _pickFromPhone() => _whilePicking(_photoFailed, () async {
        final picked = await ImageUploader.pickPhotoOrVideo();
        if (picked != null) {
          await _acceptFile(picked.file, isVideo: picked.isVideo);
        }
      });

  Future<void> _acceptFile(XFile file, {required bool isVideo}) async => isVideo
      ? _acceptVideo(await ImageUploader.readVideo(file))
      : _acceptImage(await file.readAsBytes());

  Future<void> _pickGallery() => _whilePicking(
      _photoFailed,
      () async => _acceptImage(widget.imagePicker != null
          ? await widget.imagePicker!()
          : kIsWeb
              ? await pickImageBytes()
              : await ImageUploader.pickBytesFromGallery()));

  Future<void> _pickVideo() => _whilePicking(
      _videoFailed,
      () async => _acceptVideo(
          kIsWeb ? await pickVideoBytes() : await ImageUploader.pickVideo()));

  /// The camera takes a photo, or records a video of up to a minute.
  Future<void> _openCamera() async {
    if (!kIsWeb && _canEdit) {
      final video = await chooseCameraMode(context);
      if (video == null || !mounted) return;
      if (video) {
        return _whilePicking(
            'Бичлэг хийж чадсангүй. Камерын зөвшөөрлөө шалгана уу.',
            () async => _acceptVideo(await ImageUploader.recordVideo()));
      }
    }
    return _takePhoto();
  }

  Future<void> _takePhoto() => _whilePicking(
          'Камер нээж, зураг уншиж чадсангүй. Зөвшөөрлөө шалгана уу.',
          () async {
        final result = await openStoryCamera(context);
        if (!mounted || !_session.isCurrent) return;
        if (result.bytes != null) return _acceptImage(result.bytes);
        if (!result.unsupported) return;
        await _acceptImage(kIsWeb
            ? await pickCameraPhoto()
            : await ImageUploader.pickBytesFromCamera());
      });

  Future<void> _acceptVideo(({Uint8List bytes, String ext})? video) async {
    if (video == null || !mounted || !_session.isCurrent) return;
    if (video.bytes.isEmpty ||
        video.bytes.length > VideoTooLargeException.maxBytes ||
        !const {'mp4', 'mov', 'm4v', 'webm'}
            .contains(video.ext.toLowerCase())) {
      throw const PublicationFailure(
          '50MB хүртэл MP4, MOV эсвэл WebM видео сонгоно уу.');
    }
    final mime = _videoContentType(video.ext.toLowerCase());
    final seconds = await videoDurationOf(video.bytes, mime);
    if (!mounted || !_session.isCurrent) return;
    if (seconds == null ||
        !seconds.isFinite ||
        seconds <= 0 ||
        seconds > 60) {
      throw const PublicationFailure(
          'Видео тоглуулах боломжгүй эсвэл 60 секундээс урт байна. Богино видео сонгоно уу.');
    }
    setState(() {
      _clearVideoPreview();
      _error = null;
      _bytes = video.bytes;
      _sharedPostId = null;
      // A look chosen for a photo is not carried over to the video.
      _filter = 0;
      _filterBar = false;
      _isVideo = true;
      _videoExt = video.ext.toLowerCase();
      _videoDurationSecs = seconds.ceil();
      _videoPreviewUrl = createBlobUrl(video.bytes, mime);
      // Music is photo-only: a track picked earlier never rides on a video.
      _clearSong();
    });
  }

  // Сонгосон filter-ийг widget дээр хэрэглэнэ (idx 0 = Original)
  Widget _filtered(int idx, Widget child) {
    final m = kPhotoFilters[idx].matrix;
    if (m == null) return child;
    return ColorFiltered(colorFilter: ColorFilter.matrix(m), child: child);
  }

  TextStyle _textStyle(double size) {
    final c = _kTextColors[_color];
    switch (_font) {
      case 1:
        return GoogleFonts.playfairDisplay(
            fontSize: size, color: c, fontWeight: FontWeight.w700);
      case 2:
        return GoogleFonts.pacifico(fontSize: size * 0.92, color: c);
      case 3:
        return GoogleFonts.bebasNeue(
                fontSize: size * 1.15, color: c, letterSpacing: 1.5)
            .copyWith(fontFamilyFallback: [
          GoogleFonts.onest(fontWeight: FontWeight.w700).fontFamily!
        ]);
      default:
        return GoogleFonts.manrope(
            fontSize: size, color: c, fontWeight: FontWeight.w800);
    }
  }

  Future<void> _editText() async {
    if (!_canEdit) return;
    final ctrl = TextEditingController(text: _text);
    // Диалог/sheet нь энгийн UI гадаргуу — theme-ийг дагана
    // (зөвхөн story канвас өөрөө үргэлж харанхуй)
    final res = await showDialog<String>(
      context: context,
      // Диалогийг өөрийнх нь context-оор хаана — хуудасны context нь
      // хуудсыг өөрийг нь pop хийж болзошгүй.
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.bgElevated,
        title: const Text('Текст'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLines: 3,
          style: TextStyle(color: AppColors.textPrimary),
          decoration: InputDecoration(
              hintText: 'Текст бичих...',
              hintStyle: TextStyle(color: AppColors.textTertiary)),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Болих')),
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(ctrl.text),
              child: const Text('Болсон')),
        ],
      ),
    );
    if (res != null && mounted && _canEdit) setState(() => _text = res);
  }

  // Story-гийн sheet-үүд дээрх диалог шиг theme-ийг дагана. Агуулгын өнгийг
  // sheet-ийн Theme-ээс авдаг тул `showAppSheet(dark: true)` болгоход ч зөв
  // уншигдана. Хаахдаа ЗӨВХӨН sheet-ийн context-ийг хэрэглэнэ.
  Future<void> _pickSticker() async {
    if (!_canEdit) return;
    final e = await showAppSheet<String>(
      context: context,
      // Доорх SafeArea emoji-ийн сүүлийн мөрийг gesture/nav bar-ын дээр
      // гаргана (дээд талыг showAppSheet-ийн useSafeArea хамгаална).
      builder: (sheetContext) => SafeArea(
          top: false,
          child: SingleChildScrollView(
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                const AppSheetHeader(title: 'Owl stickers'),
                Padding(
                    padding: const EdgeInsets.fromLTRB(
                        AppSpacing.page, 0, AppSpacing.page, AppSpacing.x4),
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(spacing: 10, runSpacing: 10, children: [
                            for (final s in kOwlStickers)
                              GestureDetector(
                                  key: ValueKey('owl-sticker-$s'),
                                  onTap: () =>
                                      Navigator.of(sheetContext).pop(s),
                                  child: OwlSticker(s, size: 76)),
                          ]),
                          const SizedBox(height: 18),
                          Text('Emoji',
                              style: AppTextStyles.labelMd.copyWith(
                                  color: Theme.of(sheetContext)
                                      .colorScheme
                                      .onSurface)),
                          const SizedBox(height: 10),
                          Wrap(
                              spacing: 12,
                              runSpacing: 12,
                              alignment: WrapAlignment.center,
                              children: _kStoryEmojis
                                  .map((s) => GestureDetector(
                                      onTap: () =>
                                          Navigator.of(sheetContext).pop(s),
                                      child: Text(s,
                                          style:
                                              const TextStyle(fontSize: 34))))
                                  .toList()),
                          const SizedBox(height: 12),
                        ])),
              ]))),
    );
    if (e == null || !mounted || !_canEdit) return;
    setState(() {
      if (_isVideo) {
        isOwlSticker(e) ? _videoSticker = e : _text = '$_text$e';
        return;
      }
      // Each new one starts a little lower, not on top of the last.
      final sticker = StorySticker(e,
          center: Offset(0.5, 0.28 + 0.12 * (_stickers.length % 4)));
      _stickers.add(sticker);
      _stickerPicked = sticker;
    });
  }

  Future<void> _pickVenue() async {
    if (!_canEdit || _choosingVenue) return;
    _choosingVenue = true;
    try {
      final v = await pickDiscoveryVenue(context,
          selectedRef: _venueRef,
          title: 'Story-гийн байршил',
          helperText:
              'Байршил нэмбэл энэ story газрын зураг дээрх өнөөдрийн идэвхэд тооцогдоно. Story-гийн нууцлал хэвээр үлдэнэ.',
          loader: widget.venueLoader);
      if (v != null && mounted && _canEdit) {
        setState(() {
          _venueId = v['venue_id'] as String?;
          _venueRef = v['ref'] as String;
          _venueName = v['name'] as String;
        });
      }
    } finally {
      _choosingVenue = false;
    }
  }

  Future<void> _pickMentions() async {
    if (!_canEdit) return;
    final u = await showAppSheet<Map<String, dynamic>>(
      context: context,
      builder: (_) => const _PickerSheet(mode: _PickerMode.user),
    );
    if (u != null &&
        mounted &&
        _canEdit &&
        !_mentions.any((m) => m['id'] == u['id'])) {
      setState(() => _mentions.add(u));
    }
  }

  // Хөгжмийн цуглуулга — дуу сонгох
  Future<void> _musicSheet() async {
    if (!_canEdit) return;
    final picked = await showAppSheet<int>(
      context: context,
      builder: (sheetContext) {
        final scheme = Theme.of(sheetContext).colorScheme;
        return SafeArea(
            top: false,
            child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AppSheetHeader(
                      title: 'Хөгжим',
                      trailing: _songTitle == null
                          ? null
                          : TextButton(
                              style: TextButton.styleFrom(
                                  foregroundColor: scheme.error),
                              onPressed: () =>
                                  Navigator.of(sheetContext).pop(-1),
                              child: const Text('Хасах'))),
                  if (kStorySongs.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                          AppSpacing.page, 0, AppSpacing.page, AppSpacing.x4),
                      child: Text(
                        'Хөгжмийн сан бэлтгэгдэж байна. Одоогоор зураг эсвэл өөрийн дуу оруулсан видеогоор story хуваалцаарай.',
                        style: AppTextStyles.bodySm.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                        AppSpacing.page, 0, AppSpacing.page, AppSpacing.x4),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                          maxHeight:
                              MediaQuery.sizeOf(sheetContext).height * 0.5),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: kStorySongs.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 4),
                        itemBuilder: (_, i) {
                          final s = kStorySongs[i];
                          final sel = _songUrl == s.url;
                          return GestureDetector(
                            onTap: () {
                              _previewSong(s); // даруй сонсгоно
                              // сонгоод хаана
                              Navigator.of(sheetContext).pop(i);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 12),
                              decoration: BoxDecoration(
                                  color: sel
                                      ? AppColors.accentStart
                                          .withValues(alpha: 0.18)
                                      : scheme.surface,
                                  borderRadius: BorderRadius.circular(AppRadii.md),
                                  border: Border.all(
                                      color: sel
                                          ? AppColors.accentStart
                                          : Colors.transparent)),
                              child: Row(children: [
                                Container(
                                    width: 38,
                                    height: 38,
                                    decoration: BoxDecoration(
                                        gradient: AppColors.accentGradient,
                                        borderRadius: BorderRadius.circular(AppRadii.sm)),
                                    child: const Icon(Icons.play_arrow_rounded,
                                        color: Colors.white, size: 22)),
                                const SizedBox(width: 12),
                                Expanded(
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                      Text(s.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTextStyles.bodyMd.copyWith(
                                              color: scheme.onSurface,
                                              fontWeight: FontWeight.w600)),
                                      Text(s.artist,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTextStyles.bodyXs.copyWith(
                                              color: scheme.onSurfaceVariant)),
                                    ])),
                                if (sel)
                                  // primary = текст/icon-ы accent (accentText)
                                  Icon(Icons.check_circle,
                                      color: scheme.primary, size: 20),
                              ]),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ]));
      },
    );
    if (picked == null || !mounted || !_canEdit) return;
    if (picked < 0) setState(_clearSong);
    // picked >= 0 үед сонголт _previewSong дотор хийгдсэн
  }

  void _clearSong() {
    _previewPlayer.stop();
    _songTitle = null;
    _songArtist = null;
    _songUrl = null;
    _songPos = null;
  }

  // Сонгосон дууг давталттайгаар тоглуулж сонсгоно
  void _previewSong(StorySong s) {
    if (!_canEdit) return;
    _previewPlayer.play(s.url, loop: true);
    setState(() {
      _songTitle = s.title;
      _songArtist = s.artist;
      _songUrl = s.url;
    });
  }

  Future<void> _share() async {
    if (_bytes == null || _busy || _picking) return;
    if (!_session.isCurrent) {
      setState(() => _error =
          'Нэвтрэх хаяг өөрчлөгдсөн байна. Нооргийг өөр хаягаар нийтлэхгүй.');
      return;
    }
    final bytes = _bytes!;
    final video = _isVideo;
    final caption =
        joinStoryCaption(_text, video ? _videoSticker : null);
    final metadata = <String, dynamic>{
      'user_id': _session.ownerId,
      ...storyMediaFields(
          video: video,
          videoSeconds: _videoDurationSecs,
          songUrl: _songUrl,
          songTitle: _songTitle,
          songArtist: _songArtist),
      if (_venueId != null) 'venue_id': _venueId,
      if (_venueRef != null) 'venue_ref': _venueRef,
      if (_sharedPostId != null) 'shared_post_id': _sharedPostId,
      if (_mentions.isNotEmpty)
        'mentions':
            _mentions.map((m) => m['id'] as String).toList(growable: false),
    };
    setState(() {
      _drawMode = false;
      _stickerPicked = null; // its frame is not part of the photo
      _busy = true;
      _error = null;
      _progressLabel = 'Медиа бэлдэж байна…';
    });
    try {
      if (_pendingRow == null) {
        var output = bytes;
        var ext = _videoExt;
        var mime = _videoContentType(ext);
        final colours = kPhotoFilters[_filter].matrix;
        if (video && colours != null) {
          setState(() => _progressLabel = 'Видеонд filter хийж байна…');
          final String path;
          try {
            path = await filterVideoForUpload(_videoPreviewUrl!, colours);
          } catch (_) {
            throw const PublicationFailure(
                'Видеонд filter хийж чадсангүй. Дахин оролдох эсвэл filter-гүй нийтэлнэ үү.');
          }
          output = await XFile(path).readAsBytes();
          ext = 'mp4';
          mime = _videoContentType(ext);
        }
        if (!video) {
          final hasOverlay = caption.isNotEmpty ||
              _stickers.isNotEmpty ||
              _strokes.isNotEmpty ||
              _filter != 0 ||
              !_photoFrame.value.isIdentity();
          if (hasOverlay) {
            await WidgetsBinding.instance.endOfFrame;
            await GoogleFonts.pendingFonts()
                .timeout(const Duration(seconds: 10));
            _session.check();
            if (!mounted) return;
            final boundary = _boundaryKey.currentContext?.findRenderObject();
            if (boundary is! RenderRepaintBoundary) {
              throw const PublicationFailure(
                  'Засвартай зургийг бэлдэж чадсангүй. Ноорог хэвээр байна.');
            }
            final image = await boundary
                .toImage(pixelRatio: 2)
                .timeout(const Duration(seconds: 8));
            try {
              final data =
                  await image.toByteData(format: ui.ImageByteFormat.png);
              if (data == null) {
                throw const PublicationFailure(
                    'Засвартай зургийг бэлдэж чадсангүй. Дахин оролдоно уу.');
              }
              output = data.buffer.asUint8List();
            } finally {
              image.dispose();
            }
          }
          output = await _publisher.prepareStoryImage(output);
          final type = ContentPublicationService.imageType(output);
          ext = type.ext;
          mime = type.mime;
        }
        _session.check();
        if (!mounted) return;
        setState(() => _progressLabel = 'Медиа илгээж байна…');
        final id = ContentPublicationService.newId();
        final url = await _publisher.uploadStory(_session, output,
            path: '${_session.ownerId}/$id.$ext', contentType: mime);
        _session.check();
        if (!mounted) return;
        _pendingRow = Map.unmodifiable({
          ...metadata,
          'id': id,
          'media_url': url,
          'caption': video && caption.isNotEmpty ? caption : null
        });
      }
      setState(() => _progressLabel = 'Нийтлэлийг баталгаажуулж байна…');
      final status =
          await _publisher.publish(_session, 'stories', _pendingRow!);
      if (!mounted || !_session.isCurrent) return;
      showPublicationFeedback(context, SavedContentKind.story, status);
      _previewPlayer.stop();
      ref.invalidate(storiesProvider);
      ref.invalidate(venueStoryActivityProvider);
      setState(() => _allowExit = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _session.isCurrent) {
          context.canPop() ? context.pop() : context.go('/feed');
        }
      });
    } catch (error) {
      var message = error is PublicationFailure
          ? error.message
          : 'Нийтэлж чадсангүй. Засварууд хэвээр байна; дахин оролдоно уу.';
      if (error is PublicationRejected) {
        if (metadata['shared_post_id'] != null && _unconfirmed == null) {
          message = 'Энэ нийтлэлийг story-д хуваалцах боломжгүй болсон '
              '(устгагдсан эсвэл хаалттай болсон).';
        }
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
      if (mounted) setState(() => _busy = false);
    }
  }

  String _videoContentType(String ext) => switch (ext) {
        'webm' => 'video/webm',
        'mov' => 'video/quicktime',
        'm4v' => 'video/x-m4v',
        _ => 'video/mp4',
      };

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _allowExit || (_bytes == null && !_busy && !_picking),
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _requestClose();
      },
      child: AbsorbPointer(
          absorbing: _busy || _picking,
          child: _bytes == null ? _pickerScreen() : _editorScreen()),
    );
  }

  Widget _editorScreen() {
    final hasText = _text.trim().isNotEmpty;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(fit: StackFit.expand, children: [
        // ── Preview ──
        if (_isVideo)
          _videoPreviewUrl != null
              // Сонгосон видеог шууд урьдчилан харуулна (muted, loop)
              ? Positioned.fill(
                  child: FilteredColours(
                      index: _filter,
                      child: StoryVideoView(
                          url: _videoPreviewUrl!, loop: true)))
              : Container(
                  color: Colors.black,
                  child: const Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.movie_creation_outlined,
                        color: Colors.white54, size: 64),
                    SizedBox(height: 12),
                    Text('Видео бэлэн',
                        style: TextStyle(color: Colors.white54)),
                  ])))
        else
          // Канвасыг 9:16-д барина — desktop цонхон дээр bake хийсэн зураг
          // хэвтээ гарахаас сэргийлнэ (хажуу талд хар gutters)
          Positioned.fill(
              child: Center(
                  child: AspectRatio(
                      aspectRatio: 9 / 16,
                      child: LayoutBuilder(builder: (ctx, cons) {
                        final w = cons.maxWidth, h = cons.maxHeight;
                        final pos = _textPos ?? Offset(w * 0.1, h * 0.42);
                        return Stack(fit: StackFit.expand, children: [
                          RepaintBoundary(
                            key: _boundaryKey,
                            child: Stack(fit: StackFit.expand, children: [
                              Positioned.fill(
                                  child: ColoredBox(
                                      color: Colors.black,
                                      child: InteractiveViewer(
                                          transformationController: _photoFrame,
                                          panEnabled: _canEdit && !_drawMode,
                                          scaleEnabled: _canEdit && !_drawMode,
                                          minScale: 0.4,
                                          maxScale: 5,
                                          boundaryMargin: const EdgeInsets.all(
                                              double.infinity),
                                          child: SizedBox(
                                              width: w,
                                              height: h,
                                              child: _filtered(
                                                  _filter,
                                                  Image.memory(_bytes!,
                                                      fit: BoxFit.cover)))))),
                              // Зурсан зураас
                              if (_strokes.isNotEmpty)
                                Positioned.fill(
                                    child: IgnorePointer(
                                        child: CustomPaint(
                                            painter: _DrawPainter(_strokes)))),
                              for (final sticker in _stickers)
                                StoryStickerView(
                                    key: ObjectKey(sticker),
                                    sticker: sticker,
                                    canvas: Size(w, h),
                                    enabled: _canEdit && !_drawMode,
                                    selected: sticker == _stickerPicked,
                                    onSelect: () => setState(
                                        () => _stickerPicked = sticker),
                                    onChanged: () => setState(() {}),
                                    onRemove: () => setState(() {
                                          _stickers.remove(sticker);
                                          _stickerPicked = null;
                                        })),
                              if (hasText)
                                Positioned(
                                    left: pos.dx,
                                    top: pos.dy,
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onPanUpdate: (!_canEdit || _drawMode)
                                          ? null
                                          : (d) => setState(() {
                                                final cur = _textPos ??
                                                    Offset(w * 0.1, h * 0.42);
                                                _textPos = cur + d.delta;
                                              }),
                                      onTap: (!_canEdit || _drawMode)
                                          ? null
                                          : _editText,
                                      child: SizedBox(
                                          width: w * 0.8,
                                          child: Text(_text,
                                                  textAlign: TextAlign.center,
                                                  style: _textStyle(30)
                                                      .copyWith(shadows: const [
                                                    Shadow(
                                                        blurRadius: 12,
                                                        color: Colors.black54)
                                                  ]))),
                                    )),
                            ]),
                          ),
                          // Хөгжмийн sticker (чирэгддэг) — bake-д ОРОХГҮЙ:
                          // viewer DB-ийн music_title/artist-аас өөрөө харуулдаг тул
                          // зурагт бас baked байвал давхардана
                          if (_songTitle != null)
                            Positioned(
                                left:
                                    (_songPos ?? Offset(w * 0.16, h * 0.8)).dx,
                                top: (_songPos ?? Offset(w * 0.16, h * 0.8)).dy,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onPanUpdate: (!_canEdit || _drawMode)
                                      ? null
                                      : (d) => setState(() {
                                            final cur = _songPos ??
                                                Offset(w * 0.16, h * 0.8);
                                            _songPos = cur + d.delta;
                                          }),
                                  onTap: (!_canEdit || _drawMode)
                                      ? null
                                      : _musicSheet,
                                  child: Container(
                                    padding:
                                        const EdgeInsets.fromLTRB(10, 7, 14, 7),
                                    decoration: BoxDecoration(
                                        color: Colors.black
                                            .withValues(alpha: 0.55),
                                        borderRadius: BorderRadius.circular(AppRadii.lg),
                                        border:
                                            Border.all(color: Colors.white24)),
                                    child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.music_note_rounded,
                                              color: Colors.white, size: 16),
                                          const SizedBox(width: 6),
                                          ConstrainedBox(
                                              constraints: BoxConstraints(
                                                  maxWidth: w * 0.6),
                                              child: Text(
                                                  '$_songTitle · $_songArtist',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                      color: Colors.white,
                                                      fontSize: 13,
                                                      fontWeight:
                                                          FontWeight.w600))),
                                        ]),
                                  ),
                                )),
                          // Зурах горимын gesture overlay (хамгийн дээр)
                          if (_drawMode)
                            Positioned.fill(
                                child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onPanStart: (d) => setState(() {
                                final s = _Stroke(_kTextColors[_drawColor], 5);
                                s.points.add(d.localPosition);
                                _strokes.add(s);
                              }),
                              onPanUpdate: (d) => setState(() {
                                if (_strokes.isNotEmpty) {
                                  _strokes.last.points.add(d.localPosition);
                                }
                              }),
                            )),
                        ]);
                      })))),

        // Caption (видеоны үед — bake хийхгүй тул overlay)
        if (_isVideo && (hasText || _videoSticker != null))
          Center(
              child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    if (hasText)
                      Text(_text,
                          textAlign: TextAlign.center,
                          style: _textStyle(28).copyWith(shadows: const [
                            Shadow(blurRadius: 12, color: Colors.black)
                          ])),
                    if (_videoSticker != null)
                      GestureDetector(
                          key: const ValueKey('story-video-sticker'),
                          onTap: _canEdit
                              ? () => setState(() => _videoSticker = null)
                              : null,
                          child: OwlSticker(_videoSticker!, size: 180)),
                  ]))),

        const IgnorePointer(
            child: DecoratedBox(
                decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
              Colors.black45,
              Colors.transparent,
              Colors.transparent,
              Colors.black87
            ],
                        stops: [
              0,
              0.16,
              0.62,
              1
            ])))),

        // Дээд: хаах (шууд URL-ээр орсон бол feed рүү)
        SafeArea(
            child: Align(
                alignment: Alignment.topLeft,
                child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: GlassIconButton(
                        icon: AppIcons.close,
                        onMedia: true,
                        tooltip: 'Хаах',
                        onTap: _requestClose)))),

        // Баруун toolbar — hidden while drawing (the draw bar takes the top).
        // Bounded to the space above the bottom panel (measured, so it grows
        // with the filter strip, venue, mentions and large text) and
        // scrollable, so its buttons are never covered on short phones.
        if (!_drawMode)
          SafeArea(
            child: LayoutBuilder(
              builder: (context, safe) => Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8, right: 8),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                        maxHeight: math.max(
                            0.0, safe.maxHeight - 8 - _bottomPanelHeight - 8)),
                    child: SingleChildScrollView(
                        child: Column(children: [
                      _toolBtn(Icons.text_fields_rounded, _editText),
                      if (hasText && !_isVideo) ...[
                        _toolBtnChild(
                            Text('Aa',
                                style: _textStyle(15)
                                    .copyWith(color: Colors.white)),
                            () => setState(() => _font = (_font + 1) % 4)),
                        _toolBtnChild(
                            Container(
                                width: 18,
                                height: 18,
                                decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: _kTextColors[_color],
                                    border: Border.all(color: Colors.white54))),
                            () => setState(() =>
                                _color = (_color + 1) % _kTextColors.length)),
                      ],
                      _toolBtn(Icons.emoji_emotions_outlined, _pickSticker),
                      if (!_isVideo)
                        Tooltip(
                            message: 'Хөгжим',
                            child: _toolBtn(
                                Icons.music_note_rounded, _musicSheet,
                                active: _songTitle != null)),
                      _toolBtn(Icons.alternate_email_rounded, _pickMentions),
                      if (!_isVideo ||
                          (canFilterVideo && _videoPreviewUrl != null))
                        _toolBtn(Icons.auto_awesome_rounded,
                            () => setState(() => _filterBar = !_filterBar),
                            active: _filterBar || _filter != 0),
                      if (!_isVideo)
                        _toolBtn(Icons.brush_rounded,
                            () => setState(() => _drawMode = !_drawMode),
                            active: _drawMode),
                      Tooltip(
                          message: _venueRef == null
                              ? 'Байршил нэмэх'
                              : 'Байршил солих',
                          child: _toolBtn(
                              _venueRef == null
                                  ? AppIcons.venue
                                  : AppIcons.venueActive,
                              _pickVenue,
                              active: _venueRef != null)),
                    ])),
                  ),
                ),
              ),
            ),
          ),

        // Зурах горимын удирдлага — below the close button (the right toolbar
        // is hidden while drawing), scaled down rather than overlapping the
        // corner controls on narrow phones. Every control has a 44pt-tall
        // hit area.
        if (_drawMode)
          SafeArea(
              child: Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 60, 16, 0),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(AppRadii.lg)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          // Өнгө сонгох
                          for (var i = 0; i < _kTextColors.length; i++)
                            GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () => setState(() => _drawColor = i),
                                child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 10),
                                    child: Container(
                                        width: 24,
                                        height: 24,
                                        decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: _kTextColors[i],
                                            border: Border.all(
                                                color: _drawColor == i
                                                    ? Colors.white
                                                    : Colors.white24,
                                                width: _drawColor == i
                                                    ? 3
                                                    : 1))))),
                          Container(
                              width: 1,
                              height: 24,
                              color: Colors.white24,
                              margin:
                                  const EdgeInsets.symmetric(horizontal: 6)),
                          // Буцаах
                          GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: _strokes.isEmpty
                                  ? null
                                  : () => setState(() => _strokes.removeLast()),
                              child: SizedBox(
                                  height: 44,
                                  child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8),
                                      child: Icon(Icons.undo_rounded,
                                          size: 22,
                                          color: _strokes.isEmpty
                                              ? Colors.white30
                                              : Colors.white)))),
                          // Болсон
                          GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => setState(() => _drawMode = false),
                              child: const SizedBox(
                                  height: 44,
                                  child: Padding(
                                      padding:
                                          EdgeInsets.symmetric(horizontal: 8),
                                      child: Center(
                                          child: Text('Болсон',
                                              style: TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 14,
                                                  fontWeight:
                                                      FontWeight.w700)))))),
                        ]),
                      ),
                    ),
                  ))),

        // Доод: chips + share
        SafeArea(
          top: false,
          child: Align(
              alignment: Alignment.bottomCenter,
              child: _HeightReporter(
                  onHeight: _onBottomPanelHeight,
                  child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        // ── Filter сонгох зурвас (зөөлөн нээгдэж/хаагдана) ──
                        AnimatedSize(
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOut,
                            child: _isVideo && _filterBar
                                ? Padding(
                                    padding: const EdgeInsets.only(
                                        bottom: AppSpacing.x3),
                                    child: VideoFilterStrip(
                                        selected: _filter,
                                        onDark: true,
                                        onSelected: _busy
                                            ? null
                                            : (i) =>
                                                setState(() => _filter = i)))
                                : (!_isVideo &&
                                    _filterBar &&
                                    !_drawMode &&
                                    _bytes != null)
                                ? Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: SizedBox(
                                      height: 86,
                                      child: ListView.separated(
                                        scrollDirection: Axis.horizontal,
                                        itemCount: kPhotoFilters.length,
                                        separatorBuilder: (_, __) =>
                                            const SizedBox(width: 10),
                                        itemBuilder: (_, i) {
                                          final sel = _filter == i;
                                          return _Pressable(
                                            onTap: () =>
                                                setState(() => _filter = i),
                                            child: Column(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Container(
                                                    width: 52, height: 64,
                                                    clipBehavior:
                                                        Clip.antiAlias,
                                                    decoration: BoxDecoration(
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(10),
                                                        border: Border.all(
                                                            color: sel
                                                                ? AppColors
                                                                    .accentStart
                                                                : Colors
                                                                    .white24,
                                                            width:
                                                                sel ? 2.5 : 1)),
                                                    // cacheWidth — том зургийг thumbnail бүрт бүтэн
                                                    // хэмжээгээр нь 9 удаа decode хийхгүй
                                                    child: _filtered(
                                                        i,
                                                        Image.memory(_bytes!,
                                                            fit: BoxFit.cover,
                                                            width: 52,
                                                            height: 64,
                                                            cacheWidth: 104)),
                                                  ),
                                                  const SizedBox(height: 4),
                                                  Text(kPhotoFilters[i].name,
                                                      style: TextStyle(
                                                          color: sel
                                                              ? Colors.white
                                                              : Colors.white60,
                                                          fontSize: 11,
                                                          fontWeight: sel
                                                              ? FontWeight.w700
                                                              : FontWeight
                                                                  .w400)),
                                                ]),
                                          );
                                        },
                                      ),
                                    ),
                                  )
                                : const SizedBox(width: double.infinity)),
                        Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: LayoutBuilder(
                                builder: (context, row) => Row(children: [
                                      Expanded(
                                          child: TextButton.icon(
                                              key: const ValueKey(
                                                  'story-location-picker'),
                                              onPressed:
                                                  _canEdit ? _pickVenue : null,
                                              style: TextButton.styleFrom(
                                                  foregroundColor: Colors.white,
                                                  disabledForegroundColor:
                                                      Colors.white54,
                                                  backgroundColor:
                                                      Colors.black54,
                                                  alignment:
                                                      Alignment.centerLeft,
                                                  padding: const EdgeInsets.symmetric(
                                                      horizontal: 12,
                                                      vertical: 10)),
                                              icon: Icon(
                                                  _venueRef == null
                                                      ? Icons
                                                          .add_location_alt_outlined
                                                      : AppIcons.venueActive,
                                                  size: 20),
                                              label: Text(
                                                  _venueName ?? 'Байршил нэмэх (сонголтоор)',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis))),
                                      if (_venueRef != null)
                                        IconButton(
                                            tooltip: 'Байршлыг хасах',
                                            onPressed: !_canEdit
                                                ? null
                                                : () => setState(() {
                                                      _venueId = null;
                                                      _venueRef = null;
                                                      _venueName = null;
                                                    }),
                                            icon: const Icon(AppIcons.close,
                                                color: Colors.white)),
                                      // Music is photo-only. At most half the row, so the
                                      // location button keeps its share on narrow phones.
                                      if (!_isVideo) ...[
                                        const SizedBox(width: 8),
                                        ConstrainedBox(
                                            constraints: BoxConstraints(
                                                maxWidth: math.max(
                                                    0.0, row.maxWidth / 2 - 4)),
                                            child: TextButton.icon(
                                                key: const ValueKey(
                                                    'story-music-picker'),
                                                onPressed: _canEdit
                                                    ? _musicSheet
                                                    : null,
                                                style: TextButton.styleFrom(
                                                    foregroundColor:
                                                        Colors.white,
                                                    disabledForegroundColor:
                                                        Colors.white54,
                                                    backgroundColor:
                                                        Colors.black54,
                                                    alignment:
                                                        Alignment.centerLeft,
                                                    padding:
                                                        const EdgeInsets.symmetric(
                                                            horizontal: 12,
                                                            vertical: 10)),
                                                icon:
                                                    Icon(_songTitle == null ? Icons.music_note_outlined : Icons.music_note_rounded,
                                                        size: 20),
                                                label: Text(
                                                    _songTitle ?? 'Хөгжим нэмэх',
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis))),
                                      ],
                                    ]))),
                        if (_venueRef != null)
                          const Padding(
                              padding: EdgeInsets.only(bottom: 8),
                              child: Text(
                                  'Өнөөдрийн газрын зурагт story-гийн идэвх нэмэгдэнэ',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      color: Colors.white70, fontSize: 11))),
                        if (_mentions.isNotEmpty)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  alignment: WrapAlignment.center,
                                  children: [
                                    ..._mentions.map((m) => _selChip(
                                        Icons.alternate_email_rounded,
                                        (m['username'] as String)
                                            .replaceAll('@', ''),
                                        () => setState(
                                            () => _mentions.remove(m)))),
                                  ])),
                        if (_busy)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(_progressLabel,
                                  style: AppTextStyles.bodyXs
                                      .copyWith(color: Colors.white))),
                        if (_error != null)
                          Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              // Үргэлж харанхуй канвас — danger-ийн Night утга
                              child: Text(_error!,
                                  style: AppTextStyles.bodyXs
                                      .copyWith(color: AppColors.dangerDark))),
                        // Үндсэн үйлдэл — апп даяарх нэгдсэн primary товч (DS-03)
                        GradientButton(
                          label: _pendingRow == null
                              ? 'Story-д хуваалцах'
                              : 'Дахин шалгах',
                          busy: _busy,
                          onPressed: _share,
                          trailing: const Icon(Icons.send_rounded,
                              color: Colors.white, size: 18),
                        ),
                        const SizedBox(height: 6),
                        Text('24 цагийн дараа харагдахаа болино',
                            style: AppTextStyles.bodyXs
                                .copyWith(color: Colors.white54)),
                      ])))),
        ),
      ]),
    );
  }

  void _onBottomPanelHeight(double height) {
    if (mounted && height != _bottomPanelHeight) {
      setState(() => _bottomPanelHeight = height);
    }
  }

  Widget _pickerScreen() => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black, elevation: 0,
          // Үргэлж харанхуй — light горимд ч статус бар цайвар дүрстэй
          systemOverlayStyle: SystemUiOverlayStyle.light,
          leading: IconButton(
              tooltip: 'Хаах',
              onPressed: _requestClose,
              icon: const Icon(AppIcons.close, color: Colors.white)),
          title: Text('Шинэ story',
              style: AppTextStyles.title.copyWith(color: Colors.white)),
        ),
        body: _galleryHere
            ? Column(children: [
                Expanded(
                  child: GalleryPicker(
                    gallery: widget.gallery,
                    dark: true,
                    tileRatio: 3 / 4,
                    problem: (item) => item.videoProblem(
                        maxLength: const Duration(seconds: 60),
                        maxMb: canCompressVideo
                            ? null
                            : VideoTooLargeException.maxMb),
                    onPicked: (items) => _takeFromGallery(items.single),
                    onCamera: _openCamera,
                    onSystemPicker: _pickFromPhone,
                    onUnavailable: () => setState(() => _galleryHere = false),
                    withoutPermission: _pickButtons(),
                  ),
                ),
                if (_error != null) SafeArea(top: false, child: _pickError()),
              ])
            : Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.auto_awesome, color: Colors.white38, size: 64),
                const SizedBox(height: AppSpacing.x5),
                _pickButtons(),
                const SizedBox(height: 14),
                if (_picking)
                  const CircularProgressIndicator(color: Colors.white),
                const Padding(
                    padding: AppSpacing.pageH,
                    child: Text('Зураг 25MB · Видео 50MB / 60 секунд хүртэл',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: Colors.white60))),
                if (_error != null) _pickError(),
              ])),
      );

  Widget _pickError() => Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      child: Text(_error!,
          textAlign: TextAlign.center,
          // Үргэлж харанхуй дэлгэц — danger-ийн Night утга
          style: AppTextStyles.bodyXs.copyWith(color: AppColors.dangerDark)));

  /// The phone's own pickers: photos and videos are separate there.
  Widget _pickButtons() => Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          runSpacing: 12,
          children: [
            _bigPick(Icons.photo_library_outlined, 'Зургийн сан', _pickGallery),
            _bigPick(Icons.camera_alt_outlined, 'Камер', _openCamera),
            _bigPick(Icons.videocam_outlined, 'Видео', _pickVideo),
          ]);

  Widget _bigPick(IconData icon, String label, VoidCallback onTap) =>
      _Pressable(
          onTap: _canEdit
              ? onTap
              : (!_session.isCurrent ? _explainIfSessionChanged : null),
          child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
              decoration: BoxDecoration(
                  color: AppColors.bgSurfaceDark,
                  borderRadius: BorderRadius.circular(AppRadii.md)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(icon, color: Colors.white, size: 26),
                const SizedBox(height: 6),
                Text(label,
                    style: AppTextStyles.bodyXs.copyWith(color: Colors.white)),
              ])));

  Widget _toolBtn(IconData icon, VoidCallback onTap, {bool active = false}) =>
      _toolBtnChild(Icon(icon, color: Colors.white, size: 22), onTap,
          active: active);

  Widget _toolBtnChild(Widget child, VoidCallback onTap,
          {bool active = false}) =>
      Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: _Pressable(
              onTap: _canEdit ? onTap : null,
              child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: 42,
                  height: 42,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: active ? AppColors.accentStart : Colors.black38),
                  child: child)));

  // The remove button's padding sets the chip height, so its hit area is the
  // chip's full height instead of a 20pt box.
  Widget _selChip(IconData icon, String label, VoidCallback onClear) =>
      Container(
          padding: const EdgeInsets.only(left: 10),
          decoration: BoxDecoration(
              color: Colors.black54, borderRadius: BorderRadius.circular(AppRadii.lg)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, color: Colors.white, size: 14),
            const SizedBox(width: 4),
            Text(label,
                style: const TextStyle(color: Colors.white, fontSize: 12)),
            _Pressable(
                onTap: _canEdit ? onClear : null,
                child: const Padding(
                    padding: EdgeInsets.all(12),
                    child:
                        Icon(AppIcons.close, color: Colors.white60, size: 14))),
          ]));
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
            scale: _down ? 0.93 : 1.0,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            child: widget.child),
      ),
    );
  }
}

enum _PickerMode { venue, user }

/// Reports its child's laid-out height after the frame, so a sibling in a
/// Stack can keep clear of it.
class _HeightReporter extends SingleChildRenderObjectWidget {
  final ValueChanged<double> onHeight;
  const _HeightReporter({required this.onHeight, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeightReporter(onHeight);

  @override
  void updateRenderObject(
          BuildContext context, _RenderHeightReporter renderObject) =>
      renderObject.onHeight = onHeight;
}

class _RenderHeightReporter extends RenderProxyBox {
  _RenderHeightReporter(this.onHeight);
  ValueChanged<double> onHeight;
  double? _reported;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _reported) return;
    _reported = height;
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(height));
  }
}

class _PickerSheet extends StatefulWidget {
  final _PickerMode mode;
  const _PickerSheet({required this.mode});
  @override
  State<_PickerSheet> createState() => _PickerSheetState();
}

class _PickerSheetState extends State<_PickerSheet> {
  final _searchCtrl = TextEditingController();
  List<Map<String, dynamic>> _results = [];
  bool _loading = false;
  bool _failed = false; // сүлжээний алдаа — "олдсонгүй"-ээс ялгаатай
  Timer? _debounce;
  int _reqSeq = 0; // хоцорсон хариу шинэ үр дүнг дарж бичихээс сэргийлнэ

  @override
  void initState() {
    super.initState();
    _search('');
  }

  // Keystroke бүрт биш — 300мс debounce-тэй хайна
  void _onQueryChanged(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(q));
  }

  Future<void> _search(String q) async {
    final myReq = ++_reqSeq;
    setState(() => _loading = true);
    try {
      List<Map<String, dynamic>> results;
      if (widget.mode == _PickerMode.venue) {
        var query =
            SupabaseService.client.from('venues').select('id, name, district');
        if (q.isNotEmpty) query = query.ilike('name', '%$q%');
        final data = await query.limit(30);
        results = (data as List).cast<Map<String, dynamic>>();
      } else {
        final me = SupabaseService.currentUser?.id;
        var query = SupabaseService.client
            .from('profiles')
            .select('id, username, avatar_url');
        if (q.isNotEmpty) query = query.ilike('username', '%$q%');
        final data = await query.limit(30);
        results = (data as List)
            .cast<Map<String, dynamic>>()
            .where((p) => p['id'] != me)
            .toList();
      }
      if (myReq != _reqSeq) return; // хуучин хүсэлт — хэрэгсэхгүй
      _results = results;
      _failed = false;
    } catch (_) {
      if (myReq != _reqSeq) return;
      _results = [];
      _failed = true;
    }
    if (mounted && myReq == _reqSeq) setState(() => _loading = false);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isVenue = widget.mode == _PickerMode.venue;
    // Өнгийг sheet-ийн Theme-ээс авна — dark sheet-д ч зөв уншигдана
    // (primary = текст/icon-ы accent).
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      // Бариулыг theme (showDragHandle) зурна — энд дахин зурахгүй.
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          AppSheetHeader(title: isVenue ? 'Байршил сонгох' : 'Хүн тэмдэглэх'),
          // Зай байвал жагсаалт 340; жижиг дэлгэц дээр гар нээлттэй үед
          // overflow болохын оронд намсна.
          Flexible(
              child: Padding(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.page, 0, AppSpacing.page, AppSpacing.x3),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: _searchCtrl, autofocus: true,
                style: AppTextStyles.bodyMd.copyWith(color: scheme.onSurface),
                // Keystroke бүрт биш — 300мс debounce-тэй хайна
                onChanged: _onQueryChanged,
                decoration: InputDecoration(
                    hintText: isVenue ? 'Газар хайх...' : '@ хэрэглэгч хайх...',
                    prefixIcon: Icon(AppIcons.search, color: scheme.outline),
                    filled: true,
                    fillColor: scheme.surface,
                    isDense: true,
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(AppRadii.md),
                        borderSide: BorderSide.none)),
              ),
              const SizedBox(height: 8),
              Flexible(
                  child: SizedBox(
                height: 340,
                child: _loading
                    // Sheet-ийн progressIndicatorTheme (accentText).
                    ? const Center(
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : _results.isEmpty
                        ? Center(
                            child: Text(
                                _failed
                                    ? 'Сүлжээний алдаа. Дахин оролдоно уу.'
                                    : isVenue
                                        ? 'Газар олдсонгүй'
                                        : 'Хэрэглэгч олдсонгүй',
                                textAlign: TextAlign.center,
                                style: AppTextStyles.bodyMd.copyWith(
                                    color: scheme.onSurfaceVariant)))
                        : ListView.builder(
                            itemCount: _results.length,
                            itemBuilder: (_, i) {
                              final r = _results[i];
                              if (isVenue) {
                                return ListTile(
                                  leading: Icon(AppIcons.venue,
                                      color: scheme.primary),
                                  title: Text(r['name'] as String? ?? '',
                                      style: AppTextStyles.bodyMd
                                          .copyWith(color: scheme.onSurface)),
                                  subtitle: r['district'] != null
                                      ? Text(r['district'] as String,
                                          style: AppTextStyles.bodyXs.copyWith(
                                              color: scheme.onSurfaceVariant))
                                      : null,
                                  onTap: () => Navigator.of(context).pop(r),
                                );
                              }
                              final uname =
                                  (r['username'] as String? ?? 'User')
                                      .replaceAll('@', '');
                              return ListTile(
                                leading: AppAvatar(
                                    imageUrl: r['avatar_url'] as String?,
                                    size: 40),
                                title: Text('@$uname',
                                    style: AppTextStyles.bodyMd
                                        .copyWith(color: scheme.onSurface)),
                                onTap: () => Navigator.of(context).pop(r),
                              );
                            }),
              )),
            ]),
          )),
        ]),
      ),
    );
  }
}
