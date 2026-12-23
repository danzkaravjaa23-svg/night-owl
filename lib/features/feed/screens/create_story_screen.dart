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
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radii.dart';
import '../../../core/theme/app_icons.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/app_text_styles.dart';
import '../../../core/widgets/app_sheet.dart';
import '../../../core/widgets/camera_choice.dart';
import '../../../core/widgets/glass_icon_button.dart';
import '../../../core/widgets/gradient_button.dart';
import '../../../core/utils/image_uploader.dart';
import '../../../core/utils/phone_app.dart';
import '../../../core/constants/photo_filters.dart';
import '../../../core/services/screen_awake.dart';
import '../../../core/services/video_compress.dart';
import '../../../core/widgets/video_filter_strip.dart';
import '../../../core/constants/stickers.dart';
import '../../../core/widgets/owl_sticker.dart';
import '../../../core/constants/story_music.dart';
import '../../../core/utils/web_audio.dart';
import '../../../core/utils/web_media_picker.dart';
import '../../../models/user_profile.dart';
import '../../profile/services/people_service.dart';
import '../providers/stories_provider.dart';
import '../services/hashtags.dart';
import '../widgets/mention_picker.dart';
import '../../post/services/content_publication.dart';
import '../../post/widgets/text_post_card.dart'
    show paintTextCard, textCardBackgrounds;
import '../services/post_story_card.dart' show postStoryCardSize;
import '../widgets/story_sticker.dart';
import '../widgets/story_video.dart';
import '../widgets/tag_suggestions.dart';
import '../services/close_friends.dart';
import '../services/story_drafts.dart';
import '../../calls/screens/call_screen.dart' show callLayerProvider;
import '../../profile/screens/close_friends_screen.dart';
import 'story_camera.dart';
import 'story_camera_view.dart';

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

  Map<String, dynamic> toJson() => {
        'c': color.toARGB32(),
        'w': width,
        'p': [
          for (final point in points) ...[point.dx, point.dy]
        ],
      };

  factory _Stroke.fromJson(Map<String, dynamic> json) {
    final at = (json['p'] as List).cast<num>();
    return _Stroke(Color(json['c'] as int), (json['w'] as num).toDouble())
      ..points.addAll([
        for (var i = 0; i + 1 < at.length; i += 2)
          Offset(at[i].toDouble(), at[i + 1].toDouble())
      ]);
  }
}

List<double>? _offsetJson(Offset? at) => at == null ? null : [at.dx, at.dy];

Offset? _offsetFrom(Object? json) => json is List && json.length == 2
    ? Offset((json[0] as num).toDouble(), (json[1] as num).toDouble())
    : null;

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

/// The photo of a words-only story: a text-post background at story size,
/// drawn without words because the editor puts them on as on any photo.
Future<Uint8List> _textCardPhoto(int style) async {
  final recorder = ui.PictureRecorder();
  paintTextCard(Canvas(recorder), postStoryCardSize, '', style);
  final picture = recorder.endRecording();
  final image = await picture.toImage(
      postStoryCardSize.width.round(), postStoryCardSize.height.round());
  picture.dispose();
  try {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    return png!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

class CreateStoryScreen extends ConsumerStatefulWidget {
  final ContentPublicationService? publicationService;
  final Future<Uint8List?> Function()? imagePicker;
  final VenueCatalogLoader? venueLoader;

  /// A post shared to the story: its drawn picture and its id.
  final Uint8List? initialImage;
  final String? sharedPostId;
  const CreateStoryScreen(
      {super.key,
      this.publicationService,
      this.imagePicker,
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

  /// The text-post background of a words-only story; null for a photo or
  /// video.
  int? _textCard;

  /// Owl stickers and emoji, beside the words and as many as wanted. A photo
  /// has them drawn into it; a video story saves where they are.
  final _stickers = <StorySticker>[];
  StorySticker? _stickerPicked;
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

  /// The tagged people: their names by id.
  final _mentions = <String, String>{};

  /// Only my close friends will see it.
  bool _closeFriends = false;

  /// The drafts of this phone, and the one being edited.
  late final StoryDrafts _drafts = ref.read(storyDraftsProvider);
  List<StoryDraft> _saved = const [];
  String? _draftId;
  late final ContentPublicationService _publisher;
  late final PublicationSession _session;
  bool _picking = false;

  /// On a phone one picker, the phone's own, has photos and videos together.
  late final bool _onePicker = isPhoneApp && widget.imagePicker == null;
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
    _loadDrafts();
  }

  String get _owner => _session.ownerId ?? '';

  Future<void> _loadDrafts() async {
    if (!_drafts.supported || _owner.isEmpty) return;
    final saved = await _drafts
        .all(_owner)
        .catchError((_) => const <StoryDraft>[]);
    if (mounted) setState(() => _saved = saved);
  }

  /// Everything the editor shows but the photo or video itself. Places are in
  /// points of this phone's screen, and the draft stays on this phone.
  Map<String, dynamic> _draftState() => {
        'v': 1,
        'video': _isVideo,
        if (_isVideo) 'ext': _videoExt,
        'text': _text,
        'textPos': _offsetJson(_textPos),
        'textCard': _textCard,
        'stickers': [for (final sticker in _stickers) sticker.toJson()],
        'font': _font,
        'color': _color,
        'filter': _filter,
        'venueId': _venueId,
        'venueRef': _venueRef,
        'venueName': _venueName,
        'sharedPostId': _sharedPostId,
        'mentions': _mentions,
        'closeFriends': _closeFriends,
        'songTitle': _songTitle,
        'songArtist': _songArtist,
        'songUrl': _songUrl,
        'songPos': _offsetJson(_songPos),
        'strokes': [for (final stroke in _strokes) stroke.toJson()],
        'frame': _photoFrame.value.storage,
      };

  /// A small picture of the draft for the list.
  Future<Uint8List?> _draftCover() async {
    if (_isVideo) {
      final path = _videoPreviewUrl;
      return path == null ? null : videoPosterJpeg(path);
    }
    final boundary = _boundaryKey.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
    final image = await boundary
        .toImage(pixelRatio: 0.5)
        .timeout(const Duration(seconds: 8));
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  /// True when the draft is on the phone.
  Future<bool> _saveDraft() async {
    if (_draftId == null && _saved.length >= StoryDrafts.most) {
      _toast('Ноорог дүүрсэн (${StoryDrafts.most}). Хуучнаасаа устгаарай.');
      return false;
    }
    setState(() {
      _busy = true;
      _stickerPicked = null;
      _drawMode = false;
      _progressLabel = 'Ноорогт хадгалж байна…';
    });
    try {
      // The frame around a chosen sticker is gone from the picture by then.
      await WidgetsBinding.instance.endOfFrame;
      final cover = await _draftCover().catchError((_) => null);
      final id = _draftId ?? ContentPublicationService.newId();
      await _drafts.save(_owner, id,
          media: _bytes!, state: _draftState(), cover: cover);
      _draftId = id;
      return true;
    } catch (_) {
      if (mounted) _toast('Ноорогт хадгалж чадсангүй. Дахин оролдоно уу.');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openDraft(StoryDraft draft) => _whilePicking(
          'Ноорогийг нээж чадсангүй.', () async {
        final media = await _drafts.media(_owner, draft.id);
        final state = draft.state;
        if (state['video'] == true) {
          await _acceptVideo((bytes: media, ext: '${state['ext']}'));
        } else {
          await _acceptImage(media, textCard: state['textCard'] as int?);
        }
        if (!mounted || _bytes == null) return;
        setState(() {
          _draftId = draft.id;
          _text = '${state['text'] ?? ''}';
          _textPos = _offsetFrom(state['textPos']);
          _stickers
            ..clear()
            ..addAll(StorySticker.listFrom(state['stickers']));
          _font = (state['font'] as int? ?? 0).clamp(0, 3);
          _color = (state['color'] as int? ?? 0)
              .clamp(0, _kTextColors.length - 1);
          _filter = (state['filter'] as int? ?? 0)
              .clamp(0, kPhotoFilters.length - 1);
          _venueId = state['venueId'] as String?;
          _venueRef = state['venueRef'] as String?;
          _venueName = state['venueName'] as String?;
          _sharedPostId = state['sharedPostId'] as String?;
          _mentions
            ..clear()
            ..addAll((state['mentions'] as Map? ?? const {})
                .cast<String, String>());
          _closeFriends = state['closeFriends'] == true;
          _songTitle = state['songTitle'] as String?;
          _songArtist = state['songArtist'] as String?;
          _songUrl = state['songUrl'] as String?;
          _songPos = _offsetFrom(state['songPos']);
          _strokes
            ..clear()
            ..addAll([
              for (final stroke in state['strokes'] as List? ?? const [])
                _Stroke.fromJson((stroke as Map).cast<String, dynamic>())
            ]);
          if (state['frame'] case final List frame when frame.length == 16) {
            _photoFrame.value = Matrix4.fromList(
                [for (final part in frame) (part as num).toDouble()]);
          }
        });
      });

  Future<void> _draftsSheet() async {
    if (!_canEdit) return;
    final draft = await showAppSheet<StoryDraft>(
      context: context,
      dark: true,
      builder: (sheet) => StatefulBuilder(
          builder: (_, setSheet) => SafeArea(
                top: false,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const AppSheetHeader(
                      title: 'Ноорог',
                      subtitle: 'Зөвхөн энэ утсан дээр хадгалагдана.'),
                  Flexible(
                      child: ListView(shrinkWrap: true, children: [
                    for (final draft in _saved)
                      ListTile(
                        key: ValueKey('story-draft-${draft.id}'),
                        leading: ClipRRect(
                            borderRadius: AppRadii.smR,
                            child: SizedBox(
                                width: 40,
                                height: 56,
                                child: draft.cover == null
                                    ? const ColoredBox(
                                        color: AppColors.bgSurfaceDark,
                                        child: Icon(Icons.movie_outlined,
                                            size: 20))
                                    : Image.memory(draft.cover!,
                                        fit: BoxFit.cover))),
                        title: Text(
                            draft.state['video'] == true ? 'Видео' : 'Зураг'),
                        subtitle: Text(_savedAt(draft.savedAt)),
                        trailing: IconButton(
                            key: ValueKey('story-draft-delete-${draft.id}'),
                            tooltip: 'Ноорог устгах',
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () async {
                              await _drafts.delete(_owner, draft.id);
                              await _loadDrafts();
                              if (!sheet.mounted) return;
                              _saved.isEmpty
                                  ? Navigator.pop(sheet)
                                  : setSheet(() {});
                            }),
                        onTap: () => Navigator.pop(sheet, draft),
                      ),
                  ])),
                ]),
              )),
    );
    if (draft != null && mounted) await _openDraft(draft);
  }

  static String _savedAt(DateTime at) {
    String two(int n) => '$n'.padLeft(2, '0');
    return '${at.month}/${at.day} ${two(at.hour)}:${two(at.minute)}';
  }

  /// A photo or video from the story camera, with the filter it was seen with.
  Future<void> _takeShot(XFile file,
          {required bool video, required int filter}) =>
      _whilePicking(video ? _videoFailed : _photoFailed, () async {
        try {
          if (video) {
            await _acceptVideo(await ImageUploader.readVideo(file));
          } else {
            await _acceptImage(await file.readAsBytes());
          }
        } finally {
          // Its bytes are here; the camera's own file would stay for good.
          await _drafts.discardFile(file.path);
        }
        if (mounted && _bytes != null) setState(() => _filter = filter);
      });

  /// Who will see the story.
  Future<void> _pickAudience() async {
    if (!_canEdit) return;
    final friends = await showAppSheet<bool>(
      context: context,
      dark: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: Consumer(builder: (_, ref, __) {
          final count = ref.watch(closeFriendsProvider).valueOrNull?.length;
          return Column(mainAxisSize: MainAxisSize.min, children: [
            const AppSheetHeader(title: 'Хэнд харагдах вэ?'),
            ListTile(
                key: const ValueKey('story-audience-all'),
                leading: const Icon(Icons.public_rounded),
                title: const Text('Бүгд'),
                trailing:
                    _closeFriends ? null : const Icon(Icons.check_rounded),
                onTap: () => Navigator.pop(sheet, false)),
            ListTile(
                key: const ValueKey('story-audience-close'),
                leading: const Icon(Icons.stars_rounded),
                title: const Text('Ойрын найзууд'),
                subtitle: Text(count == null
                    ? 'Зөвхөн таны сонгосон хүмүүс'
                    : count == 0
                        ? 'Хүн сонгоогүй байна'
                        : '$count хүн'),
                trailing:
                    _closeFriends ? const Icon(Icons.check_rounded) : null,
                onTap: () async {
                  // An empty list would show the story to nobody.
                  if (count == 0) await _editCloseFriends(sheet);
                  if (sheet.mounted) Navigator.pop(sheet, true);
                }),
            ListTile(
                key: const ValueKey('story-audience-edit'),
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Ойрын найзуудаа сонгох'),
                onTap: () => _editCloseFriends(sheet)),
          ]);
        }),
      ),
    );
    if (friends == null || !mounted) return;
    if (friends) {
      final list = await ref
          .read(closeFriendsServiceProvider)
          .all()
          .catchError((_) => const <PersonRow>[]);
      if (!mounted) return;
      if (list.isEmpty) return _toast('Эхлээд ойрын найзуудаа сонгоорой.');
    }
    if (_canEdit) setState(() => _closeFriends = friends);
  }

  Future<void> _editCloseFriends(BuildContext over) =>
      Navigator.of(over, rootNavigator: true).push(MaterialPageRoute<void>(
          builder: (_) => const CloseFriendsScreen()));

  Future<void> _requestClose() async {
    if (_busy || _picking) return;
    if (_bytes != null &&
        _drafts.supported &&
        _owner.isNotEmpty &&
        _pendingRow == null) {
      final keep = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
                title: const Text('Ноорогт хадгалах уу?'),
                content: const Text(
                    'Ноорог зөвхөн энэ утсан дээр үлдэнэ. Дараа нь story '
                    'нэмэх хэсгээс үргэлжлүүлж болно.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog),
                      child: const Text('Болих')),
                  TextButton(
                      key: const ValueKey('story-discard'),
                      style: TextButton.styleFrom(
                          foregroundColor: AppColors.danger),
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('Хаях')),
                  FilledButton(
                      key: const ValueKey('story-save-draft'),
                      onPressed: () => Navigator.pop(dialog, true),
                      child: const Text('Хадгалах')),
                ],
              ));
      if (!mounted || keep == null) return;
      if (keep && !await _saveDraft()) return;
      if (!mounted) return;
      if (keep) _toast('Ноорогт хадгаллаа');
    } else if (_bytes != null) {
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

  Future<void> _acceptImage(Uint8List? bytes, {int? textCard}) async {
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
      _textCard = textCard;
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
  static const _mediaFailed =
      'Сонгосон файлыг уншиж чадсангүй. Өөр зураг, видео сонгоно уу.';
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

  static const _videoTooLong = PublicationFailure(
      'Видео тоглуулах боломжгүй эсвэл 60 секундээс урт байна. Богино видео сонгоно уу.');

  /// The phone's own picker. It shows the newest photos and videos at once and
  /// needs no permission: the app is given only what is chosen.
  Future<void> _pickFromPhone() => _whilePicking(_mediaFailed, () async {
        final picked = await ImageUploader.pickPhotoOrVideo();
        if (picked == null) return;
        if (!picked.isVideo) return _acceptImage(await picked.file.readAsBytes());
        // Asked before the video is made smaller, which takes a while for a
        // long one.
        final seconds = await videoFileDuration(picked.file.path);
        if (seconds != null && seconds > 60) throw _videoTooLong;
        await _acceptVideo(await ImageUploader.readVideo(picked.file));
      });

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

  /// A words-only story starts on a text-post background and asks for the
  /// words at once.
  Future<void> _startTextStory() async {
    // shortcut: the words reach the server only as pixels, so screen readers
    // miss them; send them too once a story row can carry alt text.
    await _setTextCard(0);
    if (mounted && _textCard != null) await _editText();
  }

  Future<void> _setTextCard(int style) => _whilePicking(
      'Дэвсгэр бэлдэж чадсангүй. Дахин оролдоно уу.',
      () async => _acceptImage(await _textCardPhoto(style), textCard: style));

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
      throw _videoTooLong;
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
        return GoogleFonts.jetBrainsMono(fontSize: size * 0.92, color: c);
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
        content: SizedBox(
          width: double.maxFinite,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: ctrl,
              autofocus: true,
              maxLines: 3,
              style: TextStyle(color: AppColors.textPrimary),
              decoration: InputDecoration(
                  hintText: 'Текст бичих... @нэр гэж хүн тэмдэглэнэ',
                  hintStyle: TextStyle(color: AppColors.textTertiary)),
            ),
            TagSuggestions(
                controller: ctrl,
                padding: const EdgeInsets.only(top: AppSpacing.x2)),
          ]),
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
    if (res == null || !mounted || !_canEdit) return;
    setState(() => _text = res);
    await _tagNamed(res);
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
      if (_isVideo && _stickers.length >= 20) return; // what a story keeps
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
    if (_mentions.length >= maxStoryMentions) {
      return _toast('Нэг story-д $maxStoryMentions хүн хүртэл тэмдэглэнэ.');
    }
    final person = await pickMention(context, tagged: _mentions.keys.toSet());
    if (person == null || !mounted || !_canEdit) return;
    setState(() => _mentions[person.id] = person.name);
  }

  /// An @name in the words tags that person, like picking them does.
  Future<void> _tagNamed(String words) async {
    final named = mentionsIn(words);
    if (named.isEmpty || !_canEdit) return;
    setState(() => _picking = true); // nothing is shared before the answer
    var found = const <PersonRow>[];
    try {
      found = await ref
          .read(peopleServiceProvider)
          .named(named)
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      if (mounted) {
        _toast('Тэмдэглэсэн хүнийг олж чадсангүй. @ товчоор сонгоно уу.');
      }
    }
    if (!mounted) return;
    setState(() {
      _picking = false;
      for (final person in found) {
        final id = person['id'] as String;
        if (id == _session.ownerId || _mentions.length >= maxStoryMentions) {
          continue;
        }
        _mentions.putIfAbsent(
            id,
            () => UserProfile.nameToShow(person['username'] as String?,
                person['full_name'] as String?));
      }
    });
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
    if (_textCard != null && _text.trim().isEmpty) {
      return _toast('Эхлээд текст бичнэ үү.');
    }
    final bytes = _bytes!;
    final video = _isVideo;
    // Builds that do not know `stickers` show the first owl of a video from
    // its caption.
    final caption = joinStoryCaption(
        _text,
        video
            ? _stickers.map((s) => s.text).where(isOwlSticker).firstOrNull
            : null);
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
      if (video && _stickers.isNotEmpty)
        'stickers': [for (final sticker in _stickers) sticker.toJson()],
      if (_mentions.isNotEmpty)
        'mentions': _mentions.keys.toList(growable: false),
      if (_closeFriends) 'close_friends': true,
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
      if (_draftId case final draft?) {
        unawaited(
            _drafts.delete(_owner, draft).catchError((Object _) {}));
      }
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
          child: _bytes != null
              ? _editorScreen()
              // A call has the camera and the microphone.
              : _onePicker && ref.watch(callLayerProvider) == null
                  ? StoryCameraView(
                      onShot: _takeShot,
                      onClose: _requestClose,
                      onGallery: _pickFromPhone,
                      onText: _startTextStory,
                      onLive: () async => context.push(AppRoutes.goLive),
                      preparing: _picking,
                      onDrafts: _saved.isEmpty ? null : _draftsSheet,
                      awake: ref.read(screenAwakeProvider),
                      fallback: _pickerScreen)
                  : _pickerScreen()),
    );
  }

  List<Widget> _stickerViews(Size canvas) => [
        for (final sticker in _stickers)
          StoryStickerView(
              key: ObjectKey(sticker),
              sticker: sticker,
              canvas: canvas,
              enabled: _canEdit && !_drawMode,
              selected: sticker == _stickerPicked,
              onSelect: () => setState(() => _stickerPicked = sticker),
              onChanged: () => setState(() {}),
              onRemove: () => setState(() {
                    _stickers.remove(sticker);
                    _stickerPicked = null;
                  })),
      ];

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
                                          // A words-only card fills the frame: moving it only adds black edges.
                                          panEnabled: _canEdit &&
                                              !_drawMode &&
                                              _textCard == null,
                                          scaleEnabled: _canEdit &&
                                              !_drawMode &&
                                              _textCard == null,
                                          minScale: 0.4,
                                          maxScale: 5,
                                          boundaryMargin: const EdgeInsets.all(
                                              double.infinity),
                                          child: SizedBox(
                                              width: w,
                                              height: h,
                                              child: _filtered(
                                                  _filter,
                                                  // A words-only story swaps
                                                  // its background in place.
                                                  Image.memory(_bytes!,
                                                      fit: BoxFit.cover,
                                                      gaplessPlayback:
                                                          true)))))),
                              // Зурсан зураас
                              if (_strokes.isNotEmpty)
                                Positioned.fill(
                                    child: IgnorePointer(
                                        child: CustomPaint(
                                            painter: _DrawPainter(_strokes)))),
                              ..._stickerViews(Size(w, h)),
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
        if (_isVideo && hasText)
          IgnorePointer(
              child: Center(
                  child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Text(_text,
                          textAlign: TextAlign.center,
                          style: _textStyle(28).copyWith(shadows: const [
                            Shadow(blurRadius: 12, color: Colors.black)
                          ]))))),
        // On the whole screen, as the viewer shows them.
        if (_isVideo && _stickers.isNotEmpty)
          Positioned.fill(
              key: const ValueKey('story-video-stickers'),
              child: LayoutBuilder(
                  builder: (_, box) =>
                      Stack(children: _stickerViews(box.biggest)))),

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
                      if (_textCard != null)
                        Tooltip(
                            message: 'Дэвсгэр солих',
                            child: _toolBtn(
                                Icons.palette_outlined,
                                () => _setTextCard((_textCard! + 1) %
                                    textCardBackgrounds.length))),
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
                                                  _venueName ?? 'Байршил',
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
                        Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  TextButton.icon(
                                      key: const ValueKey('story-tag-people'),
                                      onPressed:
                                          _canEdit ? _pickMentions : null,
                                      style: TextButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          disabledForegroundColor:
                                              Colors.white54,
                                          backgroundColor: Colors.black54,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 12, vertical: 10)),
                                      icon: const Icon(
                                          Icons.alternate_email_rounded,
                                          size: 20),
                                      label: const Text('Хүн тэмдэглэх')),
                                  TextButton.icon(
                                      key: const ValueKey('story-audience'),
                                      onPressed:
                                          _canEdit ? _pickAudience : null,
                                      style: TextButton.styleFrom(
                                          foregroundColor: Colors.white,
                                          disabledForegroundColor:
                                              Colors.white54,
                                          backgroundColor: _closeFriends
                                              ? AppColors.closeFriends
                                              : Colors.black54,
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 12, vertical: 10)),
                                      icon: Icon(
                                          _closeFriends
                                              ? Icons.stars_rounded
                                              : Icons.public_rounded,
                                          size: 20),
                                      label: Text(_closeFriends
                                          ? 'Ойрын найзууд'
                                          : 'Бүгдэд')),
                                  for (final person in _mentions.entries)
                                    _selChip(
                                        Icons.alternate_email_rounded,
                                        person.value,
                                        () => setState(() =>
                                            _mentions.remove(person.key))),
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

  /// The first step without the story camera. [why] tells what is wrong with
  /// the camera.
  Widget _pickerScreen([String? why]) => Scaffold(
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
        body: Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.auto_awesome, color: Colors.white38, size: 64),
          const SizedBox(height: AppSpacing.x5),
          Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 12,
              children: [
                if (_onePicker)
                  _bigPick(Icons.photo_library_outlined, 'Зураг, видео',
                      _pickFromPhone)
                else
                  _bigPick(Icons.photo_library_outlined, 'Зургийн сан',
                      _pickGallery),
                _bigPick(Icons.camera_alt_outlined, 'Камер', _openCamera),
                if (!_onePicker)
                  _bigPick(
                      Icons.video_library_outlined, 'Видео сан', _pickVideo),
                _bigPick(Icons.text_fields_rounded, 'Текст', _startTextStory),
                _bigPick(Icons.sensors_rounded, 'Live',
                    () => context.push(AppRoutes.goLive)),
                if (_saved.isNotEmpty)
                  _bigPick(
                      Icons.inventory_2_outlined, 'Ноорог', _draftsSheet),
              ]),
          const SizedBox(height: 14),
          if (_picking) const CircularProgressIndicator(color: Colors.white),
          Padding(
              padding: AppSpacing.pageH,
              child: Text(
                  canCompressVideo
                      ? 'Видео 60 секунд хүртэл'
                      : 'Зураг 25MB · Видео 50MB / 60 секунд хүртэл',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white60))),
          if (_error ?? why case final problem?)
            Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                child: Text(problem,
                    textAlign: TextAlign.center,
                    // Үргэлж харанхуй дэлгэц — danger-ийн Night утга
                    style: AppTextStyles.bodyXs
                        .copyWith(color: AppColors.dangerDark))),
        ])),
      );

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
            Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 12))),
            Semantics(
              button: true,
              label: 'Хасах',
              child: _Pressable(
                  onTap: _canEdit ? onClear : null,
                  child: const Padding(
                      padding: EdgeInsets.all(12),
                      child: Icon(AppIcons.close,
                          color: Colors.white60, size: 14))),
            ),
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
